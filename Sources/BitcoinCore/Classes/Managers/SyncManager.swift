import Combine
import Foundation
import HsToolKit

class SyncManager {
    private var cancellables = Set<AnyCancellable>()
    weak var delegate: ISyncManagerDelegate?

    private let reachabilityManager: ReachabilityManager
    private let apiSyncer: IApiSyncer
    private let peerGroup: IPeerGroup
    private let storage: IStorage
    private let logger: Logger?
    let syncMode: BitcoinCore.SyncMode

    // Guards the fields below; they are written from the main thread, event loops and the cooperative pool.
    private let lock = NSLock()
    private var initialBestBlockHeight: Int32
    private var currentBestBlockHeight: Int32
    private var foundTransactionsCount: Int = 0
    private var forceAddedBlocksTotal: Int = 0
    private var _syncState: BitcoinCore.KitState = .notSynced(error: BitcoinCore.StateError.notStarted)
    // `_syncState`'s comparison key, kept beside it so no error is formatted under the lock
    private var _syncStateKey = SyncManager.comparisonKey(.notSynced(error: BitcoinCore.StateError.notStarted))

    var syncState: BitcoinCore.KitState {
        lock.locked { _syncState }
    }

    /// Equal keys exactly when `KitState.==` holds: errors compare by their description.
    private static func comparisonKey(_ state: BitcoinCore.KitState) -> String {
        switch state {
        case .synced: return "synced"
        case let .apiSyncing(transactions): return "apiSyncing-\(transactions)"
        case .syncingStarted: return "syncingStarted"
        case let .syncing(all, downloaded): return "syncing-\(all)-\(downloaded)"
        case let .notSynced(error): return "notSynced-\(error)"
        }
    }

    private func set(syncState newState: BitcoinCore.KitState) {
        // formatted outside the lock: an error's description can be arbitrary code
        let newKey = Self.comparisonKey(newState)

        let changed = lock.locked { () -> Bool in
            guard _syncStateKey != newKey else {
                return false
            }

            _syncState = newState
            _syncStateKey = newKey
            return true
        }

        if changed {
            delegate?.kitStateUpdated(state: newState)
        }
    }

    private var syncIdle: Bool {
        guard case let .notSynced(error: error) = syncState else {
            return false
        }

        if let stateError = error as? BitcoinCore.StateError, stateError == .notStarted {
            return false
        }

        return true
    }

    private var peerGroupRunning: Bool {
        switch syncState {
        case .syncing, .synced: return true
        default: return false
        }
    }

    init(reachabilityManager: ReachabilityManager, apiSyncer: IApiSyncer, peerGroup: IPeerGroup, storage: IStorage, syncMode: BitcoinCore.SyncMode, bestBlockHeight: Int32, logger: Logger? = nil) {
        self.reachabilityManager = reachabilityManager
        self.apiSyncer = apiSyncer
        self.peerGroup = peerGroup
        self.storage = storage
        self.logger = logger
        self.syncMode = syncMode
        initialBestBlockHeight = bestBlockHeight
        currentBestBlockHeight = bestBlockHeight

        reachabilityManager.$isReachable
            .sink { [weak self] in
                self?.onChange(isReachable: $0)
            }
            .store(in: &cancellables)

        reachabilityManager.connectionTypeChangedPublisher
            .sink { [weak self] _ in
                self?.onConnectionTypeUpdated()
            }
            .store(in: &cancellables)

        BackgroundModeObserver.shared.foregroundFromExpiredBackgroundPublisher
            .sink { [weak self] _ in
                self?.onEnterForegroundFromExpiredBackground()
            }
            .store(in: &cancellables)
    }

    private func onChange(isReachable: Bool) {
        if isReachable {
            onReachable()
        } else {
            onUnreachable()
        }
    }

    private func onConnectionTypeUpdated() {
        if peerGroupRunning {
            peerGroup.reconnectPeers()
        }
    }

    private func onEnterForegroundFromExpiredBackground() {
        if peerGroupRunning {
            peerGroup.reconnectPeers()
        }
    }

    private func onReachable() {
        if syncIdle {
            startSync()
        }
    }

    private func onUnreachable() {
        if peerGroupRunning {
            peerGroup.stop()
            set(syncState: .notSynced(error: ReachabilityManager.ReachabilityError.notReachable))
        }
    }

