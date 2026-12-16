import Foundation
import HsExtensions

class Blockchain {
    private let storage: IStorage
    private var blockValidator: IBlockValidator?
    private let factory: IFactory
    weak var listener: IBlockchainDataListener?
    private var previousBlock: Block?

    init(storage: IStorage, blockValidator: IBlockValidator?, factory: IFactory, listener: IBlockchainDataListener? = nil) {
        self.storage = storage
        self.blockValidator = blockValidator
        self.factory = factory
        self.listener = listener
    }
}

extension Blockchain: IBlockchain {
    func connect(merkleBlock: MerkleBlock) throws -> Block {
        if let existingBlock = try storage.block(byHash: merkleBlock.headerHash) {
            return existingBlock
        }

        guard let previousBlock = try previousBlock ?? storage.block(byHash: merkleBlock.header.previousBlockHeaderHash),
              previousBlock.headerHash == merkleBlock.header.previousBlockHeaderHash
        else {
            throw BitcoinCoreErrors.BlockValidation.noPreviousBlock
        }

        // Validate and chain new blocks
        let block = factory.block(withHeader: merkleBlock.header, previousBlock: previousBlock)
        try blockValidator?.validate(block: block, previousBlock: previousBlock)
        block.stale = true

        try storage.add(block: block)
        listener?.onInsert(block: block)

        if block.height % 2016 == 0 {
            try storage.deleteUselessBlocks(before: block.height - 2016)
            storage.releaseMemory()
        }

        return block
    }

    func forceAdd(merkleBlock: MerkleBlock, height: Int) throws -> Block {
        if let existingBlock = try storage.block(byHash: merkleBlock.headerHash) {
            return existingBlock
        }

        let block = factory.block(withHeader: merkleBlock.header, height: height)
        try storage.add(block: block)

        listener?.onInsert(block: block)

        return block
    }

    func insertLastBlock(header: BlockHeader, height: Int) throws {
        guard try storage.block(byHash: header.headerHash) == nil else {
            return
        }

        let block = factory.block(withHeader: header, height: height)
        try storage.add(block: block)

        listener?.onInsert(block: block)
    }

    func handleFork() throws {
        guard let firstStaleHeight = try storage.block(stale: true, sortedHeight: "ASC")?.height else {
            return
        }

        let lastNotStaleHeight = try storage.block(stale: false, sortedHeight: "DESC")?.height ?? 0

        if firstStaleHeight <= lastNotStaleHeight {
            let lastStaleHeight = try storage.block(stale: true, sortedHeight: "DESC")?.height ?? firstStaleHeight

            if lastStaleHeight > lastNotStaleHeight {
                let notStaleBlocks = try storage.blocks(heightGreaterThanOrEqualTo: firstStaleHeight, stale: false)
                try deleteBlocks(blocks: notStaleBlocks)
                try storage.unstaleAllBlocks()
            } else {
                let staleBlocks = try storage.blocks(stale: true)
                try deleteBlocks(blocks: staleBlocks)
            }
        } else {
            try storage.unstaleAllBlocks()
        }
    }

    func deleteBlocks(blocks: [Block]) throws {
        let hashes = try blocks.reduce(into: [String]()) { acc, block in
            try acc.append(contentsOf: storage.transactions(ofBlock: block).map(\.dataHash.hs.reversedHex))
        }

        try storage.delete(blocks: blocks)
        listener?.onDelete(transactionHashes: hashes)
    }
}
