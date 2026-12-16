import Foundation
import HsToolKit

class BlockTransactionProcessor {
    private let storage: IStorage
    private let extractor: ITransactionExtractor
    private let publicKeyManager: IPublicKeyManager
    private let irregularOutputFinder: IIrregularOutputFinder
    private let conflictsResolver: TransactionConflictsResolver
    private let invalidator: TransactionInvalidator

    weak var listener: IBlockchainDataListener?
    weak var transactionListener: ITransactionListener?

    private let queue: DispatchQueue
    private let logger: Logger

    init(storage: IStorage, extractor: ITransactionExtractor, publicKeyManager: IPublicKeyManager, irregularOutputFinder: IIrregularOutputFinder,
         conflictsResolver: TransactionConflictsResolver, invalidator: TransactionInvalidator, listener: IBlockchainDataListener? = nil, queue: DispatchQueue, logger: Logger)
    {
        self.storage = storage
        self.extractor = extractor
        self.publicKeyManager = publicKeyManager
        self.irregularOutputFinder = irregularOutputFinder
        self.conflictsResolver = conflictsResolver
        self.invalidator = invalidator
        self.listener = listener
        self.queue = queue
        self.logger = logger
    }

    private func relay(transaction: Transaction, inBlock block: Block, order: Int) {
        transaction.blockHash = block.headerHash
        transaction.timestamp = block.timestamp
        transaction.conflictingTxHash = nil
        transaction.status = .relayed
        transaction.order = order
    }

    private func resolveConflicts(fullTransaction: FullTransaction) throws {
        for transaction in try conflictsResolver.transactionsConflicting(withInblockTransaction: fullTransaction) {
            transaction.conflictingTxHash = fullTransaction.header.dataHash
            logger.debug("BlockTransactionProcessor# invalidated by \(fullTransaction.uid)", context: ["Send", transaction.dUid], save: true)
            try invalidator.invalidate(transaction: transaction)
        }
    }
}

extension BlockTransactionProcessor: IBlockTransactionProcessor {
    func processReceived(transactions: [FullTransaction], inBlock block: Block, skipCheckBloomFilter: Bool) throws {
        var needToUpdateBloomFilter = false

        var updated = [Transaction]()
        var inserted = [Transaction]()
        var hasExistingTransactions = false

        try queue.sync {
            for (index, fullTransaction) in transactions.inTopologicalOrder().enumerated() {
                let transaction = fullTransaction.header
                if let existingTransaction = try storage.fullTransaction(byHash: fullTransaction.header.dataHash) {
                    if existingTransaction.header.blockHash == nil {
                        logger.debug("BlockTransactionProcessor# relaying transaction in block", context: ["Send", fullTransaction.uid], save: true)
                    }

                    try extractor.extract(transaction: existingTransaction)
                    transactionListener?.onReceive(transaction: existingTransaction)
                    relay(transaction: existingTransaction.header, inBlock: block, order: index)
                    try resolveConflicts(fullTransaction: fullTransaction)

                    try storage.update(transaction: existingTransaction)
                    updated.append(existingTransaction.header)

                    hasExistingTransactions = true
                    continue
                }

                try extractor.extract(transaction: fullTransaction)
                transactionListener?.onReceive(transaction: fullTransaction)

                guard transaction.isMine else {
                    for tx in try conflictsResolver.incomingPendingTransactionsConflicting(with: fullTransaction) {
                        tx.conflictingTxHash = fullTransaction.header.dataHash
                        logger.debug("BlockTransactionProcessor# invalidated by \(fullTransaction.uid)", context: ["Send", tx.dUid], save: true)
                        try invalidator.invalidate(transaction: tx)
                        needToUpdateBloomFilter = true
                    }

                    continue
                }

                relay(transaction: transaction, inBlock: block, order: index)
                try resolveConflicts(fullTransaction: fullTransaction)

                logger.debug("BlockTransactionProcessor# Inserted as new", context: ["Send", fullTransaction.uid], save: true)
                if let invalidTransaction = try storage.invalidTransaction(byHash: transaction.dataHash) {
                    try storage.move(invalidTransaction: invalidTransaction, toTransactions: fullTransaction)
                    updated.append(transaction)
                } else {
                    try storage.add(transaction: fullTransaction)
                    inserted.append(fullTransaction.header)
                }

                if !skipCheckBloomFilter {
                    needToUpdateBloomFilter = needToUpdateBloomFilter ||
                        gapShiftsOrUnknown() ||
                        irregularOutputFinder.hasIrregularOutput(outputs: fullTransaction.outputs)
                }
            }

            // Already-stored transactions may come from an earlier attempt that failed before its gap check: check once per block
            if hasExistingTransactions, !needToUpdateBloomFilter, !skipCheckBloomFilter {
                needToUpdateBloomFilter = gapShiftsOrUnknown()
            }
        }

        if !updated.isEmpty || !inserted.isEmpty {
            if !block.hasTransactions {
                block.hasTransactions = true
                try storage.update(block: block)
            }

            listener?.onUpdate(updated: updated, inserted: inserted, inBlock: block)
        }

        if needToUpdateBloomFilter {
            throw BloomFilterManager.BloomFilterExpired()
        }
    }

    /// The transaction is already stored: if the gap cannot be read, the filter is taken as expired,
    /// so the block is marked partial and downloaded again instead of continuing against a stale filter.
    private func gapShiftsOrUnknown() -> Bool {
        do {
            return try publicKeyManager.gapShifts()
        } catch {
            logger.storageError(error, context: ["BlockTransactionProcessor", "gapShifts"])
            return true
        }
    }
}
