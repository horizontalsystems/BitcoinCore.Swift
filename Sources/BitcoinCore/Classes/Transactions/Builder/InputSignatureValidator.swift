import Foundation
import HsCryptoKit
import secp256k1

enum InputSignatureValidator {
    private static let signatureLength = 64

    /// Returns the DER encoding of a compact ECDSA signature after checking that it is canonical (low `s`) and valid for the digest and the public key.
    static func derEncodedEcdsaSignature(compact signature: Data, digest: Data, publicKey: Data) -> Data? {
        guard signature.count == signatureLength, digest.count == 32 else {
            return nil
        }

        let context = secp256k1.Context.raw
        let signatureBytes = [UInt8](signature)
        let digestBytes = [UInt8](digest)
        let publicKeyBytes = [UInt8](publicKey)

        var parsedSignature = secp256k1_ecdsa_signature()
        guard secp256k1_ecdsa_signature_parse_compact(context, &parsedSignature, signatureBytes) == 1 else {
            return nil
        }

        // normalize returns 1 when the signature had a high `s`
        guard secp256k1_ecdsa_signature_normalize(context, nil, &parsedSignature) == 0 else {
            return nil
        }

        var parsedPublicKey = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_parse(context, &parsedPublicKey, publicKeyBytes, publicKeyBytes.count) == 1,
              secp256k1_ecdsa_verify(context, &parsedSignature, digestBytes, &parsedPublicKey) == 1
        else {
            return nil
        }

        var length = 72
        var der = [UInt8](repeating: 0, count: length)
        guard secp256k1_ecdsa_signature_serialize_der(context, &der, &length, &parsedSignature) == 1 else {
            return nil
        }

        return Data(der.prefix(length))
    }

    /// Checks a BIP340 signature against the BIP86 output key of `publicKey`.
    static func isValidTaprootKeyPathSignature(_ signature: Data, digest: Data, publicKey: Data) -> Bool {
        guard signature.count == signatureLength, digest.count == 32, publicKey.count == 33,
              let outputKey = try? SchnorrHelper.tweakedOutputKey(publicKey: publicKey)
        else {
            return false
        }

        let context = secp256k1.Context.raw
        let signatureBytes = [UInt8](signature)
        let digestBytes = [UInt8](digest)
        let outputKeyBytes = [UInt8](outputKey)

        var parsedOutputKey = secp256k1_xonly_pubkey()
        guard secp256k1_xonly_pubkey_parse(context, &parsedOutputKey, outputKeyBytes) == 1 else {
            return false
        }

        return secp256k1_schnorrsig_verify(context, signatureBytes, digestBytes, digestBytes.count, &parsedOutputKey) == 1
    }
}
