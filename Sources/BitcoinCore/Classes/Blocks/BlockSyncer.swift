import Foundation
import HsToolKit

class BlockSyncer {
    weak var listener: IBlockSyncListener?
    private let storage: IStorage

    private let checkpoint: Checkpoint
    private let factory: IFactory
    private let transactionProcessor: IBlockTransactionProcessor
    private let blockchain: IBlockchain
    private let publicKeyManager: IPublicKeyManager

    private let hashCheckpointThreshold: Int
    private let state: BlockSyncerState

    private let logger: Logger?

    init(storage: IStorage, checkpoint: Checkpoint, factory: IFactory, transactionProcessor: IBlockTransactionProcessor,
         blockchain: IBlockchain, publicKeyManager: IPublicKeyManager, hashCheckpointThreshold: Int, logger: Logger?, state: BlockSyncerState)
    {
        self.storage = storage
        self.checkpoint = checkpoint
        self.factory = factory
        self.transactionProcessor = transactionProcessor
        self.blockchain = blockchain
        self.publicKeyManager = publicKeyManager
        self.hashCheckpointThreshold = hashCheckpointThreshold
        self.logger = logger
        self.state = state
    }

    var localDownloadedBestBlockHeight: Int32 {
        get throws {
            let height = try storage.lastBlock?.height
            return Int32(clamping: height ?? 0)
        }
    }

    var localKnownBestBlockHeight: Int32 {
        get throws {
            let blockchainHashes = try storage.blockchainBlockHashes
            let existingHashesCount = try storage.blocksCount(headerHashes: blockchainHashes.map(\.headerHash))
            return try Int32(clamping: Int(localDownloadedBestBlockHeight) + blockchainHashes.count - existingHashesCount)
        }
    }

    // We need to clear block hashes when sync peer is disconnected
    private func clearBlockHashes() throws {
        try storage.deleteBlockchainBlockHashes()
    }

    private func clearPartialBlocks() throws {
        var excludedHashes = [checkpoint.block.headerHash]
        checkpoint.additionalBlocks.forEach { excludedHashes.append($0.headerHash) }

        let blockHashes = try storage.blockHashHeaderHashes(except: excludedHashes)
        let blocksToDelete = try storage.blocks(byHexes: blockHashes)
        let partialBlocksToDelete = blocksToDelete.filter(\.partial)

        try blockchain.deleteBlocks(blocks: partialBlocksToDelete)
    }

    private func handlePartialBlocks() throws {
        // read before fillGap: a TransactionSyncer failure while it runs keeps the flag set
        let generation = state.partialBlocksGeneration

        do {
            try publicKeyManager.fillGap()
        } catch _ as BitcoinCore.PublicKeySourceError {
            // The known accounts are filled and watched, and sync goes on with them. Kept partial, the same blocks would be
            // downloaded again and again until the key of the look-ahead account arrives.
        }

        state.clearPartialBlocks(ifUnchangedSince: generation)
    }
}

extension BlockSyncer: IBlockSyncer {
    func prepareForDownload() {
        // A failed fillGap does not stop the cleanup; clearBlockHashes depends on clearPartialBlocks; handleFork runs regardless
        do {
            try handlePartialBlocks()
        } catch {
            // the bloom filter may be stale: blocks downloaded until the gap is filled are marked partial and downloaded again
            logger?.storageError(error, context: ["BlockSyncer", "prepareForDownload", "fillGap"])
            state.iteration(hasPartialBlocks: true)
        }

        do {
            try clearPartialBlocks()

            // only after the partial blocks are gone: they are found through their block hash rows,
            // so deleting the rows first would orphan them
            do {
                try clearBlockHashes()
            } catch {
                logger?.storageError(error, context: ["BlockSyncer", "prepareForDownload", "clearBlockHashes"])
            }
        } catch {
            logger?.storageError(error, context: ["BlockSyncer", "prepareForDownload", "clearPartialBlocks"])
        }

        do {
            try blockchain.handleFork()
        } catch {
            logger?.storageError(error, context: ["BlockSyncer", "prepareForDownload", "handleFork"])
        }
    }

    func downloadStarted() {}

