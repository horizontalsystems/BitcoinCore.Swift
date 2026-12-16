import Foundation

class WatchAddressPublicKeyManager: IPublicKeyFetcher, IPublicKeyManager, IBloomFilterProvider {
    private let publicKey: WatchAddressPublicKey
    private let restoreKeyConverter: RestoreKeyConverterChain

    weak var bloomFilterManager: IBloomFilterManager?

    init(storage: IStorage, publicKey: WatchAddressPublicKey, restoreKeyConverter: RestoreKeyConverterChain) throws {
        self.publicKey = publicKey
        self.restoreKeyConverter = restoreKeyConverter

        if try !storage.publicKeys().contains(where: { $0.path == publicKey.path }) {
            try storage.add(publicKeys: [publicKey])
        }
    }

    func publicKeys(indices _: Range<UInt32>, external _: Bool) throws -> [PublicKey] {
        [publicKey]
    }

    func changePublicKey() throws -> PublicKey {
        publicKey
    }

    func receivePublicKey() throws -> PublicKey {
        publicKey
    }

    func usedPublicKeys(change _: Bool) throws -> [PublicKey] {
        []
    }

    func fillGap() throws {
        try bloomFilterManager?.regenerateBloomFilter()
    }

    func addKeys(keys _: [PublicKey]) throws {}

    func gapShifts() throws -> Bool {
        false
    }

    func publicKey(byPath _: String) throws -> PublicKey {
        throw PublicKeyManager.PublicKeyManagerError.invalidPath
    }

    func filterElements() throws -> [Data] {
        restoreKeyConverter.bloomFilterElements(publicKey: publicKey)
    }
}
