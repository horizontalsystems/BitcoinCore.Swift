import Foundation

class TransactionPublicKeySetter {
    let storage: IStorage

    init(storage: IStorage) {
        self.storage = storage
    }
}

extension TransactionPublicKeySetter: ITransactionExtractor {
    public func extract(transaction: FullTransaction) throws {
        for output in transaction.outputs {
            if let payload = output.lockingScriptPayload {
                var publicKey: PublicKey? = nil

                switch output.scriptType {
                case .p2pk:
                    publicKey = try storage.publicKey(raw: payload)
                case .p2pkh:
                    publicKey = try storage.publicKey(hashP2pkh: payload)
                case .p2sh:
                    if let _publicKey = try storage.publicKey(hashP2wpkhWrappedInP2sh: payload) {
                        publicKey = _publicKey
                        output.scriptType = .p2wpkhSh
                    }
                case .p2wpkh:
                    publicKey = try storage.publicKey(hashP2pkh: payload)
                case .p2tr:
                    publicKey = try storage.publicKey(convertedForP2tr: payload)
                default: ()
                }

                if let publicKey {
                    output.set(publicKey: publicKey)
                }
            }
        }
    }
}
