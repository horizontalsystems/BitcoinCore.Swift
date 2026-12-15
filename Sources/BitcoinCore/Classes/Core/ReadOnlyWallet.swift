import HdWalletKit

class ReadOnlyWallet {
    enum ReadOnlyWalletError: Error {
        case noKeyForGivenAccount
        case publicKeysDerivationFailed
    }

    private let keys: [Int: String] // [accountId: extendedPublicKey]
    var gapLimit: Int

    init(keys: [Int: String], gapLimit: Int) {
        self.keys = keys
        self.gapLimit = gapLimit
    }
}

extension ReadOnlyWallet: IHDWallet {
    func publicKey(account: Int, index: Int, external: Bool) throws -> PublicKey {
        guard let lowerBound = UInt32(exactly: index), lowerBound < UInt32.max else {
            throw ReadOnlyWalletError.publicKeysDerivationFailed
        }

        guard let publicKey = try publicKeys(account: account, indices: lowerBound ..< lowerBound + 1, external: external).first else {
            throw ReadOnlyWalletError.publicKeysDerivationFailed
        }

        return publicKey
    }

    func publicKeys(account: Int, indices: Range<UInt32>, external: Bool) throws -> [PublicKey] {
        guard let key = keys[account] else {
            throw ReadOnlyWalletError.noKeyForGivenAccount
        }

        let hdPublicKeys: [HDPublicKey] = try ReadOnlyHDWallet.publicKeys(extendedPublicKey: key, indices: indices, chain: external ? .external : .internal)

        guard hdPublicKeys.count == indices.count else {
            throw ReadOnlyWalletError.publicKeysDerivationFailed
        }

        return try indices.map { index in
            let key = hdPublicKeys[Int(index - indices.lowerBound)]
            return try PublicKey(withAccount: account, index: Int(index), external: external, hdPublicKeyData: key.raw)
        }
    }
}
