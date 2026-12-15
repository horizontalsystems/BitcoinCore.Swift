@testable import BitcoinCore
import CryptoKit
import Foundation

/// Raw payloads and message framing used by the parser tests. Everything is built byte by byte so that the
/// tests do not depend on the serializers under test.
enum NetworkMessageTestData {
    static let magic: UInt32 = 0xF9BE_B4D9
    static let maxPayloadSize = 4_000_000

    static func le<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    static func doubleSha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: Data(SHA256.hash(data: data))))
    }

    static func commandData(_ command: String) -> Data {
        var data = Data(command.utf8)
        data += Data(repeating: 0, count: max(0, 12 - data.count))
        return data.prefix(12)
    }

    /// 24-byte header + payload, with a correct checksum unless one is given.
    static func frame(command: String, payload: Data, magic: UInt32 = magic, checksum: Data? = nil, commandBytes: Data? = nil, length: UInt32? = nil) -> Data {
        var data = Data()
        data += withUnsafeBytes(of: magic.bigEndian) { Data($0) }
        data += commandBytes ?? commandData(command)
        data += le(length ?? UInt32(payload.count))
        data += checksum ?? doubleSha256(payload).prefix(4)
        data += payload
        return data
    }

    static func parser() -> NetworkMessageParser {
        let parser = NetworkMessageParser(magic: magic, maxPayloadSize: maxPayloadSize)
        parser.add(parser: AddressMessageParser())
        parser.add(parser: GetDataMessageParser())
        parser.add(parser: InventoryMessageParser())
        parser.add(parser: PingMessageParser())
        parser.add(parser: PongMessageParser())
        parser.add(parser: VerackMessageParser())
        parser.add(parser: VersionMessageParser())
        parser.add(parser: MemPoolMessageParser())
        parser.add(parser: MerkleBlockMessageParser(blockHeaderParser: BlockHeaderParser(hasher: TestHasher())))
        parser.add(parser: TransactionMessageParser())
        parser.add(parser: RejectMessageParser())
        return parser
    }

    // MARK: - Payloads

    /// services (8) + IPv6-mapped IPv4 address (16) + port (2) = 26 bytes
    static var networkAddress: Data {
        le(UInt64(1)) + Data(repeating: 0, count: 10) + Data([0xFF, 0xFF, 127, 0, 0, 1]) + Data([0x20, 0x8D])
    }

    static var addr: Data {
        Data([0x01]) + le(UInt32(1_700_000_000)) + networkAddress
    }

    static var inventory: Data {
        Data([0x01]) + le(Int32(2)) + Data(repeating: 0xAB, count: 32)
    }

    static var ping: Data {
        le(UInt64(0x0102_0304_0506_0708))
    }

    /// The fixed part of a version payload up to and including the nonce: 80 bytes
    static var versionPrefix: Data {
        le(Int32(70015)) + le(UInt64(1)) + le(Int64(1_700_000_000)) + networkAddress + networkAddress + le(UInt64(42))
    }

    /// Full version payload: prefix (80) + user agent "/x/" (4) + start height (4) + relay (1) = 89 bytes
    static var version: Data {
        versionPrefix + Data([0x03]) + Data("/x/".utf8) + le(Int32(800_000)) + Data([0x01])
    }

    static var blockHeader: Data {
        le(Int32(1)) + Data(repeating: 0x11, count: 32) + Data(repeating: 0x22, count: 32) + le(UInt32(1_700_000_000)) + le(UInt32(0x1D00_FFFF)) + le(UInt32(7))
    }

    /// header (80) + total transactions (4) + 1 hash (1 + 32) + 1 flag byte (1 + 1) = 119 bytes
    static var merkleBlock: Data {
        blockHeader + le(UInt32(1)) + Data([0x01]) + Data(repeating: 0x33, count: 32) + Data([0x01, 0x01])
    }

    /// "tx" (3) + ccode (1) + "bad" (4) + data (32) = 40 bytes
    static var reject: Data {
        Data([0x02]) + Data("tx".utf8) + Data([0x10]) + Data([0x03]) + Data("bad".utf8) + Data(repeating: 0x44, count: 32)
    }

    /// Legacy transaction with one input (empty script) and one output (empty script): 60 bytes
    static func transaction(version: Data = le(Int32(1))) -> Data {
        var data = version
        data += Data([0x01]) // input count
        data += input
        data += Data([0x01]) // output count
        data += output
        data += le(UInt32(0)) // lock time
        return data
    }

    /// previous output hash (32) + index (4) + empty script (1) + sequence (4) = 41 bytes
    static var input: Data {
        var data = Data(repeating: 0x55, count: 32)
        data += le(UInt32(0))
        data += Data([0x00])
        data += le(UInt32(0xFFFF_FFFF))
        return data
    }

    /// value (8) + empty script (1) = 9 bytes
    static var output: Data {
        le(Int64(1000)) + Data([0x00])
    }
}

struct TestHasher: IHasher {
    func hash(data: Data) -> Data {
        NetworkMessageTestData.doubleSha256(data)
    }
}
