import Combine
import Foundation
import HsToolKit

public enum InitialDownloadEvent {
    case onAllPeersSynced
    case onPeerSynced(peer: IPeer)
    case onPeerNotSynced(peer: IPeer)
}

public class InitialBlockDownload {
    public weak var listener: IBlockSyncListener?
    private static let peerSwitchMinimumRatio = 1.5

    private var cancellables = Set<AnyCancellable>()
    private var blockSyncer: IBlockSyncer
    private let peerManager: IPeerManager
    private let merkleBlockValidator: IMerkleBlockValidator

    private var minMerkleBlocksCount: Double = 0
    private var minTransactionsCount: Double = 0
    private var minTransactionsSize: Double = 0
    private var slowPeersDisconnected = 0

    private let subject = PassthroughSubject<InitialDownloadEvent, Never>()

    // Written on peersQueue only; read from event loops, TransactionSender and statusInfo. Every access goes through `lock`.
    private let lock = NSLock()
    private var _syncedStates = [String: Bool]()
    private var _blockHashesSyncedStates = [String: Bool]()
    private var _syncedPeers = [IPeer]()
    private var _syncPeer: IPeer?
    // the last downloaded best block height read successfully; the fallback when a read fails
    private var _lastLocalDownloadedBestBlockHeight: Int32?

    private var syncedStates: [String: Bool] {
        get { lock.locked { _syncedStates } }
        set { lock.locked { _syncedStates = newValue } }
    }

    private var blockHashesSyncedStates: [String: Bool] {
        get { lock.locked { _blockHashesSyncedStates } }
        set { lock.locked { _blockHashesSyncedStates = newValue } }
    }

    private var selectNewPeer = false
    // peersQueue only
    private var blockHashesSaveFailed = false
    private let peersQueue: DispatchQueue
    private let storageErrorRetry: StorageErrorRetry
    private let checkpointHeight: Int32
    private let logger: Logger?

    public var syncedPeers: [IPeer] {
        get { lock.locked { _syncedPeers } }
        set { lock.locked { _syncedPeers = newValue } }
    }

    public var syncPeer: IPeer? {
        get { lock.locked { _syncPeer } }
        set { lock.locked { _syncPeer = newValue } }
    }

    init(blockSyncer: IBlockSyncer, peerManager: IPeerManager, merkleBlockValidator: IMerkleBlockValidator,
         peersQueue: DispatchQueue = DispatchQueue(label: "io.horizontalsystems.bitcoin-core.initial-block-download", qos: .userInitiated),
         checkpointHeight: Int = 0, logger: Logger? = nil)
    {
        self.checkpointHeight = Int32(clamping: checkpointHeight)
        self.blockSyncer = blockSyncer
        self.peerManager = peerManager
        self.merkleBlockValidator = merkleBlockValidator
        self.peersQueue = peersQueue
        storageErrorRetry = StorageErrorRetry(queue: peersQueue)
        self.logger = logger
        resetRequiredDownloadSpeed()
    }

    public var publisher: AnyPublisher<InitialDownloadEvent, Never> {
        subject.eraseToAnyPublisher()
    }

    private func syncedState(_ peer: IPeer) -> Bool {
        syncedStates[peer.host] ?? false
    }

    private func blockHashesSyncedState(_ peer: IPeer) -> Bool {
        blockHashesSyncedStates[peer.host] ?? false
    }

    /// Every change of the sync peer goes through here (on peersQueue), so a pending block-hash save failure never carries over to another peer.
    private func set(syncPeer peer: IPeer?) {
        syncPeer = peer
        blockHashesSaveFailed = false
    }

    private func localDownloadedBestBlockHeight() throws -> Int32 {
        let height = try blockSyncer.localDownloadedBestBlockHeight
        lock.locked { _lastLocalDownloadedBestBlockHeight = height }
        return height
    }

    private func assignNextSyncPeer() {
        guard syncPeer == nil else {
            return
        }

        let nonSyncedPeers = peerManager.sorted.filter { !syncedState($0) }
        if nonSyncedPeers.isEmpty {
            subject.send(.onAllPeersSynced)
        }

        if let peer = nonSyncedPeers.first(where: { $0.ready }) {
            logger?.debug("Setting sync peer to \(peer.logName)")
            set(syncPeer: peer)
            blockSyncer.downloadStarted()
            downloadBlockchain()
        }
    }

    private func downloadBlockchain() {
        do {
            try _downloadBlockchain()
        } catch {
            logger?.storageError(error, context: ["InitialBlockDownload", "downloadBlockchain"])
            pauseAfterStorageError()
        }
    }

