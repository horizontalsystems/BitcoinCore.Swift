import Foundation
import HsExtensions

enum TransactionOutputSerializer {
    static func serialize(output: Output) -> Data {
        var data = Data()

        data += output.value
        let scriptLength = VarInt(output.lockingScript.count)
        data += scriptLength.serialized()
        data += output.lockingScript

        return data
    }

    static func deserialize(byteStream: ByteStream) throws -> Output {
        let value = try Int(byteStream.read(Int64.self))
        // no coin allows negative output values; no upper bound on purpose (coins have different supplies)
        guard value >= 0 else {
            throw BitcoinCoreErrors.Deserialization.negativeValue
        }
        let scriptLength: VarInt = try byteStream.read(VarInt.self)
        guard let scriptSize = Int(exactly: scriptLength.underlyingValue) else {
            throw BitcoinCoreErrors.Deserialization.invalidLength
        }
        let lockingScript = try byteStream.read(Data.self, count: scriptSize)

        return Output(withValue: value, index: 0, lockingScript: lockingScript)
    }
}
