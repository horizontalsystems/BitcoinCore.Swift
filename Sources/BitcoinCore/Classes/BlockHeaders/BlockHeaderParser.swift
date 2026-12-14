import Foundation

class BlockHeaderParser: IBlockHeaderParser {
    private let hasher: IHasher

    init(hasher: IHasher) {
        self.hasher = hasher
    }

    func parse(byteStream: ByteStream) throws -> BlockHeader {
        let version = try Int(byteStream.read(Int32.self))
        let previousBlockHeaderHash = try byteStream.read(Data.self, count: 32)
        let merkleRoot = try byteStream.read(Data.self, count: 32)
        let timestamp = try Int(byteStream.read(UInt32.self))
        let bits = try Int(byteStream.read(UInt32.self))
        let nonce = try Int(byteStream.read(UInt32.self))

        let headerData = byteStream.data.prefix(80)
        let headerHash = hasher.hash(data: headerData)

        return BlockHeader(
            version: version, headerHash: headerHash, previousBlockHeaderHash: previousBlockHeaderHash, merkleRoot: merkleRoot,
            timestamp: timestamp, bits: bits, nonce: nonce
        )
    }
}
