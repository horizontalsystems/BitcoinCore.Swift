import Foundation
import HsCryptoKit
import HsExtensions

class NetworkMessageParser: INetworkMessageParser {
    /// The hard cap on a message payload, whatever a network asks for
    static let payloadSizeCeiling = 32 * 1024 * 1024

    private let magic: UInt32
    private let maxPayloadSize: Int
    private var messageParsers = [String: IMessageParser]()

    init(magic: UInt32, maxPayloadSize: Int) {
        self.magic = magic
        self.maxPayloadSize = min(maxPayloadSize, Self.payloadSizeCeiling)
    }

    func add(parser: IMessageParser) {
        messageParsers[parser.id] = parser
    }

    func parse(data: Data) throws -> NetworkMessage? {
        guard data.count >= NetworkMessage.minimumLength else {
            return nil // incomplete header, wait for more bytes
        }

        let byteStream = ByteStream(data)

        let magic = try byteStream.read(UInt32.self).bigEndian
        guard self.magic == magic else {
            throw BitcoinCoreErrors.NetworkMessageParsing.wrongMagic
        }
        let command = try ByteStream.string(from: byteStream.read(Data.self, count: 12))
        let length = try byteStream.read(UInt32.self)
        let checksum = try byteStream.read(Data.self, count: 4)

        guard length <= maxPayloadSize else {
            throw BitcoinCoreErrors.NetworkMessageParsing.payloadTooLarge(Int(length))
        }

        guard length <= byteStream.availableBytes else {
            return nil // incomplete payload, wait for more bytes
        }
        let payload = try byteStream.read(Data.self, count: Int(length))

        let checksumConfirm = Crypto.doubleSha256(payload).prefix(4)
        guard checksum == checksumConfirm else {
            throw BitcoinCoreErrors.NetworkMessageParsing.wrongChecksum
        }

        let message: IMessage
        if let parser = messageParsers[command] {
            do {
                message = try parser.parse(data: payload)
            } catch {
                throw BitcoinCoreErrors.NetworkMessageParsing.invalidPayload(command: command, error: error)
            }
        } else {
            message = UnknownMessage(data: payload)
        }

        return NetworkMessage(magic: magic, command: command, length: length, checksum: checksum, message: message)
    }
}

class AddressMessageParser: IMessageParser {
    var id: String { "addr" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let count = try byteStream.readCount(maxItems: 1000, minItemSize: 30)

        var addressList = [NetworkAddress]()
        for _ in 0 ..< count {
            _ = try byteStream.read(UInt32.self) // Timestamp
            try addressList.append(NetworkAddress(byteStream: byteStream))
        }

        return AddressMessage(addresses: addressList)
    }
}

class GetDataMessageParser: IMessageParser {
    var id: String { "getdata" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let count = try byteStream.readCount(maxItems: 50000, minItemSize: 36)

        var inventoryItems = [InventoryItem]()
        for _ in 0 ..< count {
            let type = try byteStream.read(Int32.self)
            let hash = try byteStream.read(Data.self, count: 32)
            let item = InventoryItem(type: type, hash: hash)
            inventoryItems.append(item)
        }

        return GetDataMessage(inventoryItems: inventoryItems)
    }
}

class InventoryMessageParser: IMessageParser {
    var id: String { "inv" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let count = try byteStream.readCount(maxItems: 50000, minItemSize: 36)

        var inventoryItems = [InventoryItem]()
        var seen = Set<String>()

        for _ in 0 ..< count {
            let item = try InventoryItem(byteStream: byteStream)

            guard !seen.contains(item.hash.hs.reversedHex) else {
                continue
            }
            seen.insert(item.hash.hs.reversedHex)
            inventoryItems.append(item)
        }

        return InventoryMessage(inventoryItems: inventoryItems)
    }
}

class PingMessageParser: IMessageParser {
    var id: String { "ping" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)
        return PingMessage(nonce: try byteStream.read(UInt64.self))
    }
}

class PongMessageParser: IMessageParser {
    var id: String { "pong" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)
        return PongMessage(nonce: try byteStream.read(UInt64.self))
    }
}

class VerackMessageParser: IMessageParser {
    var id: String { "verack" }

    func parse(data _: Data) throws -> IMessage {
        VerackMessage()
    }
}

class VersionMessageParser: IMessageParser {
    var id: String { "version" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let version = try byteStream.read(Int32.self)
        let services = try byteStream.read(UInt64.self)
        let timestamp = try byteStream.read(Int64.self)
        let yourAddress = try NetworkAddress(byteStream: byteStream)
        if byteStream.availableBytes == 0 {
            return VersionMessage(version: version, services: services, timestamp: timestamp, yourAddress: yourAddress, myAddress: nil, nonce: nil, userAgent: nil, startHeight: nil, relay: nil)
        }
        let myAddress = try NetworkAddress(byteStream: byteStream)
        let nonce = try byteStream.read(UInt64.self)
        let userAgent = try byteStream.read(VarString.self)
        let startHeight = try byteStream.read(Int32.self)
        let relay: Bool? = byteStream.availableBytes == 0 ? nil : try byteStream.read(UInt8.self) != 0

        return VersionMessage(version: version, services: services, timestamp: timestamp, yourAddress: yourAddress, myAddress: myAddress, nonce: nonce, userAgent: userAgent, startHeight: startHeight, relay: relay)
    }
}

class MemPoolMessageParser: IMessageParser {
    var id: String { "mempool" }

    func parse(data _: Data) throws -> IMessage {
        MemPoolMessage()
    }
}

class MerkleBlockMessageParser: IMessageParser {
    var id: String { "merkleblock" }

    private let blockHeaderParser: IBlockHeaderParser

    init(blockHeaderParser: IBlockHeaderParser) {
        self.blockHeaderParser = blockHeaderParser
    }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let blockHeader = try blockHeaderParser.parse(byteStream: byteStream)

        let totalTransactions = try byteStream.read(UInt32.self)
        let hashesCount = try byteStream.readCount(maxItems: Int(totalTransactions), minItemSize: 32)

        var hashes = [Data]()
        for _ in 0 ..< hashesCount {
            try hashes.append(byteStream.read(Data.self, count: 32))
        }

        let flagsCount = try byteStream.readCount(maxItems: byteStream.availableBytes, minItemSize: 1)

        var flags = [UInt8]()
        for _ in 0 ..< flagsCount {
            try flags.append(byteStream.read(UInt8.self))
        }

        return MerkleBlockMessage(blockHeader: blockHeader, totalTransactions: totalTransactions, numberOfHashes: VarInt(hashesCount), hashes: hashes, numberOfFlags: VarInt(flagsCount), flags: flags)
    }
}

class TransactionMessageParser: IMessageParser {
    var id: String { "tx" }

    func parse(data: Data) throws -> IMessage {
        try TransactionMessage(transaction: TransactionSerializer.deserialize(data: data), size: data.count)
    }
}

class RejectMessageParser: IMessageParser {
    var id: String { "reject" }

    func parse(data: Data) throws -> IMessage {
        let byteStream = ByteStream(data)

        let message = try byteStream.read(VarString.self)
        let ccode = try byteStream.read(UInt8.self)
        let reason = try byteStream.read(VarString.self)
        var data = Data()

        if message.value != "version", byteStream.availableBytes >= 32 {
            data = try byteStream.read(Data.self, count: 32)
        }

        return RejectMessage(message: message, ccode: ccode, reason: reason, data: data)
    }
}

class UnknownMessageParser: IMessageParser {
    var id: String { "unknown" }

    func parse(data: Data) throws -> IMessage {
        UnknownMessage(data: data)
    }
}
