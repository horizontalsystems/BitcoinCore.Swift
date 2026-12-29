import Foundation
import HsCryptoKit
import HsExtensions

class EcdsaInputSigner {
    let network: INetwork

    init(network: INetwork) {
        self.network = network
    }
}

extension EcdsaInputSigner: IInputSigner {
    func signingRequest(transaction: Transaction, inputsToSign: [InputToSign], outputs: [Output], index: Int) throws -> InputSigningRequest {
        let input = inputsToSign[index]
        let previousOutput = input.previousOutput
        let pubKey = input.previousOutputPublicKey
        let witness = previousOutput.scriptType == .p2wpkh || previousOutput.scriptType == .p2wpkhSh

        var serializedTransaction = try TransactionSerializer.serializedForSignature(transaction: transaction, inputsToSign: inputsToSign, outputs: outputs, inputIndex: index, forked: witness || network.sigHash.forked)
        serializedTransaction += UInt32(network.sigHash.value)

        return InputSigningRequest(
            publicKey: pubKey.raw, account: pubKey.account, index: pubKey.index, external: pubKey.external,
            digest: Crypto.doubleSha256(serializedTransaction), scheme: .ecdsa
        )
    }

    func sigScriptData(signature: Data, request: InputSigningRequest, inputToSign: InputToSign, index: Int) throws -> [Data] {
        guard let derSignature = InputSignatureValidator.derEncodedEcdsaSignature(compact: signature, digest: request.digest, publicKey: request.publicKey) else {
            throw BitcoinCore.SendError.invalidSignature(inputIndex: index)
        }

        let signature = derSignature + Data([network.sigHash.value])

        switch inputToSign.previousOutput.scriptType {
        case .p2pk: return [signature]
        default: return [signature, request.publicKey]
        }
    }
}
