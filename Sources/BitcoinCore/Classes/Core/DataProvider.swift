import BigInt
import Combine
import Foundation
import HdWalletKit
import HsExtensions
import HsToolKit

class DataProvider {
    private var cancellables = Set<AnyCancellable>()

    private let storage: IStorage
    private let balanceProvider: IBalanceProvider
    private let transactionInfoConverter: ITransactionInfoConverter
    private let logger: Logger?

    private let balanceUpdateSubject = PassthroughSubject<Void, Never>()

    private static let balanceRetryDelay: TimeInterval = 5
    // Guards the retry state only; never held across a storage call
    private let balanceRetryLock = NSLock()
    private var pendingBalanceRetry: DispatchWorkItem?
    private var balanceRetryFired = false

    public var balance: BalanceInfo {
        didSet {
            if !(oldValue == balance) {
                delegate?.balanceUpdated(balance: balance)
            }
        }
    }

    private let lastBlockInfoQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.data-provider.last-block-info", qos: .utility)
    private var _lastBlockInfo: BlockInfo?

    weak var delegate: IDataProviderDelegate?

    init(storage: IStorage, balanceProvider: IBalanceProvider, transactionInfoConverter: ITransactionInfoConverter, throttleTimeMilliseconds: Int = 500, logger: Logger? = nil) throws {
        self.storage = storage
        self.balanceProvider = balanceProvider
        self.transactionInfoConverter = transactionInfoConverter
        self.logger = logger
        balance = try balanceProvider.balanceInfo
        _lastBlockInfo = try storage.lastBlock.map { blockInfo(fromBlock: $0) }

        balanceUpdateSubject
            .throttle(for: .milliseconds(throttleTimeMilliseconds), scheduler: DispatchQueue.global(qos: .background), latest: true)
            .sink { [weak self] in
                self?.updateBalance()
            }
            .store(in: &cancellables)
    }

    private func updateBalance() {
        let isRetry = balanceRetryLock.locked { () -> Bool in
            let fired = balanceRetryFired
            balanceRetryFired = false
            return fired
        }

        do {
            balance = try balanceProvider.balanceInfo

            balanceRetryLock.locked {
                pendingBalanceRetry?.cancel()
                pendingBalanceRetry = nil
            }
        } catch {
            // the previous balance stays until the next update succeeds
            logger?.storageError(error, context: ["DataProvider", "updateBalance"])

            // one delayed retry per failure, not a loop: a failed retry waits for the next balance change
            if !isRetry {
                scheduleBalanceRetry()
            }
        }
    }

    private func scheduleBalanceRetry() {
        balanceRetryLock.locked {
            guard pendingBalanceRetry == nil else {
                return
            }

            let retry = DispatchWorkItem { [weak self] in
                guard let self else {
                    return
                }

                balanceRetryLock.locked {
                    self.pendingBalanceRetry = nil
                    self.balanceRetryFired = true
                }

                balanceUpdateSubject.send()
            }

            pendingBalanceRetry = retry
            DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + Self.balanceRetryDelay, execute: retry)
        }
    }

    private func blockInfo(fromBlock block: Block) -> BlockInfo {
        BlockInfo(
            headerHash: block.headerHash.hs.reversedHex,
            height: block.height,
            timestamp: block.timestamp
        )
    }
}

extension DataProvider: IBlockchainDataListener {
    func onUpdate(updated: [Transaction], inserted: [Transaction], inBlock block: Block?) {
        do {
            let insertedInfos = try storage.fullInfo(forTransactions: inserted.map { TransactionWithBlock(transaction: $0, blockHeight: block?.height) }).map { transactionInfoConverter.transactionInfo(fromTransaction: $0) }
            let updatedInfos = try storage.fullInfo(forTransactions: updated.map { TransactionWithBlock(transaction: $0, blockHeight: block?.height) }).map { transactionInfoConverter.transactionInfo(fromTransaction: $0) }

            delegate?.transactionsUpdated(inserted: insertedInfos, updated: updatedInfos)
        } catch {
            // the notification for this batch is skipped; the transactions are still in storage and are listed on the next read
            logger?.storageError(error, context: ["DataProvider", "onUpdate"])
        }

        balanceUpdateSubject.send()
    }

    func onDelete(transactionHashes: [String]) {
        delegate?.transactionsDeleted(hashes: transactionHashes)

        balanceUpdateSubject.send()
    }

    func onInsert(block: Block) {
        if block.height > (lastBlockInfo?.height ?? 0) {
            let lastBlockInfo = blockInfo(fromBlock: block)

            lastBlockInfoQueue.async {
                self._lastBlockInfo = lastBlockInfo
            }

            delegate?.lastBlockInfoUpdated(lastBlockInfo: lastBlockInfo)

            balanceUpdateSubject.send()
        }
    }
}

extension DataProvider: IDataProvider {
    var lastBlockInfo: BlockInfo? {
        lastBlockInfoQueue.sync {
            _lastBlockInfo
        }
    }

    func transactions(fromUid: String?, type: TransactionFilterType?, descending: Bool, limit: Int?) throws -> [TransactionInfo] {
        var resolvedTimestamp: Int? = nil
        var resolvedOrder: Int? = nil

        if let fromUid, let transaction = try storage.validOrInvalidTransaction(byUid: fromUid) {
            resolvedTimestamp = transaction.timestamp
            resolvedOrder = transaction.order
        }

        let transactions = try storage.validOrInvalidTransactionsFullInfo(fromTimestamp: resolvedTimestamp, fromOrder: resolvedOrder, descending: descending, type: type, limit: limit)

        return transactions.map { transactionInfoConverter.transactionInfo(fromTransaction: $0) }
    }

    func transaction(hash: String) throws -> TransactionInfo? {
        guard let hash = hash.reversedData else {
            return nil
        }

        guard let transactionFullInfo = try storage.transactionFullInfo(byHash: hash) else {
            return nil
        }

        return transactionInfoConverter.transactionInfo(fromTransaction: transactionFullInfo)
    }

    func transactionInfo(from fullInfo: FullTransactionForInfo) -> TransactionInfo {
        transactionInfoConverter.transactionInfo(fromTransaction: fullInfo)
    }

    func debugInfo(network _: INetwork, scriptType: ScriptType, addressConverter: IAddressConverter) -> String {
        var lines = [String]()

        let pubKeys: [PublicKey]
        do {
            pubKeys = try storage.publicKeys().sorted(by: { $0.index < $1.index })
        } catch {
            return "debugInfo unavailable: \(SanitizedError.description(of: error))"
        }

        for pubKey in pubKeys {
            lines.append("acc: \(pubKey.account) - inx: \(pubKey.index) - ext: \(pubKey.external) : \((try? addressConverter.convert(publicKey: pubKey, type: scriptType))?.stringValue ?? "n/a")")
        }
        lines.append("PUBLIC KEYS COUNT: \(pubKeys.count)")
        return lines.joined(separator: "\n")
    }

    func rawTransaction(transactionHash: String) throws -> String? {
        guard let hash = transactionHash.reversedData else {
            return nil
        }

        if let rawTransaction = try storage.transactionFullInfo(byHash: hash)?.rawTransaction {
            return rawTransaction
        }

        return try storage.invalidTransaction(byHash: hash)?.rawTransaction
    }
}