    /// A local storage error is not the peer's fault: the peer stays connected and is only dropped as sync peer.
    /// Nothing else re-assigns a sync peer while the peers stay connected, so a retry is scheduled, backing off while the error persists.
    /// Called on peersQueue, with no task of this class running on the sync peer.
    private func pauseAfterStorageError() {
        set(syncPeer: nil)
        storageErrorRetry.schedule { [weak self] in
            // after stop there is nothing to sync with, and assignNextSyncPeer would report all peers synced
            guard let self, !peerManager.connected.isEmpty else {
                return
            }

            assignNextSyncPeer()
        }
    }

    private func _downloadBlockchain() throws {
        guard let syncPeer, syncPeer.ready else {
            return
        }

        if selectNewPeer {
            selectNewPeer = false
            blockSyncer.downloadCompleted()
            set(syncPeer: nil)
            assignNextSyncPeer()
            return
        }

        if blockHashesSaveFailed {
            // the last GetBlockHashesTask result could not be stored; asking again would only repeat it
            pauseAfterStorageError()
            return
        }

        // Every storage read happens before any task is added, so a read error never leaves a task running on the peer.
        let blockHashes = try blockSyncer.getBlockHashes(limit: 500)

        var blockHashesTask: GetBlockHashesTask?
        if !blockHashesSyncedState(syncPeer) {
            let blockLocatorHashes = try blockSyncer.getBlockLocatorHashes(peerLastBlockHeight: syncPeer.announcedLastBlockHeight)
            let expectedHashesMinCount = try max(syncPeer.announcedLastBlockHeight - blockSyncer.localKnownBestBlockHeight, 0)

            blockHashesTask = GetBlockHashesTask(hashes: blockLocatorHashes, expectedHashesMinCount: expectedHashesMinCount)
        }

        if blockHashes.isEmpty {
            syncedStates[syncPeer.host] = blockHashesSyncedStates[syncPeer.host]
        } else {
            syncPeer.add(task: GetMerkleBlocksTask(
                blockHashes: blockHashes, merkleBlockValidator: merkleBlockValidator, merkleBlockHandler: self,
                minMerkleBlocksCount: minMerkleBlocksCount, minTransactionsCount: minTransactionsCount, minTransactionsSize: minTransactionsSize
            ))
        }

        if let blockHashesTask {
            syncPeer.add(task: blockHashesTask)
        }

        if syncedState(syncPeer) {
            storageErrorRetry.reset()
            set(syncPeer: nil)
            setPeerSynced(syncPeer)
            blockSyncer.downloadCompleted()
            syncPeer.sendMempoolMessage()
            assignNextSyncPeer()
        }
    }

    private func resetRequiredDownloadSpeed() {
        minMerkleBlocksCount = 500
        minTransactionsCount = 50000
        minTransactionsSize = 100_000
    }

    private func decreaseRequiredDownloadSpeed() {
        minMerkleBlocksCount = minMerkleBlocksCount / 3
        minTransactionsCount = minTransactionsCount / 3
        minTransactionsSize = minTransactionsSize / 3
    }

    private func setPeerSynced(_ peer: IPeer) {
        syncedStates[peer.host] = true
        blockHashesSyncedStates[peer.host] = true
        syncedPeers.append(peer)

        subject.send(.onPeerSynced(peer: peer))

        do {
            if try localDownloadedBestBlockHeight() >= peer.announcedLastBlockHeight {
                // Some peers fail to send InventoryMessage within expected time
                // and become 'synced' in InitialBlockDownload without sending all of their blocks.
                // In such case, we assume not all blocks are downloaded
                listener?.blocksSyncFinished()
            }
        } catch {
            logger?.storageError(error, context: ["InitialBlockDownload", "setPeerSynced"])
        }
    }

    private func setPeerNotSynced(_ peer: IPeer) {
        syncedStates[peer.host] = false
        blockHashesSyncedStates[peer.host] = false
        if let index = syncedPeers.firstIndex(where: { $0.equalTo(peer) }) {
            syncedPeers.remove(at: index)
        }
        subject.send(.onPeerNotSynced(peer: peer))
    }

    public func subscribeTo(publisher: AnyPublisher<PeerGroupEvent, Never>) {
        publisher
            .sink { [weak self] event in
                switch event {
                case .onStart: self?.onStart()
                case .onStop: self?.onStop()
                case let .onPeerCreate(peer): self?.onPeerCreate(peer: peer)
                case let .onPeerConnect(peer): self?.onPeerConnect(peer: peer)
                case let .onPeerDisconnect(peer, error): self?.onPeerDisconnect(peer: peer, error: error)
                case let .onPeerReady(peer): self?.onPeerReady(peer: peer)
                default: ()
                }
            }
            .store(in: &cancellables)
    }

