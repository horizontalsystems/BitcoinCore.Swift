import Foundation
import HdWalletKit
import HsToolKit

class PublicKeyManager {
    enum PublicKeyManagerError: Error {
        case noUnusedPublicKey
        case invalidPath
    }

    private let restoreKeyConverter: IRestoreKeyConverter
    private let storage: IStorage
    private let hdWallet: IHDWallet
    private let gapLimit: Int
    private let fillGapLock = NSLock()
    weak var bloomFilterManager: IBloomFilterManager?

    init(storage: IStorage, hdWallet: IHDWallet, gapLimit: Int, restoreKeyConverter: IRestoreKeyConverter) {
        self.storage = storage
        self.hdWallet = hdWallet
        self.gapLimit = gapLimit
        self.restoreKeyConverter = restoreKeyConverter
    }

    private func fillGap(publicKeysWithUsedStates: [PublicKeyWithUsedState], account: Int, external: Bool) throws {
        let publicKeys = publicKeysWithUsedStates.filter { $0.publicKey.account == account && $0.publicKey.external == external }
        let gapKeysCount = gapKeysCount(publicKeyResults: publicKeys)
        var keys = [PublicKey]()

        if gapKeysCount < gapLimit {
            let allKeys = publicKeys.sorted(by: { $0.publicKey.index < $1.publicKey.index })
            let lastIndex = allKeys.last?.publicKey.index ?? -1
            let newKeysStartIndex = lastIndex + 1
            let newKeysEndIndex = newKeysStartIndex + gapLimit - gapKeysCount

            if let lastKey = allKeys.last?.publicKey {
                // An account is extended only by the wallet its stored keys came from: a source that hands over the key of another
                // wallet, purpose or account would otherwise give out addresses that the stored ones do not belong with. The last
                // stored key is derived in the same call as the new ones, so both come from one answer of the source.
                let derivedKeys = try hdWallet.publicKeys(account: account, indices: UInt32(lastIndex) ..< UInt32(newKeysEndIndex), external: external)

                guard derivedKeys.first(where: { $0.index == lastIndex })?.raw == lastKey.raw else {
                    throw BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: account)
                }

                keys = derivedKeys.filter { $0.index > lastIndex }
            } else {
                keys = try hdWallet.publicKeys(account: account, indices: UInt32(newKeysStartIndex) ..< UInt32(newKeysEndIndex), external: external)
            }
        }

        try store(keys: keys)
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
            .filter({ $0.publicKey.external == external && $0.publicKey.account == 0 && !$0.used })
            .sorted(by: { $0.publicKey.index < $1.publicKey.index })
            .first
        else {
            throw PublicKeyManagerError.noUnusedPublicKey
        }

        return unusedKey.publicKey
    }
}

extension PublicKeyManager: IPublicKeyManager {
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
        do {
            try fillGapLock.locked { try fillAccountGaps() }
        } catch let error as BitcoinCore.PublicKeySourceError {
            // The known accounts are filled: their filter is rebuilt as after any gap fill, since a caller may be here because
            // the filter expired. The caller retries for the missing account.
            try bloomFilterManager?.regenerateBloomFilter()
            throw error
        }

        try bloomFilterManager?.regenerateBloomFilter()
    }

    private func fillAccountGaps() throws {
        let publicKeysWithUsedStates = try storage.publicKeysWithUsedState()
        let requiredAccountsCount: Int

        if let lastUsedAccount = publicKeysWithUsedStates.filter(\.used).sorted(by: { $0.publicKey.account < $1.publicKey.account }).last?.publicKey.account {
            requiredAccountsCount = lastUsedAccount + 1 + 1 // One because account starts from 0, One because we must have n+1 accounts
        } else {
            requiredAccountsCount = 1
        }

        for i in 0 ..< requiredAccountsCount {
            try fillGap(publicKeysWithUsedStates: publicKeysWithUsedStates, account: i, external: true)
            try fillGap(publicKeysWithUsedStates: publicKeysWithUsedStates, account: i, external: false)
        }
    }

    /// The keys of an address scan. Held off while a gap fill runs, so that no row is added between the comparison and the write.
    func addKeys(keys: [PublicKey]) throws {
        try fillGapLock.locked { try store(keys: keys) }
    }

    private func store(keys: [PublicKey]) throws {
        guard !keys.isEmpty else {
            return
        }

        // The table replaces the row of a path that is written again. A key that differs from the stored one of its path comes
        // from another wallet, purpose or account: nothing of the batch is written.
        for key in keys {
            if let storedKey: PublicKey = try storage.publicKey(byPath: key.path), storedKey.raw != key.raw {
                throw BitcoinCore.PublicKeySourceError.invalidAccountPublicKey(account: key.account)
            }
        }

        try storage.add(publicKeys: keys)
    }

    func gapShifts() throws -> Bool {
        let publicKeysWithUsedStates = try storage.publicKeysWithUsedState()

        guard let lastAccount = publicKeysWithUsedStates.sorted(by: { $0.publicKey.account < $1.publicKey.account }).last?.publicKey.account else {
            return false
        }

        for i in 0 ..< (lastAccount + 1) {
            if gapKeysCount(publicKeyResults: publicKeysWithUsedStates.filter { $0.publicKey.account == i && $0.publicKey.external }) < gapLimit {
                return true
            }

            if gapKeysCount(publicKeyResults: publicKeysWithUsedStates.filter { $0.publicKey.account == i && !$0.publicKey.external }) < gapLimit {
                return true
            }
        }

        return false
    }

    public func publicKey(byPath path: String) throws -> PublicKey {
        let parts = path.split(separator: "/")

        guard parts.count == 3, let account = Int(parts[0]), let external = Int(parts[1]), let index = Int(parts[2]) else {
            throw PublicKeyManagerError.invalidPath
        }

        if let publicKey = try storage.publicKey(byPath: path) {
            return publicKey
        }

        return try hdWallet.publicKey(account: account, index: index, external: external == 0)
    }
}

extension PublicKeyManager: IBloomFilterProvider {
    func filterElements() throws -> [Data] {
        var elements = [Data]()

        for publicKey in try storage.publicKeys() {
            elements.append(contentsOf: restoreKeyConverter.bloomFilterElements(publicKey: publicKey))
        }

        return elements
    }
}

extension PublicKeyManager {
    static func instance(storage: IStorage, hdWallet: IHDWallet, gapLimit: Int, restoreKeyConverter: IRestoreKeyConverter, logger: Logger? = nil) -> PublicKeyManager {
        let addressManager = PublicKeyManager(storage: storage, hdWallet: hdWallet, gapLimit: gapLimit, restoreKeyConverter: restoreKeyConverter)

        do {
            try addressManager.fillGap()
        } catch {
            // retried on the next sync (`BlockSyncer.prepareForDownload` fills the gap again)
            logger?.storageError(error, context: ["PublicKeyManager", "instance"])
        }

        return addressManager
    }
}
