@testable import BitcoinCore
import GRDB
import XCTest

final class PeerAddressManagerStorageTests: XCTestCase {
    private final class FakePeerDiscovery: IPeerDiscovery {
        weak var peerAddressManager: IPeerAddressManager?

        func lookup(dnsSeeds _: [String]) {}
    }

    private final class FakePeer: IPeer {
        weak var delegate: PeerDelegate?
        var localBestBlockHeight: Int32 = 0
        let announcedLastBlockHeight: Int32 = 0
        let subVersion = ""
        let host: String
        var logName: String { host }
        let ready = true
        let connected = true
        let connectionTime: Double
        let tasks: [PeerTask] = []

        init(host: String, connectionTime: Double) {
            self.host = host
            self.connectionTime = connectionTime
        }

        func connect() {}
        func disconnect(error _: Error?) {}
        func add(task _: PeerTask) {}
        func filterLoad(bloomFilter _: BloomFilter) {}
        func sendMempoolMessage() {}
        func sendPing(nonce _: UInt64) {}
        func equalTo(_ peer: IPeer?) -> Bool { host == peer?.host }
    }

    private var directory: URL!
    private var storage: GrdbStorage!
    private var manager: PeerAddressManager!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("BitcoinCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storage = try GrdbStorage(databaseFilePath: directory.appendingPathComponent("storage.sqlite").path)
        manager = PeerAddressManager(storage: storage, dnsSeeds: ["seed.example"], peerDiscovery: FakePeerDiscovery())
    }

    override func tearDownWithError() throws {
        manager = nil
        storage = nil
        try FileManager.default.removeItem(at: directory)

        try super.tearDownWithError()
    }

    private func connectionTime(ip: String) throws -> Double? {
        try storage.dbPool.read { db in
            try PeerAddress.filter(PeerAddress.Columns.ip == ip).fetchOne(db)?.connectionTime
        }
    }

    /// A parsing error disconnects the peer with an error; `PeerGroup.peerDidDisconnect` then calls `markFailed`,
    /// which deletes the stored address so that the peer is not retried.
    func testMarkFailedDeletesAddress() throws {
        manager.add(ips: ["10.0.0.1", "10.0.0.2"])

        manager.markFailed(ip: "10.0.0.1")

        XCTAssertFalse(try storage.peerAddressExist(address: "10.0.0.1"))
        XCTAssertTrue(try storage.peerAddressExist(address: "10.0.0.2"))
    }

    func testMarkConnectedUpdatesConnectionTime() throws {
        manager.add(ips: ["10.0.0.1"])

        manager.markConnected(peer: FakePeer(host: "10.0.0.1", connectionTime: 1.5))

        XCTAssertEqual(try connectionTime(ip: "10.0.0.1"), 1.5)
    }

    /// Production crash: the database write in `set(connectionTime:toPeerAddress:)` used `try!`.
    func testMarkConnectedWithFailingWriteDoesNotCrash() throws {
        manager.add(ips: ["10.0.0.1"])
        try storage.dbPool.write { db in
            try db.drop(table: PeerAddress.databaseTableName)
        }

        // the storage write throws now ...
        XCTAssertThrowsError(try storage.set(connectionTime: 2.5, toPeerAddress: "10.0.0.1"))
        // ... and markConnected catches it instead of crashing
        manager.markConnected(peer: FakePeer(host: "10.0.0.1", connectionTime: 1.5))
    }
}