    public var hasSyncedPeer: Bool {
        syncedPeers.count > 0
    }
}

extension InitialBlockDownload: IInitialDownload {
    public func isSynced(peer: IPeer) -> Bool {
        syncedState(peer)
    }
}

extension InitialBlockDownload: IInventoryItemsHandler {
    public func handleInventoryItems(peer: IPeer, inventoryItems: [InventoryItem]) {
        peersQueue.async {
            if self.syncedState(peer), inventoryItems.first(where: { $0.type == InventoryItem.ObjectType.blockMessage.rawValue }) != nil {
                self.setPeerNotSynced(peer)
                self.assignNextSyncPeer()
            }
        }
    }
}

extension InitialBlockDownload: IPeerTaskHandler {
    public func handleCompletedTask(peer: IPeer, task: PeerTask) -> Bool {
        switch task {
        case let t as GetBlockHashesTask:
            if t.blockHashes.isEmpty {
                peersQueue.async {
                    self.blockHashesSyncedStates[peer.host] = true
                }
            } else {
                do {
                    try blockSyncer.add(blockHashes: t.blockHashes)

                    peersQueue.async {
                        self.storageErrorRetry.reset()
                    }
                } catch {
                    logger?.storageError(error, context: ["InitialBlockDownload", "handleCompletedTask"])

                    // the peer stays connected; the next downloadBlockchain round, when the peer is ready, pauses and retries later
                    peersQueue.async {
                        if peer.equalTo(self.syncPeer) {
                            self.blockHashesSaveFailed = true
                        }
                    }
                }
            }
            return true
        case is GetMerkleBlocksTask:
            blockSyncer.downloadIterationCompleted()
            return true
        default: return false
        }
    }
}

extension InitialBlockDownload {
    private func onStart() {
        resetRequiredDownloadSpeed()
        blockSyncer.prepareForDownload()
    }

    private func onStop() {}

    private func onPeerCreate(peer: IPeer) {
        do {
            peer.localBestBlockHeight = try localDownloadedBestBlockHeight()
        } catch {
            logger?.storageError(error, context: ["InitialBlockDownload", "onPeerCreate"])
            // The last height read successfully, else the checkpoint height: the checkpoint block is always stored, so it is a lower bound.
            // The peer-is-behind check keeps working, and no peer is rejected (and penalised) for a local error.
            let lastHeight = lock.locked { _lastLocalDownloadedBestBlockHeight }
            peer.localBestBlockHeight = lastHeight ?? checkpointHeight
        }
    }

    private func onPeerConnect(peer: IPeer) {
        peersQueue.async {
            self.syncedStates[peer.host] = false
            self.blockHashesSyncedStates[peer.host] = false
            if let syncPeer = self.syncPeer, syncPeer.connectionTime > peer.connectionTime * InitialBlockDownload.peerSwitchMinimumRatio {
                self.selectNewPeer = true
            }
            self.assignNextSyncPeer()
        }
    }

    private func onPeerDisconnect(peer: IPeer, error: Error?) {
        peersQueue.async {
            if error is GetMerkleBlocksTask.TooSlowPeer {
                self.slowPeersDisconnected += 1
                if self.slowPeersDisconnected >= 3 {
                    self.decreaseRequiredDownloadSpeed()
                    self.slowPeersDisconnected = 0
                }
            }

            if let index = self.syncedPeers.firstIndex(where: { $0.equalTo(peer) }) {
                self.syncedPeers.remove(at: index)
            }
            self.syncedStates.removeValue(forKey: peer.host)
            self.blockHashesSyncedStates.removeValue(forKey: peer.host)

            if peer.equalTo(self.syncPeer) {
                self.set(syncPeer: nil)
                self.blockSyncer.downloadFailed()
                self.assignNextSyncPeer()
            }
        }
    }

    private func onPeerReady(peer: IPeer) {
        if peer.equalTo(syncPeer) {
            peersQueue.async {
                self.downloadBlockchain()
            }
        }
    }
}

extension InitialBlockDownload: IMerkleBlockHandler {
    func handle(merkleBlock: MerkleBlock) throws {
        let maxBlockHeight = syncPeer?.announcedLastBlockHeight ?? 0
        try blockSyncer.handle(merkleBlock: merkleBlock, maxBlockHeight: maxBlockHeight)
    }
}
