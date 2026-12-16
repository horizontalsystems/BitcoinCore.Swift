import Foundation
import HdWalletKit
import HsToolKit

class AccountPublicKeyManager {
    private let restoreKeyConverter: IRestoreKeyConverter
    private let storage: IStorage
    private let hdWallet: IHDAccountWallet
    private let gapLimit: Int
    weak var bloomFilterManager: IBloomFilterManager?

    init(storage: IStorage, hdWallet: IHDAccountWallet, gapLimit: Int, restoreKeyConverter: IRestoreKeyConverter) {
        self.storage = storage
        self.hdWallet = hdWallet
        self.gapLimit = gapLimit
        self.restoreKeyConverter = restoreKeyConverter
    }

    private func fillGap(publicKeysWithUsedStates: [PublicKeyWithUsedState], external: Bool) throws {
        let publicKeys = publicKeysWithUsedStates.filter { $0.publicKey.external == external }
        let gapKeysCount = gapKeysCount(publicKeyResults: publicKeys)
        var keys = [PublicKey]()

        if gapKeysCount < gapLimit {
            let allKeys = publicKeys.sorted(by: { $0.publicKey.index < $1.publicKey.index })
            let lastIndex = allKeys.last?.publicKey.index ?? -1
            let newKeysStartIndex = lastIndex + 1
            let indices = UInt32(newKeysStartIndex) ..< UInt32(newKeysStartIndex + gapLimit - gapKeysCount)

            keys = try hdWallet.publicKeys(indices: indices, external: external)
        }

        try addKeys(keys: keys)
    }

    private func gapKeysCount(publicKeyResults publicKeysWithUsedStates: [PublicKeyWithUsedState]) -> Int {
        if let lastUsedKey = publicKeysWithUsedStates.filter(\.used).sorted(by: { $0.publicKey.index < $1.publicKey.index }).last {
            return publicKeysWithUsedStates.filter { $0.publicKey.index > lastUsedKey.publicKey.index }.count
        } else {
            return publicKeysWithUsedStates.count
        }
    }

    private func publicKey(external: Bool) throws -> PublicKey {
        guard let unusedKey = try storage.publicKeysWithUsedState()
            .filter({ $0.publicKey.external == external && !$0.used })
            .sorted(by: { $0.publicKey.index < $1.publicKey.index })
            .first
        else {
            throw PublicKeyManager.PublicKeyManagerError.noUnusedPublicKey
        }

        return unusedKey.publicKey
    }
}

extension AccountPublicKeyManager: IPublicKeyManager {
    func usedPublicKeys(change: Bool) throws -> [PublicKey] {
        try storage.publicKeysWithUsedState().compactMap { ($0.used && $0.publicKey.external == !change) ? $0.publicKey : nil }
    }

    func changePublicKey() throws -> PublicKey {
        try publicKey(external: false)
    }

    func receivePublicKey() throws -> PublicKey {
        try publicKey(external: true)
    }

    func fillGap() throws {
        let publicKeysWithUsedStates = try storage.publicKeysWithUsedState()

        try fillGap(publicKeysWithUsedStates: publicKeysWithUsedStates, external: true)
        try fillGap(publicKeysWithUsedStates: publicKeysWithUsedStates, external: false)

        try bloomFilterManager?.regenerateBloomFilter()
    }

    func addKeys(keys: [PublicKey]) throws {
        guard !keys.isEmpty else {
            return
        }

        try storage.add(publicKeys: keys)
    }

    func gapShifts() throws -> Bool {
        let publicKeysWithUsedStates = try storage.publicKeysWithUsedState()

        if gapKeysCount(publicKeyResults: publicKeysWithUsedStates.filter(\.publicKey.external)) < gapLimit {
            return true
        }

        if gapKeysCount(publicKeyResults: publicKeysWithUsedStates.filter { !$0.publicKey.external }) < gapLimit {
            return true
        }

        return false
    }

    public func publicKey(byPath path: String) throws -> PublicKey {
        let parts = path.split(separator: "/")

        guard parts.count == 2, let external = Int(parts[0]), let index = Int(parts[1]) else {
            throw PublicKeyManager.PublicKeyManagerError.invalidPath
        }

        if let publicKey = try storage.publicKey(byPath: "0'/\(path)") {
            return publicKey
        }

        return try hdWallet.publicKey(index: index, external: external == 0)
    }
}

extension AccountPublicKeyManager: IBloomFilterProvider {
    func filterElements() throws -> [Data] {
        var elements = [Data]()

        for publicKey in try storage.publicKeys() {
            elements.append(contentsOf: restoreKeyConverter.bloomFilterElements(publicKey: publicKey))
        }

        return elements
    }
}

extension AccountPublicKeyManager {
    public static func instance(storage: IStorage, hdWallet: IHDAccountWallet, gapLimit: Int, restoreKeyConverter: IRestoreKeyConverter, logger: Logger? = nil) -> AccountPublicKeyManager {
        let addressManager = AccountPublicKeyManager(storage: storage, hdWallet: hdWallet, gapLimit: gapLimit, restoreKeyConverter: restoreKeyConverter)

        do {
            try addressManager.fillGap()
        } catch {
            // retried on the next sync (`BlockSyncer.prepareForDownload` fills the gap again)
            logger?.storageError(error, context: ["AccountPublicKeyManager", "instance"])
        }

        return addressManager
    }
}
