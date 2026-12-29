import Foundation
import HdWalletKit

final class SourcedPublicWallet {
    private static let accountDepth: UInt8 = 3

    private let source: IHDPublicKeySource
    // The request leaves the calling queue: the caller may hold the gap-fill lock, and a source may answer it by calling `publicKeysUpdated()` at once
    private let requestQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.public-key-source-requests", qos: .utility)

    init(source: IHDPublicKeySource) {
        self.source = source
    }

    private func accountWallet(account: Int) throws -> HDWatchAccountWallet {
        guard let publicKey = source.accountPublicKey(account: account) else {
            requestQueue.async { [source] in source.requestAccountPublicKey(account: account) }
            throw BitcoinCore.PublicKeySourceError.accountPublicKeyNotAvailable(account: account)
        }

        guard publicKey.depth == Self.accountDepth else {
            throw BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: account)
        }

        return HDWatchAccountWallet(publicKey: publicKey)
    }
}

extension SourcedPublicWallet: IHDWallet {
    func publicKey(account: Int, index: Int, external: Bool) throws -> PublicKey {
        let hdPublicKey = try accountWallet(account: account).publicKey(index: index, chain: external ? .external : .internal)

        return try PublicKey(withAccount: account, index: index, external: external, hdPublicKeyData: hdPublicKey.raw)
    }

    func publicKeys(account: Int, indices: Range<UInt32>, external: Bool) throws -> [PublicKey] {
        let hdPublicKeys = try accountWallet(account: account).publicKeys(indices: indices, chain: external ? .external : .internal)

        guard hdPublicKeys.count == indices.count else {
            throw HDWallet.HDWalletError.publicKeysDerivationFailed
        }

        return try indices.map { index in
            let key = hdPublicKeys[Int(index - indices.lowerBound)]
            return try PublicKey(withAccount: account, index: Int(index), external: external, hdPublicKeyData: key.raw)
        }
    }
}
