import Foundation
import HsExtensions

public enum DataListSerializer {
    static func serialize(dataList: [Data]) -> Data {
        var data = Data()
        data += VarInt(dataList.count).serialized()
        for witness in dataList {
            data += VarInt(witness.count).serialized() + witness
        }
        return data
    }

    static func deserialize(byteStream: ByteStream) throws -> [Data] {
        var data = [Data]()
        // every item takes at least 1 byte (its length)
        let count = try byteStream.readCount(maxItems: byteStream.availableBytes, minItemSize: 1)
        for _ in 0 ..< count {
            let dataSize = try byteStream.read(VarInt.self)
            guard let size = Int(exactly: dataSize.underlyingValue) else {
                throw BitcoinCoreErrors.Deserialization.invalidLength
            }
            try data.append(byteStream.read(Data.self, count: size))
        }

        return data
    }

    /// Only used by `[Data].fromDatabaseValue` to decode values stored in the local database. Deliberately non-throwing:
    /// `fromDatabaseValue` can't throw, and returning nil there for a non-optional column makes GRDB itself trap,
    /// so a corrupt blob decodes as an empty list instead.
    static func deserialize(data: Data) -> [Data] {
        (try? deserialize(byteStream: ByteStream(data))) ?? []
    }
}