    private func startPeerGroup() {
        set(syncState: .syncingStarted)
        peerGroup.start()
    }

    private func startInitialSync() {
        set(syncState: .apiSyncing(transactions: lock.locked { foundTransactionsCount }))
        apiSyncer.sync()
    }

    private func startSync() {
        let willSync: Bool

        do {
            willSync = try apiSyncer.willSync
        } catch {
            handle(storageError: error, context: "startSync")
            return
        }

        if willSync {
            startInitialSync()
        } else {
            startPeerGroup()
        }
    }

    /// A local storage error ends the current sync attempt; the next `start()` / reachability change retries it.
    private func handle(storageError error: Error, context: String) {
        logger?.storageError(error, context: ["SyncManager", context])
        set(syncState: .notSynced(error: error))
    }
}

extension SyncManager: ISyncManager {
    func start() {
        if case .blockchair = syncMode {
            switch syncState {
            case .apiSyncing, .syncing: return
            default: ()
            }
        } else {
            guard case .notSynced = syncState else {
                return
            }
        }

        guard reachabilityManager.isReachable else {
            set(syncState: .notSynced(error: ReachabilityManager.ReachabilityError.notReachable))
            return
        }

        startSync()
    }

    func stop() {
        // Terminated in every state: a Blockchair sync can still be finishing `syncLastBlock` after `onSyncSuccess`, and must not
        // report back after the stop. `terminate()` is idempotent in both syncers.
        apiSyncer.terminate()

        if peerGroup.started {
            peerGroup.stop()
        }

        set(syncState: .notSynced(error: BitcoinCore.StateError.notStarted))
    }
}

extension SyncManager: IApiSyncerListener {
    func onSyncSuccess() {
        let apiBlockHashesCount: Int

        do {
            apiBlockHashesCount = try storage.apiBlockHashesCount
        } catch {
            handle(storageError: error, context: "onSyncSuccess")
            return
        }

        lock.locked { forceAddedBlocksTotal = apiBlockHashesCount }

        if peerGroup.started {
            let hadFoundTransactions = lock.locked { () -> Bool in
                let found = foundTransactionsCount > 0
                foundTransactionsCount = 0
                return found
            }

            if hadFoundTransactions {
                set(syncState: .syncingStarted)
                peerGroup.refresh()
            } else {
                set(syncState: .synced)
            }
        } else {
            startPeerGroup()
        }
    }

    func onSyncFailed(error: Error) {
        set(syncState: .notSynced(error: error))
    }

    func transactionsFound(count: Int) {
        let total = lock.locked { () -> Int in
            foundTransactionsCount += count
            return foundTransactionsCount
        }
        set(syncState: .apiSyncing(transactions: total))
    }
}

extension SyncManager: IBlockSyncListener {
    func blocksSyncFinished() {
        set(syncState: .synced)
    }

    func currentBestBlockHeightUpdated(height: Int32, maxBlockHeight: Int32) {
        let (blocksDownloaded, allBlocksToDownload) = lock.locked { () -> (Int32, Int32) in
            if currentBestBlockHeight < height {
                currentBestBlockHeight = height
            }

            return (currentBestBlockHeight - initialBestBlockHeight, maxBlockHeight - initialBestBlockHeight)
        }

        if allBlocksToDownload <= 0 || allBlocksToDownload <= blocksDownloaded {
            set(syncState: .synced)
        } else {
            set(syncState: .syncing(all: Int(allBlocksToDownload), downloaded: Int(blocksDownloaded)))
        }
    }

    func blockForceAdded() {
        guard case .blockchair = syncMode else {
            set(syncState: .syncingStarted)
            return
        }

        let apiBlockHashesCount: Int

        do {
            apiBlockHashesCount = try storage.apiBlockHashesCount
        } catch {
            handle(storageError: error, context: "blockForceAdded")
            return
        }

        let forceAddedBlocksTotal = lock.locked { self.forceAddedBlocksTotal }
        let forceAddedBlocks = forceAddedBlocksTotal - apiBlockHashesCount

        if forceAddedBlocksTotal == 0 || forceAddedBlocks >= forceAddedBlocksTotal {
            set(syncState: .synced)
        } else {
            set(syncState: .syncing(all: forceAddedBlocksTotal, downloaded: forceAddedBlocks))
        }
    }
}
