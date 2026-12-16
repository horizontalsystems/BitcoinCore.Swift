import Combine
import Foundation
import HsToolKit
import QuartzCore

class TransactionSender {
    static let minConnectedPeersCount = 2

    private var cancellables = Set<AnyCancellable>()

    private let transactionSyncer: ITransactionSyncer
    private let initialBlockDownload: IInitialDownload
    private let peerManager: IPeerManager
    private let storage: IStorage
    private let timer: ITransactionSendTimer
    private let logger: Logger
    private let queue: DispatchQueue

    private let sendType: BitcoinCore.SendType
    private let maxRetriesCount: Int
    private let retriesPeriod: Double // seconds

    init(transactionSyncer: ITransactionSyncer, initialBlockDownload: IInitialDownload, peerManager: IPeerManager, storage: IStorage, timer: ITransactionSendTimer, logger: Logger, queue: DispatchQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.transaction-sender", qos: .background), sendType: BitcoinCore.SendType, maxRetriesCount: Int = 3, retriesPeriod: Double = 60)
    {
        self.transactionSyncer = transactionSyncer
        self.initialBlockDownload = initialBlockDownload
        self.peerManager = peerManager
        self.storage = storage
        self.timer = timer
        self.logger = logger
        self.queue = queue
        self.sendType = sendType
        self.maxRetriesCount = maxRetriesCount
        self.retriesPeriod = retriesPeriod
    }

    private func peersToSendTo() -> [IPeer] {
        let syncedPeers = initialBlockDownload.syncedPeers
        guard let freeSyncedPeer = syncedPeers.sorted(by: { !$0.ready && $1.ready }).first else {
            return []
        }

        guard peerManager.totalPeersCount >= TransactionSender.minConnectedPeersCount else {
            return []
        }

        let sortedPeers = peerManager.readyPeers
            .filter {
                freeSyncedPeer !== $0
            }
            .sorted { (a: IPeer, b: IPeer) in
                !syncedPeers.contains(where: { a === $0 }) && syncedPeers.contains(where: { b === $0 })
            }

        if sortedPeers.count == 1 {
            return sortedPeers
        }

        return Array(sortedPeers.prefix(sortedPeers.count / 2))
    }

    private func transactionsToSend(from transactions: [FullTransaction]) throws -> [FullTransaction] {
        try transactions.filter { transaction in
            if let sentTransaction = try storage.sentTransaction(byHash: transaction.header.dataHash) {
                return sentTransaction.lastSendTime < CACurrentMediaTime() - self.retriesPeriod
            } else {
                return true
            }
        }
    }

    private func transactionSendSuccess(sentTransaction transaction: FullTransaction) throws {
        guard let sentTransaction = try storage.sentTransaction(byHash: transaction.header.dataHash),
              !sentTransaction.sendSuccess
        else {
            logger.debug("#transactionSendSuccess Already completed", context: ["Send", transaction.uid], save: true)
            return
        }

        sentTransaction.retriesCount = sentTransaction.retriesCount + 1
        sentTransaction.sendSuccess = true

        if sentTransaction.retriesCount >= maxRetriesCount {
            logger.debug("#transactionSendSuccess Invalidating transaction. retriesCount: \(sentTransaction.retriesCount)", context: ["Send", transaction.uid], save: true)
            transactionSyncer.handleInvalid(fullTransaction: transaction)
            try storage.delete(sentTransaction: sentTransaction)
        } else {
            logger.debug("#transactionSendSuccess Retries count incresed to \(sentTransaction.retriesCount)", context: ["Send", transaction.uid], save: true)
            try storage.update(sentTransaction: sentTransaction)
        }
    }

    private func transactionSendStart(transaction: FullTransaction) throws {
        if let sentTransaction = try storage.sentTransaction(byHash: transaction.header.dataHash) {
            sentTransaction.lastSendTime = CACurrentMediaTime()
            sentTransaction.sendSuccess = false
            logger.debug("Updating SentTransaction. lastSendTime: \(sentTransaction.lastSendTime)", context: ["Send", transaction.uid], save: true)
            try storage.update(sentTransaction: sentTransaction)
        } else {
            logger.debug("Creating SentTransaction. lastSendTime: \(CACurrentMediaTime())", context: ["Send", transaction.uid], save: true)
            try storage.add(sentTransaction: SentTransaction(dataHash: transaction.header.dataHash))
        }
    }

    private func apiSend(transactions: [FullTransaction], blockchairApi: BlockchairApi) {
        Task(priority: .userInitiated) {
            for transaction in transactions {
                do {
                    try await blockchairApi.broadcastTransaction(hex: TransactionSerializer.serialize(transaction: transaction))
                    transactionSyncer.handleRelayed(transactions: [transaction])
                } catch {
                    transactionSyncer.handleInvalid(fullTransaction: transaction)
                }
            }
        }
    }

    private func p2pSend(transactions: [FullTransaction]) throws {
        let peers = peersToSendTo()
        guard !peers.isEmpty else {
            return
        }

        // started before any storage write, so a failed write is retried by the timer
        timer.startIfNotRunning()

        for transaction in transactions {
            try transactionSendStart(transaction: transaction)

            for peer in peers {
                logger.debug("Adding SendTransactionTask task to peer \(peer.host)", context: ["Send", transaction.uid], save: true)
                peer.add(task: SendTransactionTask(transaction: transaction))
            }
        }
    }

    private func send(transactions: [FullTransaction]) throws {
        switch sendType {
        case .p2p:
            try p2pSend(transactions: transactions)
        case let .api(blockchairApi):
            apiSend(transactions: transactions, blockchairApi: blockchairApi)
        }
    }

    private func sendPendingTransactions() throws {
        // a storage error leaves the timer running, so the pending transactions are retried; it stops only on an empty list
        var transactions = try transactionSyncer.newTransactions()

        guard !transactions.isEmpty else {
            timer.stop()
            return
        }

        transactions = try transactionsToSend(from: transactions)

        guard !transactions.isEmpty else {
            return
        }

        try send(transactions: transactions)
    }

    /// Runs `block` on the sender queue; a storage error is logged and the step is skipped.
    private func runOnQueue(context: String, _ block: @escaping () throws -> Void) {
        queue.async { [logger] in
            do {
                try block()
            } catch {
                logger.storageError(error, context: ["Send", context])
            }
        }
    }
}

extension TransactionSender: ITransactionSender {
    func verifyCanSend() throws {
        if peersToSendTo().isEmpty {
            throw BitcoinCoreErrors.TransactionSendError.peersNotSynced
        }
    }

