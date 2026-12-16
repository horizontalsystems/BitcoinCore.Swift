@testable import BitcoinCore
import GRDB
import XCTest

final class GrdbStorageInitTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("GrdbStorageInitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil

        try super.tearDownWithError()
    }

    func testInitInMissingDirectoryThrows() {
        let path = directory.appendingPathComponent("missing", isDirectory: true).appendingPathComponent("storage.sqlite").path

        XCTAssertThrowsError(try GrdbStorage(databaseFilePath: path))
    }

    func testInitOnGarbageFileThrows() throws {
        let url = directory.appendingPathComponent("storage.sqlite")
        try Data((0 ..< 4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url)

        XCTAssertThrowsError(try GrdbStorage(databaseFilePath: url.path))
    }

    /// More hashes than SQLite allows bound variables in one statement: the `IN (...)` list is chunked.
    func testBlocksByManyHexesDoesNotThrow() throws {
        let storage = try GrdbStorage(databaseFilePath: directory.appendingPathComponent("storage.sqlite").path)
        let hashes = (0 ..< 2500).map { index -> Data in
            var value = UInt32(index).littleEndian
            return Data(bytes: &value, count: MemoryLayout<UInt32>.size) + Data(repeating: 0, count: 28)
        }

        let stored = [0, 1500, 2499].map { index in
            Block(
                withHeader: BlockHeader(
                    version: 1, headerHash: hashes[index], previousBlockHeaderHash: Data(repeating: 0, count: 32),
                    merkleRoot: Data(repeating: 0, count: 32), timestamp: 0, bits: 0, nonce: 0
                ),
                height: index
            )
        }
        for block in stored {
            try storage.add(block: block)
        }

        let blocks = try storage.blocks(byHexes: hashes)

        XCTAssertEqual(Set(blocks.map(\.headerHash)), Set(stored.map(\.headerHash)))
        XCTAssertEqual(try storage.blocksCount(headerHashes: hashes), stored.count)
    }
}
