import Foundation
import HsCryptoKit

final class HDWalletInputSigner: @unchecked Sendable {
    enum SignError: Error {
        case noPrivateKey
    }

    private let hdWallet: IPrivateHDWallet

    init(hdWallet: IPrivateHDWallet) {
        self.hdWallet = hdWallet
    }

    func signSynchronously(_ requests: [InputSigningRequest]) throws -> [Data] {
        try requests.map { request in
            guard let privateKey = try? hdWallet.privateKeyData(account: request.account, index: request.index, external: request.external) else {
                throw SignError.noPrivateKey
            }

            switch request.scheme {
            case .ecdsa: return try Crypto.sign(data: request.digest, privateKey: privateKey, compact: true)
            case .schnorrTaprootKeyPath: return try SchnorrHelper.sign(data: request.digest, privateKey: privateKey, publicKey: request.publicKey)
            }
        }
    }
}

extension HDWalletInputSigner: ITransactionInputSigner {
    func sign(_ requests: [InputSigningRequest]) async throws -> [Data] {
        try signSynchronously(requests)
    }
}
