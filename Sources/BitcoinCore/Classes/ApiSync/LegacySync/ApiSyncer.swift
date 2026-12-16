import Foundation
import HdWalletKit
import HsExtensions
import HsToolKit

protocol IMultiAccountPublicKeyFetcher {
    var currentAccount: Int { get }
    func increaseAccount()
}

class ApiSyncer {
    weak var listener: IApiSyncerListener?

    private let tasksLock = NSLock()
    private var tasks = [UUID: AnyTask]()
    private var generation = 0 // bumped by `terminate()`; a sync of an older generation stays silent and spawns nothing

    private let storage: IStorage
    private let blockDiscovery: BlockDiscoveryBatch
    private let publicKeyManager: IPublicKeyManager
    private let multiAccountPublicKeyFetcher: IMultiAccountPublicKeyFetcher?
    private let apiSyncStateManager: ApiSyncStateManager

    private let logger: Logger?

    init(storage: IStorage, blockDiscovery: BlockDiscoveryBatch, publicKeyManager: IPublicKeyManager, multiAccountPublicKeyFetcher: IMultiAccountPublicKeyFetcher?, apiSyncStateManager: ApiSyncStateManager, logger: Logger? = nil) {
        self.storage = storage
        self.blockDiscovery = blockDiscovery
        self.publicKeyManager = publicKeyManager
        self.multiAccountPublicKeyFetcher = multiAccountPublicKeyFetcher
        self.apiSyncStateManager = apiSyncStateManager

        self.logger = logger
    }

    private func _sync(generation: Int) async {
        do {
            let array = try await blockDiscovery.discoverBlockHashes()

            let (keys, blockHashes) = array
            let sortedUniqueBlockHashes = blockHashes.unique.sorted { a, b in a.height < b.height }

            try handle(generation: generation, keys: keys, blockHashes: sortedUniqueBlockHashes)
        } catch {
            handle(generation: generation, error: error)
        }
    }

    private func handle(generation: Int, keys: [PublicKey], blockHashes: [BlockHash]) throws {
        // a terminated sync stops before writing
        try Task.checkCancellation()

        var log = ""
        if let account = multiAccountPublicKeyFetcher?.currentAccount {
            log += "Account: \(account) "
        } else {
            log += "Base account "
        }
        log += "has \(keys.count) keys and \(blockHashes.count) blocks"
        logger?.debug(log)
        try publicKeyManager.addKeys(keys: keys)

        // If gap shift is found
        if let multiAccountFetcher = multiAccountPublicKeyFetcher {
            if blockHashes.isEmpty {
                handleSuccess(generation: generation)
            } else {
                // add hashes, increase and check next account
                try storage.add(blockHashes: blockHashes)

                // a terminated sync must not advance the account of the next one
                guard isCurrent(generation: generation) else {
                    return
                }

                multiAccountFetcher.increaseAccount()
                startTask(generation: generation)
            }
        } else {
            // just add hashes and finish
            try storage.add(blockHashes: blockHashes)
            handleSuccess(generation: generation)
        }
    }

    private func handleSuccess(generation: Int) {
        guard isCurrent(generation: generation) else {
            return
        }

        do {
            try apiSyncStateManager.setRestored(true)
        } catch {
            handle(generation: generation, error: error)
            return
        }

        notifyIfCurrent(generation: generation) { $0.onSyncSuccess() }
    }

    private func handle(generation: Int, error: Error) {
        // a terminated sync fails with its cancellation; that is not an error worth saving
        guard isCurrent(generation: generation) else {
            return
        }

        // No URL or response body: legacy API sources put address lists in the URL path
        logger?.storageError(error, context: ["apiSync"])
        notifyIfCurrent(generation: generation) { $0.onSyncFailed(error: error) }
    }

    private func isCurrent(generation: Int) -> Bool {
        tasksLock.locked { self.generation == generation }
    }

    /// A sync terminated by `terminate()` stays silent. The check and the call are not atomic; a callback already past the check
    /// when `terminate()` runs is the last one of that sync.
    private func notifyIfCurrent(generation: Int, _ notify: (IApiSyncerListener) -> Void) {
        guard isCurrent(generation: generation), let listener else {
            return
        }

        notify(listener)
    }

    /// Creates and stores a task for `generation`, unless that generation was terminated. The task is created and stored under the
    /// lock, so its own removal (which takes the lock) cannot run before it is stored; creating a Task does not run its body.
    private func startTask(generation: Int) {
        let id = UUID()

        tasksLock.locked {
            guard self.generation == generation else {
                return
            }

            tasks[id] = AnyTask(Task { [weak self] in
                await self?._sync(generation: generation)
                self?.removeTask(id: id)
            })
        }
    }
}

extension ApiSyncer: IApiSyncer {
    var willSync: Bool {
        get throws {
            try !apiSyncStateManager.restored()
        }
    }

    func sync() {
        startTask(generation: tasksLock.locked { generation })
    }

    func terminate() {
        // cancelled when released, outside the lock
        let terminatedTasks = tasksLock.locked { () -> [UUID: AnyTask] in
            generation += 1
            let current = tasks
            tasks = [:]
            return current
        }
        _ = terminatedTasks
    }

    private func removeTask(id: UUID) {
        // released (and so cancelled, a no-op for a finished task) outside the lock
        let finishedTask = tasksLock.locked { tasks.removeValue(forKey: id) }
        _ = finishedTask
    }
}