    func downloadIterationCompleted() {
        guard state.iterationHasPartialBlocks else {
            return
        }

        do {
            try handlePartialBlocks()
        } catch {
            logger?.storageError(error, context: ["BlockSyncer", "downloadIterationCompleted"])
        }
    }

    func downloadCompleted() {
        do {
            try blockchain.handleFork()
        } catch {
            logger?.storageError(error, context: ["BlockSyncer", "downloadCompleted"])
        }
    }

    func downloadFailed() {
        prepareForDownload()
    }

    func getBlockHashes(limit: Int) throws -> [BlockHash] {
        try storage.blockHashesSortedBySequenceAndHeight(limit: limit)
    }

    func getBlockLocatorHashes(peerLastBlockHeight: Int32) throws -> [Data] {
        var blockLocatorHashes = [Data]()

        if let lastBlockHash = try storage.lastBlockchainBlockHash {
            blockLocatorHashes.append(lastBlockHash.headerHash)
        } else {
            for block in try storage.blocks(heightGreaterThan: checkpoint.block.height, sortedBy: Block.Columns.height, limit: 10) {
                blockLocatorHashes.append(block.headerHash)
            }
        }

        if let peerLastBlock = try storage.block(byHeight: Int(peerLastBlockHeight)) {
            if !blockLocatorHashes.contains(peerLastBlock.headerHash) {
                blockLocatorHashes.append(peerLastBlock.headerHash)
            }
        } else {
            blockLocatorHashes.append(checkpoint.block.headerHash)
        }

        return blockLocatorHashes
    }

    func add(blockHashes: [Data]) throws {
        var lastOrder = try storage.lastBlockHash?.sequence ?? 0
        let existingHashes = try storage.blockHashHeaderHashes

        let blockHashes: [BlockHash] = blockHashes
            .filter {
                !existingHashes.contains($0)
            }.map {
                lastOrder += 1
                return factory.blockHash(withHeaderHash: $0, height: 0, order: lastOrder)
            }

        try storage.add(blockHashes: blockHashes)
    }

    func handle(merkleBlock: MerkleBlock, maxBlockHeight: Int32) throws {
        let block: Block

        do {
            if let height = merkleBlock.height {
                block = try blockchain.forceAdd(merkleBlock: merkleBlock, height: height)
            } else {
                block = try blockchain.connect(merkleBlock: merkleBlock)
            }

            do {
                try transactionProcessor.processReceived(transactions: merkleBlock.transactions, inBlock: block, skipCheckBloomFilter: state.iterationHasPartialBlocks)
            } catch _ as BloomFilterManager.BloomFilterExpired {
                state.iteration(hasPartialBlocks: true)
            }
        } catch {
            // The header may already be stored (it is inserted before its transactions are processed). Marked partial,
            // it is deleted and downloaded again by prepareForDownload instead of being skipped. A no-op if it was not stored.
            do {
                try storage.setBlockPartial(hash: merkleBlock.headerHash)
            } catch {
                logger?.storageError(error, context: ["BlockSyncer", "handle(merkleBlock:)", "setBlockPartial"])
            }

            throw error
        }

        if state.iterationHasPartialBlocks {
            try storage.setBlockPartial(hash: block.headerHash)
        } else {
            try storage.deleteBlockHash(byHash: block.headerHash)
        }

        if merkleBlock.height != nil {
            listener?.blockForceAdded()
        } else {
            listener?.currentBestBlockHeightUpdated(height: Int32(clamping: block.height), maxBlockHeight: maxBlockHeight)
        }
    }
}

extension BlockSyncer {
    public static func instance(storage: IStorage, checkpoint: Checkpoint, factory: IFactory,
                                transactionProcessor: IBlockTransactionProcessor, blockchain: IBlockchain, publicKeyManager: IPublicKeyManager,
                                hashCheckpointThreshold: Int = 100, logger: Logger? = nil, state: BlockSyncerState = BlockSyncerState()) -> BlockSyncer
    {
        let syncer = BlockSyncer(storage: storage, checkpoint: checkpoint, factory: factory, transactionProcessor: transactionProcessor,
                                 blockchain: blockchain, publicKeyManager: publicKeyManager, hashCheckpointThreshold: hashCheckpointThreshold, logger: logger, state: state)

        return syncer
    }
}
