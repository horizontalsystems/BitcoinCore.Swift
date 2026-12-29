import Foundation
import HsCryptoKit
import HsExtensions

class SchnorrInputSigner {}

extension SchnorrInputSigner: IInputSigner {
    func signingRequest(transaction: Transaction, inputsToSign: [InputToSign], outputs: [Output], index: Int) throws -> InputSigningRequest {
        let pubKey = inputsToSign[index].previousOutputPublicKey
        let serializedTransaction = try TransactionSerializer.serializedForTaprootSignature(transaction: transaction, inputsToSign: inputsToSign, outputs: outputs, inputIndex: index)

        return try InputSigningRequest(
            publicKey: pubKey.raw, account: pubKey.account, index: pubKey.index, external: pubKey.external,
            digest: SchnorrHelper.hashTweak(data: serializedTransaction, tag: "TapSighash"), scheme: .schnorrTaprootKeyPath
        )
    }

    func sigScriptData(signature: Data, request: InputSigningRequest, inputToSign _: InputToSign, index: Int) throws -> [Data] {
        guard InputSignatureValidator.isValidTaprootKeyPathSignature(signature, digest: request.digest, publicKey: request.publicKey) else {
            throw BitcoinCore.SendError.invalidSignature(inputIndex: index)
        }

        return [signature]
    }
}
