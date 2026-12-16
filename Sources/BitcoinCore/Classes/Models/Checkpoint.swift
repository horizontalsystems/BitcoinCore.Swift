import Checkpoints
import Foundation
import HsExtensions

public struct Checkpoint {
    public let block: Block
    public let additionalBlocks: [Block]

    public init(block: Block, additionalBlocks: [Block]) {
        self.block = block
        self.additionalBlocks = additionalBlocks
    }

    public init(bundleName: String, network: String, blockType: CheckpointData.BlockType) throws {
        guard let blockchain = CheckpointData.Blockchain(rawValue: bundleName),
              let network = CheckpointData.Network(rawValue: network)
        else {
            throw ParseError.wrongParameters
        }

        let checkpointData = try CheckpointData(blockchain: blockchain, network: network, blockType: blockType)

        block = try Checkpoint.readBlock(data: checkpointData.block)
        additionalBlocks = try checkpointData.additionalBlocks.map { try Checkpoint.readBlock(data: $0) }
    }

    private static func readBlock(data: Data) throws -> Block {
        let byteStream = ByteStream(data)

        let version = try Int(byteStream.read(Int32.self))
        let previousBlockHeaderHash = try byteStream.read(Data.self, count: 32)
        let merkleRoot = try byteStream.read(Data.self, count: 32)
        let timestamp = try Int(byteStream.read(UInt32.self))
        let bits = try Int(byteStream.read(UInt32.self))
        let nonce = try Int(byteStream.read(UInt32.self))
        let height = try Int(byteStream.read(UInt32.self))
        let headerHash = try byteStream.read(Data.self, count: 32)

        let header = BlockHeader(
            version: version,
            headerHash: headerHash,
            previousBlockHeaderHash: previousBlockHeaderHash,
            merkleRoot: merkleRoot,
            timestamp: timestamp,
            bits: bits,
            nonce: nonce
        )

        return Block(withHeader: header, height: height)
    }
}

public extension Checkpoint {
    enum ParseError: Error {
        case wrongParameters
    }

    static func resolveCheckpoint(network: INetwork, syncMode: BitcoinCore.SyncMode, storage: IStorage) throws -> Checkpoint {
        let lastBlock = try storage.lastBlock
        let checkpoint: Checkpoint

        if syncMode == .full {
            checkpoint = try network.bip44Checkpoint
        } else {
            let lastCheckpoint = try network.lastCheckpoint

            if let block = lastBlock, block.height < lastCheckpoint.block.height {
                // When app is updated there may be case when the last block in DB is earlier than new checkpoint block.
                // In this case we set the very first checkpoint block for bip44,
                // since it surely will be earlier than the last block in DB
                checkpoint = try network.bip44Checkpoint
            } else {
                checkpoint = lastCheckpoint
            }
        }

        if lastBlock == nil {
            // one transaction: a failure must not leave the checkpoint block without its additional blocks
            try storage.save(blocks: [checkpoint.block] + checkpoint.additionalBlocks)
        }

        return checkpoint
    }
}
