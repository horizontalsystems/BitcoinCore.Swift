import Foundation
import HsExtensions

enum TransactionInputSerializer {
    static func serialize(input: Input) -> Data {
        var data = Data()
        data += input.previousOutputTxHash
        data += UInt32(input.previousOutputIndex)

        let scriptLength = VarInt(input.signatureScript.count)
        data += scriptLength.serialized()
        data += input.signatureScript
        data += UInt32(input.sequence)

        return data
    }

    static func serializedOutPoint(input: InputToSign) throws -> Data {
        var data = Data()
        let output = input.previousOutput

        data += output.transactionHash
        data += UInt32(output.index)

        return data
    }

    static func serializedForSignature(inputToSign: InputToSign, forCurrentInputSignature: Bool) throws -> Data {
        var data = Data()
        let output = inputToSign.previousOutput

        data += output.transactionHash
        data += UInt32(output.index)

        if forCurrentInputSignature {
            let script: Data
            switch inputToSign.previousOutput.scriptType {
            case .p2sh:
                guard let redeemScript = inputToSign.previousOutput.redeemScript else {
                    throw SerializationError.noPreviousOutputScript
                }
                script = redeemScript
            default:
                script = output.lockingScript
            }

            let scriptLength = VarInt(script.count)
            data += scriptLength.serialized()
            data += script
        } else {
            data += VarInt(0).serialized()
        }

        data += UInt32(inputToSign.input.sequence)

        return data
    }

    static func deserialize(byteStream: ByteStream) throws -> Input {
        let previousOutputTxHash = try byteStream.read(Data.self, count: 32)
        let previousOutputIndex = try Int(byteStream.read(UInt32.self))
        let scriptLength: VarInt = try byteStream.read(VarInt.self)
        guard let scriptSize = Int(exactly: scriptLength.underlyingValue) else {
            throw BitcoinCoreErrors.Deserialization.invalidLength
        }
        let signatureScript = try byteStream.read(Data.self, count: scriptSize)
        let sequence = try Int(byteStream.read(UInt32.self))

        return Input(
            withPreviousOutputTxHash: previousOutputTxHash, previousOutputIndex: previousOutputIndex,
            script: signatureScript, sequence: sequence
        )
    }
}
