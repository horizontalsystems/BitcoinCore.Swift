import Foundation
import HsCryptoKit
import HsExtensions

public enum TransactionSerializer {
    public static func serialize(transaction: FullTransaction, withoutWitness: Bool = false) -> Data {
        let header = transaction.header
        var data = Data()

        data += UInt32(truncatingIfNeeded: header.version)
        if header.segWit, !withoutWitness {
            data += UInt8(0) // marker 0x00
            data += UInt8(1) // flag 0x01
        }
        data += VarInt(transaction.inputs.count).serialized()
        data += transaction.inputs.flatMap { TransactionInputSerializer.serialize(input: $0) }
        data += VarInt(transaction.outputs.count).serialized()
        data += transaction.outputs.flatMap { TransactionOutputSerializer.serialize(output: $0) }
        if header.segWit, !withoutWitness {
            data += transaction.inputs.flatMap {
                DataListSerializer.serialize(dataList: $0.witnessData)
            }
        }
        data += UInt32(header.lockTime)

        return data
    }

    public static func serializedForSignature(transaction: Transaction, inputsToSign: [InputToSign], outputs: [Output], inputIndex: Int, forked: Bool = false) throws -> Data {
        var data = Data()

        if forked { // use bip143 for new transaction digest algorithm
            data += UInt32(truncatingIfNeeded: transaction.version)

            let hashPrevouts = try inputsToSign.flatMap { input in
                try TransactionInputSerializer.serializedOutPoint(input: input)
            }
            data += Crypto.doubleSha256(Data(hashPrevouts))

            var sequences = Data()
            for inputToSign in inputsToSign {
                sequences += UInt32(inputToSign.input.sequence)
            }
            data += Crypto.doubleSha256(sequences)

            let inputToSign = inputsToSign[inputIndex]

            data += try TransactionInputSerializer.serializedOutPoint(input: inputToSign)

            switch inputToSign.previousOutput.scriptType {
            case .p2sh:
                guard let script = inputToSign.previousOutput.redeemScript else {
                    throw SerializationError.noPreviousOutputScript
                }
                let scriptLength = VarInt(script.count)
                data += scriptLength.serialized()
                data += script
            default:
                data += OpCode.push(OpCode.p2pkhStart + OpCode.push(inputToSign.previousOutputPublicKey.hashP2pkh) + OpCode.p2pkhFinish)
            }

            data += inputToSign.previousOutput.value
            data += UInt32(inputToSign.input.sequence)

            let hashOutputs = outputs.flatMap { TransactionOutputSerializer.serialize(output: $0) }
            data += Crypto.doubleSha256(Data(hashOutputs))
        } else {
            data += UInt32(truncatingIfNeeded: transaction.version)
            data += VarInt(inputsToSign.count).serialized()
            data += try inputsToSign.enumerated().flatMap { index, input in
                try TransactionInputSerializer.serializedForSignature(inputToSign: input, forCurrentInputSignature: inputIndex == index)
            }
            data += VarInt(outputs.count).serialized()
            data += outputs.flatMap { TransactionOutputSerializer.serialize(output: $0) }
        }

        data += UInt32(transaction.lockTime)

        return data
    }

    public static func serializedForTaprootSignature(transaction: Transaction, inputsToSign: [InputToSign], outputs: [Output], inputIndex: Int) throws -> Data {
        var data = Data()

        data += UInt8(0)
        data += UInt8(0) // SIGHASH_DEFAULT
        data += UInt32(truncatingIfNeeded: transaction.version)
        data += UInt32(transaction.lockTime)

        // Input outputs
        let hashPrevouts = try inputsToSign.flatMap { input in
            try TransactionInputSerializer.serializedOutPoint(input: input)
        }
        data += Crypto.sha256(Data(hashPrevouts))

        // Output values
        var outputValues = Data()
        for input in inputsToSign {
            outputValues += UInt64(truncatingIfNeeded: input.previousOutput.value)
        }
        data += Crypto.sha256(outputValues)

        // Output scriptPubKeys
        let outputLockingScripts = Data(inputsToSign.flatMap { OpCode.push($0.previousOutput.lockingScript) })
        data += Crypto.sha256(outputLockingScripts)

        // Input sequences
        var sequences = Data()
        for input in inputsToSign {
            sequences += UInt32(input.input.sequence)
        }
        data += Crypto.sha256(sequences)

        // Outputs
        let hashOutputs = outputs.flatMap { TransactionOutputSerializer.serialize(output: $0) }
        data += Crypto.sha256(Data(hashOutputs))

        data += UInt8(0) // spendType (no annex, no scriptPath)
        data += UInt32(inputIndex)

        return data
    }

    public static func deserialize(data: Data) throws -> FullTransaction {
        try deserialize(byteStream: ByteStream(data))
    }

    /// Throws `BitcoinCoreErrors.Deserialization` on truncated or malformed data.
    public static func deserialize(byteStream: ByteStream, withoutWitness: Bool = false) throws -> FullTransaction {
        let transaction = Transaction()
        var inputs = [Input]()
        var outputs = [Output]()

        transaction.version = try Int(byteStream.read(Int32.self))
        // peek at marker
        if !withoutWitness, let marker = byteStream.last {
            transaction.segWit = marker == 0
        }
        // marker, flag
        if transaction.segWit {
            _ = try byteStream.read(Int16.self)
        }

        // Minimum serialized sizes: input 41 bytes (32 hash + 4 index + 1 script length + 4 sequence), output 9 bytes (8 value + 1 script length)
        let txInCount = try byteStream.readCount(maxItems: byteStream.availableBytes, minItemSize: 41)
        for _ in 0 ..< txInCount {
            try inputs.append(TransactionInputSerializer.deserialize(byteStream: byteStream))
        }

        let txOutCount = try byteStream.readCount(maxItems: byteStream.availableBytes, minItemSize: 9)
        for i in 0 ..< txOutCount {
            let output = try TransactionOutputSerializer.deserialize(byteStream: byteStream)
            output.index = i
            outputs.append(output)
        }

        if transaction.segWit {
            for i in inputs.indices {
                inputs[i].witnessData = try DataListSerializer.deserialize(byteStream: byteStream)
            }
        }

        transaction.lockTime = try Int(byteStream.read(UInt32.self))

        return FullTransaction(header: transaction, inputs: inputs, outputs: outputs)
    }
}
