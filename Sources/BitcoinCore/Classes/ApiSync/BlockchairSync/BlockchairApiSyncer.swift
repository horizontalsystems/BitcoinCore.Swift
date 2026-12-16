import Combine
import Foundation
import HsExtensions
import HsToolKit
import ObjectMapper

class BlockchairApiSyncer {
    weak var listener: IApiSyncerListener?
    // Guards `task` and `syncId`; `sync()` and `terminate()` are called from several threads
    private let syncLock = NSLock()
    private var task: AnyTask?
    private var syncId: UUID? // non-nil while a sync runs

    private let storage: IStorage
    private let gapLimit: Int
    private let restoreKeyConverter: IRestoreKeyConverter
    private var transactionProvider: IApiTransactionProvider
    private var lastBlockProvider: BlockchairLastBlockProvider
    private let publicKeyManager: IPublicKeyManager
    private let blockchain: Blockchain
    private let apiSyncStateManager: ApiSyncStateManager
    private let logger: Logger?

    init(storage: IStorage, gapLimit: Int, restoreKeyConverter: IRestoreKeyConverter,
         transactionProvider: IApiTransactionProvider, lastBlockProvider: BlockchairLastBlockProvider,
         publicKeyManager: IPublicKeyManager, blockchain: Blockchain,
         apiSyncStateManager: ApiSyncStateManager, logger: Logger? = nil)
    {
        self.storage = storage
        self.gapLimit = gapLimit
        self.restoreKeyConverter = restoreKeyConverter
        self.transactionProvider = transactionProvider
        self.lastBlockProvider = lastBlockProvider
        self.publicKeyManager = publicKeyManager
        self.blockchain = blockchain
        self.apiSyncStateManager = apiSyncStateManager
        self.logger = logger
    }

    private func scan(id: UUID) async throws {
        let allKeys = try storage.publicKeys()
        // the cutoff of the last fully completed scan, so a retry rescans what a failed attempt may have missed
        let stopHeight = try apiSyncStateManager.scanStopHeight()
        // read once before the first batch: blocks stored while the scan runs must not move the next cutoff past them
        let cutoffHeight = try storage.downloadedTransactionsBestBlockHeight
        try await fetchRecursive(id: id, keys: allKeys, allKeys: allKeys, stopHeight: stopHeight)
        try Task.checkCancellation()
        // the whole scan, every recursive batch, succeeded: only now does the cutoff advance
        try apiSyncStateManager.setScanCompleted(cutoffHeight: cutoffHeight)
        try apiSyncStateManager.setRestored(true)
    }

    private func fetchRecursive(id: UUID, keys: [PublicKey], allKeys: [PublicKey], stopHeight: Int) async throws {
        var addressMap = [String: PublicKey]()
        var addresses = [String]()

        for key in keys {
            let restoreKeys = restoreKeyConverter.keysForApiRestore(publicKey: key)
            for address in restoreKeys {
                addresses.append(address)
                addressMap[address] = key
            }
        }

        let transactionItems = try await transactionProvider.transactions(addresses: addresses, stopHeight: stopHeight)
        var blockHashes = [BlockHash]()
        var blockHashPublicKeys = [BlockHashPublicKey]()

        for transactionItem in transactionItems {
            guard let hash = transactionItem.blockHash.hs.reversedHexData else {
                continue
            }

            var blockHash: BlockHash
            if let existing = blockHashes.first(where: { $0.headerHash == hash }) {
                blockHash = existing
            } else {
                blockHash = BlockHash(headerHash: hash, height: transactionItem.blockHeight, order: 0)
                blockHashes.append(blockHash)
            }

            for addressItem in transactionItem.apiAddressItems {
                if let address = addressItem.address, let publicKey = addressMap[address] {
                    blockHashPublicKeys.append(
                        BlockHashPublicKey(blockHash: hash, publicKeyPath: publicKey.path)
                    )
                } else if let publicKey = addressMap[addressItem.script] {
                    blockHashPublicKeys.append(
                        BlockHashPublicKey(blockHash: hash, publicKeyPath: publicKey.path)
                    )
                }
            }
        }

        // a sync replaced by a newer one (or terminated) stops before writing
        try Task.checkCancellation()
        try storage.add(blockHashes: blockHashes)
        try storage.add(blockHashPublicKeys: blockHashPublicKeys)
        notifyIfCurrent(id: id) { $0.transactionsFound(count: transactionItems.count) }

        try publicKeyManager.fillGap()
        let _allKeys = try storage.publicKeys()
        let newKeys = _allKeys.filter { !allKeys.contains($0) }

        if !newKeys.isEmpty {
            try await fetchRecursive(id: id, keys: newKeys, allKeys: _allKeys, stopHeight: stopHeight)
        }
    }

    private func syncLastBlock() async throws {
        let blockHeaderItem = try await lastBlockProvider.lastBlockHeader()
        let header = BlockHeader(
            version: 0,
            headerHash: blockHeaderItem.hash,
            previousBlockHeaderHash: Data(),
            merkleRoot: Data(),
            timestamp: blockHeaderItem.timestamp,
            bits: 0,
            nonce: 0
        )

        try Task.checkCancellation()
        try blockchain.insertLastBlock(header: header, height: blockHeaderItem.height)
    }

    private func run(id: UUID) async {
        do {
            try await scan(id: id)
        } catch {
            handle(id: id, error: error)
            return
        }

        do {
            try await syncLastBlock()
        } catch {
            // Not fatal after a successful scan: the tip is fetched again on the next sync. A replaced or terminated
            // sync reports nothing (its cancellation, or `notifyIfCurrent` below)
            if error is CancellationError || Task.isCancelled {
                return
            }

            logger?.storageError(error, context: ["BlockchairApiSyncer", "syncLastBlock"])
        }

        notifyIfCurrent(id: id) { $0.onSyncSuccess() }
    }

    private func handle(id: UUID, error: Error) {
        notifyIfCurrent(id: id) { $0.onSyncFailed(error: error) }
    }

    /// Only the sync that currently owns `syncId` reports to the listener: a sync replaced by a newer `sync()` or stopped by
    /// `terminate()` (its task is cancelled) stays silent, so it cannot overwrite the state the newer sync reports.
    /// The check and the call are not atomic; a callback already past the check when a new sync starts is followed by the new
    /// sync's own callbacks, which win.
    private func notifyIfCurrent(id: UUID, _ notify: (IApiSyncerListener) -> Void) {
        guard syncLock.locked({ syncId == id }), let listener else {
            return
        }

        notify(listener)
    }
}

extension BlockchairApiSyncer: IApiSyncer {
    var willSync: Bool {
        true
    }

    func sync() {
        let id = UUID()

        // A new sync replaces a running one: mark it current and store its task in one critical section. Creating a Task does not
        // run its body synchronously, so the body's `finishSync` cannot run before the task is stored.
        let previousTask = syncLock.locked { () -> AnyTask? in
            syncId = id
            let previousTask = task
            task = Task { [weak self] in
                await self?.run(id: id)
                self?.finishSync(id: id)
            }.erased()

            return previousTask
        }

        // the replaced task is released, and so cancelled, here, outside the lock
        _ = previousTask
    }

    func terminate() {
        let terminatedTask = syncLock.locked { () -> AnyTask? in
            syncId = nil
            let current = task
            task = nil
            return current
        }

        // cancelled when released, outside the lock
        _ = terminatedTask
    }

    private func finishSync(id: UUID) {
        // a sync terminated and restarted meanwhile owns the flag now; leave it
        syncLock.locked {
            if syncId == id {
                syncId = nil
            }
        }
    }
}
