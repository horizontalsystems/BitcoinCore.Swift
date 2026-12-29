@testable import BitcoinCore
import Combine
import HsToolKit
import XCTest

final class SyncManagerPublicKeysTests: XCTestCase {
    private let missingKey = BitcoinCore.PublicKeySourceError.accountPublicKeyNotAvailable(account: 1)
    private var directory: URL!
    private var apiSyncer: ApiSyncerStub!
    private var syncManager: SyncManager!

    override func setUpWithError() throws {
        try super.setUpWithError()

        let reachabilityManager = ReachabilityManager()
        // the manager starts a sync only when the host reports a network
        try XCTSkipUnless(reachabilityManager.isReachable, "needs a reachable network")

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SyncManagerPublicKeysTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        apiSyncer = ApiSyncerStub()
        syncManager = SyncManager(
            reachabilityManager: reachabilityManager, apiSyncer: apiSyncer, peerGroup: PeerGroupStub(),
            storage: try GrdbStorage(databaseFilePath: directory.appendingPathComponent("storage.sqlite").path), syncMode: .api, bestBlockHeight: 0
        )
    }

    override func tearDownWithError() throws {
        syncManager = nil
        apiSyncer = nil

        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil

        try super.tearDownWithError()
    }

    private func assertStoppedFor(_ expected: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case let .notSynced(error) = syncManager.syncState else {
            return XCTFail("expected a stopped sync, got \(syncManager.syncState)", file: file, line: line)
        }
        XCTAssertEqual("\(error)", "\(expected)", file: file, line: line)
    }

    func testUpdateAfterAMissingKeyFailureStartsTheSyncAgain() {
        syncManager.start()
        syncManager.onSyncFailed(error: missingKey)

        XCTAssertEqual(apiSyncer.syncCount, 1)
        assertStoppedFor(missingKey)

        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 2)
        XCTAssertEqual(syncManager.syncState, .apiSyncing(transactions: 0))
    }

    /// Several requests of the source complete together: one of the updates restarts the scan.
    func testUpdatesThatArriveTogetherStartTheSyncOnce() {
        for _ in 0 ..< 50 {
            syncManager.start()
            syncManager.onSyncFailed(error: missingKey)
            let countBefore = apiSyncer.syncCount

            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                syncManager.publicKeysUpdated()
            }

            XCTAssertEqual(apiSyncer.syncCount, countBefore + 1)
            syncManager.stop()
        }
    }

    /// The source answered before the attempt that missed the key reported its failure.
    func testUpdateDuringTheAttemptThatFailsForAMissingKeyStartsTheSyncAgain() {
        syncManager.start()
        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 1)

        syncManager.onSyncFailed(error: missingKey)

        XCTAssertEqual(apiSyncer.syncCount, 2)
        XCTAssertEqual(syncManager.syncState, .apiSyncing(transactions: 0))

        // the update is used once: the next missing key waits for its own update
        syncManager.onSyncFailed(error: missingKey)

        XCTAssertEqual(apiSyncer.syncCount, 2)
        assertStoppedFor(missingKey)
    }

    /// Peers keep reporting progress while the API scan waits for a key, and replace the state it failed with.
    func testUpdateResumesAnApiSyncWhoseStateWasReplacedByPeerProgress() {
        syncManager.start()
        syncManager.onSyncFailed(error: missingKey)
        syncManager.currentBestBlockHeightUpdated(height: 1, maxBlockHeight: 10)

        XCTAssertEqual(syncManager.syncState, .syncing(all: 10, downloaded: 1))

        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 2)
        XCTAssertEqual(syncManager.syncState, .apiSyncing(transactions: 0))

        // the wait is over: a further update starts nothing
        syncManager.currentBestBlockHeightUpdated(height: 2, maxBlockHeight: 10)
        syncManager.publicKeysUpdated()
        syncManager.onSyncFailed(error: TestError.other)

        XCTAssertEqual(apiSyncer.syncCount, 2)
    }

    func testUpdateDoesNotRestartASyncThatFailedForAnotherReason() {
        syncManager.start()
        syncManager.publicKeysUpdated()
        syncManager.onSyncFailed(error: TestError.other)

        XCTAssertEqual(apiSyncer.syncCount, 1)
        assertStoppedFor(TestError.other)

        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 1)
    }

    func testUpdateDoesNotStartAStoppedManager() {
        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 0)

        syncManager.start()
        syncManager.publicKeysUpdated()
        syncManager.stop()
        syncManager.publicKeysUpdated()

        XCTAssertEqual(apiSyncer.syncCount, 1)
        assertStoppedFor(BitcoinCore.StateError.notStarted)

        // the update remembered before the stop is not carried into the next start
        syncManager.start()
        syncManager.onSyncFailed(error: missingKey)

        XCTAssertEqual(apiSyncer.syncCount, 2)
        assertStoppedFor(missingKey)
    }
}

private enum TestError: Error {
    case other
}

private final class ApiSyncerStub: IApiSyncer {
    weak var listener: IApiSyncerListener?
    let willSync = true
    private let lock = NSLock()
    private var _syncCount = 0

    var syncCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _syncCount
    }

    func sync() {
        lock.lock()
        _syncCount += 1
        lock.unlock()
    }

    func terminate() {}
}

private final class PeerGroupStub: IPeerGroup {
    let publisher: AnyPublisher<PeerGroupEvent, Never> = Empty().eraseToAnyPublisher()
    let started = false

    func start() {}
    func stop() {}
    func refresh() {}
    func reconnectPeers() {}

    func isReady(peer _: IPeer) -> Bool {
        false
    }
}
