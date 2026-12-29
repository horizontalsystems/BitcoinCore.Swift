import Foundation

public struct InputSigningRequest: Sendable {
    public enum Scheme: Sendable {
        /// ECDSA over secp256k1. The signature is 64 bytes, compact `r | s`, with a low `s`. The kit DER-encodes it and appends the sighash byte.
        case ecdsa
        /// BIP340 Schnorr for a BIP86 key path spend. The signature is 64 bytes and must be valid for the output key, that is `publicKey`
        /// tweaked as BIP341 prescribes for a key with no script tree. The signer applies the tweak.
        case schnorrTaprootKeyPath
    }

    /// Compressed secp256k1 public key (33 bytes) of the output being spent. For `.schnorrTaprootKeyPath` it is the internal (untweaked) key.
    public let publicKey: Data
    /// Position of the key below the purpose and coin levels: `m/purpose'/coin'/account'/(external ? 0 : 1)/index`.
    /// A kit built from an account-level extended key always reports account 0.
    public let account: Int
    public let index: Int
    public let external: Bool
    /// The final 32-byte signature hash. It is signed as is, with no further hashing.
    public let digest: Data
    public let scheme: Scheme

    public init(publicKey: Data, account: Int, index: Int, external: Bool, digest: Data, scheme: Scheme) {
        self.publicKey = publicKey
        self.account = account
        self.index = index
        self.external = external
        self.digest = digest
        self.scheme = scheme
    }
}

public protocol ITransactionInputSigner: Sendable {
    /// Called once per transaction with a request for every input. Returns one 64-byte signature per request, in request order.
    /// The kit verifies every signature before the transaction is stored or broadcast, and rethrows an error thrown here unchanged.
    func sign(_ requests: [InputSigningRequest]) async throws -> [Data]
}