    func send(pendingTransaction: FullTransaction) {
        runOnQueue(context: "send") {
            try self.send(transactions: [pendingTransaction])
        }
    }

    func transactionsRelayed(transactions: [FullTransaction]) {
        queue.async {
            // one failed delete does not stop the rest of the batch
            for transaction in transactions {
                do {
                    if let sentTransaction = try self.storage.sentTransaction(byHash: transaction.header.dataHash) {
                        self.logger.debug("Transaction relayed", context: ["Send", transaction.uid], save: true)
                        try self.storage.delete(sentTransaction: sentTransaction)
                    }
                } catch {
                    self.logger.storageError(error, context: ["Send", "transactionsRelayed"])
                }
            }
        }
    }

    func subscribeTo(publisher: AnyPublisher<InitialDownloadEvent, Never>) {
        publisher
            .sink { [weak self] event in
                switch event {
                case .onAllPeersSynced:
                    self?.queue.async {
                        guard let self else {
                            return
                        }

                        do {
                            try self.sendPendingTransactions()
                        } catch {
                            // the timer may not be running yet: start it so the pending transactions are retried
                            self.logger.storageError(error, context: ["Send", "onAllPeersSynced"])
                            self.timer.startIfNotRunning()
                        }
                    }
                default: ()
                }
            }
            .store(in: &cancellables)
    }
}

extension TransactionSender: ITransactionSendTimerDelegate {
    func timePassed() {
        runOnQueue(context: "timePassed") {
            try self.sendPendingTransactions()
        }
    }
}

extension TransactionSender: IPeerTaskHandler {
    func handleCompletedTask(peer _: IPeer, task: PeerTask) -> Bool {
        switch task {
        case let task as SendTransactionTask:
            runOnQueue(context: "transactionSendSuccess") {
                try self.transactionSendSuccess(sentTransaction: task.transaction)
            }
            return true

        default: return false
        }
    }
}
