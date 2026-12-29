import Foundation
import HsToolKit

class PendingTransactionProcessor {
    /// What the async send path asks of the write that stores a created transaction. The synchronous sends ask nothing.
    struct CommitChecks: Equatable {
        /// False for a replacement, which spends the outputs the replaced transaction spends.
        let checksInputs: Bool
    }

    /// Set by the async send path for the duration of `processCreated`.
    @TaskLocal static var commitChecks: CommitChecks?

    private let storage: IStorage
    private let extractor: ITransactionExtractor
    private let publicKeyManager: IPublicKeyManager
    private let irregularOutputFinder: IIrregularOutputFinder
    private let conflictsResolver: ITransactionConflictsResolver
    private let ignoreIncoming: Bool

    weak var listener: IBlockchainDataListener?
    weak var transactionListener: ITransactionListener?

    private let queue: DispatchQueue
    private let logger: Logger

    private var notMineTransactions = Set<Data>()

    init(storage: IStorage, extractor: ITransactionExtractor, publicKeyManager: IPublicKeyManager, irregularOutputFinder: IIrregularOutputFinder,
         conflictsResolver: ITransactionConflictsResolver, ignoreIncoming: Bool, listener: IBlockchainDataListener? = nil, queue: DispatchQueue, logger: Logger)
    {
        self.storage = storage
        self.extractor = extractor
        self.publicKeyManager = publicKeyManager
        self.irregularOutputFinder = irregularOutputFinder
        self.conflictsResolver = conflictsResolver
        self.ignoreIncoming = ignoreIncoming
        self.listener = listener
        self.queue = queue
        self.logger = logger
    }

    private func relay(transaction: Transaction, order: Int) {
        transaction.status = .relayed
        transaction.order = order
    }

    private func resolveConflicts(transaction: FullTransaction, updated: inout [Transaction]) throws {
        let conflictingTransactions = try conflictsResolver.transactionsConflicting(withPendingTransaction: transaction)

        for conflictingTransaction in conflictingTransactions {
            for descendantTransaction in try storage.descendantTransactions(of: conflictingTransaction.dataHash) {
                descendantTransaction.conflictingTxHash = transaction.header.dataHash
                try storage.update(transaction: descendantTransaction)
                updated.append(descendantTransaction)
            }
        }
    }
}

extension PendingTransactionProcessor: IPendingTransactionProcessor {
    func processReceived(transactions: [FullTransaction], skipCheckBloomFilter: Bool) throws {
        var needToUpdateBloomFilter = false

        var updated = [Transaction]()
        var inserted = [Transaction]()

        // A throw on a later transaction must not drop what is already stored: remember it, stop, and still report the rest
        var processingError: Error?

        queue.sync {
            do {
                for (index, transaction) in transactions.inTopologicalOrder().enumerated() {
                    if notMineTransactions.contains(transaction.header.dataHash) {
                        // already processed this transaction with same state
                        continue
                    }

                    let invalidTransaction = try storage.invalidTransaction(byHash: transaction.header.dataHash)
                    if invalidTransaction != nil {
                        // if some peer send us transaction after it's invalidated, we must ignore it
                        continue
                    }

                    if let existingTransaction = try storage.transaction(byHash: transaction.header.dataHash) {
                        try resolveConflicts(transaction: transaction, updated: &updated)

                        if existingTransaction.status == .relayed {
                            // if comes again from memPool we don't need to update it
                            continue
                        }

                        relay(transaction: existingTransaction, order: index)

                        try storage.update(transaction: existingTransaction)
                        updated.append(existingTransaction)

                        continue
                    }

                    relay(transaction: transaction.header, order: index)
                    try extractor.extract(transaction: transaction)
                    transactionListener?.onReceive(transaction: transaction)

                    guard transaction.header.isMine else {
                        notMineTransactions.insert(transaction.header.dataHash)

                        for tx in try conflictsResolver.incomingPendingTransactionsConflicting(with: transaction) {
                            // Former incoming transaction is conflicting with current transaction
                            tx.conflictingTxHash = transaction.header.dataHash
                            try storage.update(transaction: tx)
                            updated.append(tx)
                        }

                        continue
                    }

                    try resolveConflicts(transaction: transaction, updated: &updated)
                    if ignoreIncoming, transaction.metaData.type == .incoming {
                        continue
                    }

                    try storage.add(transaction: transaction)
                    inserted.append(transaction.header)

                    let needToCheckDoubleSpend = !transaction.header.isOutgoing
                    if !skipCheckBloomFilter {
                        needToUpdateBloomFilter = needToUpdateBloomFilter ||
                            needToCheckDoubleSpend ||
                            gapShiftsOrUnknown() ||
                            irregularOutputFinder.hasIrregularOutput(outputs: transaction.outputs)
                    }
                }
            } catch {
                processingError = error
            }
        }

        if !updated.isEmpty || !inserted.isEmpty {
            listener?.onUpdate(updated: updated, inserted: inserted, inBlock: nil)
        }

        if needToUpdateBloomFilter {
            // the expired filter is what the caller must act on; the error is only logged
            if let processingError {
                logger.storageError(processingError, context: ["PendingTransactionProcessor", "processReceived"])
            }

            throw BloomFilterManager.BloomFilterExpired()
        }

        if let processingError {
            throw processingError
        }
    }

    func processCreated(transaction: FullTransaction) throws {
        guard try storage.transaction(byHash: transaction.header.dataHash) == nil else {
            throw TransactionCreator.CreationError.transactionAlreadyExists
        }

        try extractor.extract(transaction: transaction)
        logger.debug("Saving in storage", context: ["Send", transaction.uid], save: true)

        if let commitChecks = Self.commitChecks {
            // Decided inside the write that stores the transaction: a send cancelled before the write began, or whose inputs
            // were spent or lost their funding output while the signer worked, stores and broadcasts nothing.
            try storage.add(createdTransaction: transaction, checksInputs: commitChecks.checksInputs, commitCheck: {
                try Task.checkCancellation()
            })
        } else {
            try storage.add(transaction: transaction)
        }
        listener?.onUpdate(updated: [], inserted: [transaction.header], inBlock: nil)

        if irregularOutputFinder.hasIrregularOutput(outputs: transaction.outputs) {
            throw BloomFilterManager.BloomFilterExpired()
        }
    }

    /// The transaction is already stored: if the gap cannot be read, the filter is taken as expired.
    private func gapShiftsOrUnknown() -> Bool {
        do {
            return try publicKeyManager.gapShifts()
        } catch {
            logger.storageError(error, context: ["PendingTransactionProcessor", "gapShifts"])
            return true
        }
    }
}
