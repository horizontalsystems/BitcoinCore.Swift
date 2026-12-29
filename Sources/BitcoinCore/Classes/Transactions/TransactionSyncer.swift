import Foundation
import HsToolKit

public class TransactionSyncer {
    private let storage: IStorage
    private let processor: IPendingTransactionProcessor
    private let invalidator: TransactionInvalidator
    private let publicKeyManager: IPublicKeyManager
    private let blockSyncerState: BlockSyncerState?
    private let logger: Logger?

    init(storage: IStorage, processor: IPendingTransactionProcessor, invalidator: TransactionInvalidator, publicKeyManager: IPublicKeyManager,
         blockSyncerState: BlockSyncerState? = nil, logger: Logger? = nil)
    {
        self.storage = storage
        self.processor = processor
        self.invalidator = invalidator
        self.publicKeyManager = publicKeyManager
        self.blockSyncerState = blockSyncerState
        self.logger = logger
    }
}

extension TransactionSyncer: ITransactionSyncer {
    public func newTransactions() throws -> [FullTransaction] {
        try storage.newTransactions()
    }

    public func handleRelayed(transactions: [FullTransaction]) {
        guard !transactions.isEmpty else {
            return
        }

        var needToUpdateBloomFilter = false

        do {
            try processor.processReceived(transactions: transactions, skipCheckBloomFilter: false)
        } catch _ as BloomFilterManager.BloomFilterExpired {
            needToUpdateBloomFilter = true
        } catch {
            // the transactions are skipped; a peer relays them again
            logger?.storageError(error, context: ["TransactionSyncer", "handleRelayed"])
        }

        if needToUpdateBloomFilter {
            do {
                try publicKeyManager.fillGap()
            } catch _ as BitcoinCore.PublicKeySourceError {
                // the known accounts are filled and watched; sync goes on with them until the missing account key arrives
            } catch {
                // The bloom filter stays stale: blocks downloaded from now on are marked partial, and BlockSyncer
                // fills the gap again and downloads them again once storage works
                logger?.storageError(error, context: ["TransactionSyncer", "fillGap"])
                blockSyncerState?.iteration(hasPartialBlocks: true)
            }
        }
    }

    public func handleInvalid(fullTransaction: FullTransaction) {
        do {
            try invalidator.invalidate(transaction: fullTransaction.header)
        } catch {
            logger?.storageError(error, context: ["TransactionSyncer", "handleInvalid"])
        }
    }

    public func shouldRequestTransaction(hash: Data) -> Bool {
        do {
            return try !storage.relayedTransactionExists(byHash: hash)
        } catch {
            // the peer announces the transaction again
            logger?.storageError(error, context: ["TransactionSyncer", "shouldRequestTransaction"])
            return false
        }
    }
}
