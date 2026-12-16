@testable import BitcoinCore
import GRDB
import XCTest

/// Rows written by older versions can hold NULL in nullable columns, or raw values that are not valid enum cases.
/// They are inserted here with raw SQL into a database migrated by the real migrator and read back through the
/// public storage reads, which must decode them to the documented fallbacks instead of trapping.
final class GrdbStorageDecodingTests: XCTestCase {
    private let blockHash = Data(repeating: 0x01, count: 32)
    private let transactionHash = Data(repeating: 0x02, count: 32)
    private let unknownStatusTransactionHash = Data(repeating: 0x03, count: 32)
    private let invalidTransactionHash = Data(repeating: 0x04, count: 32)
    private let sentTransactionHash = Data(repeating: 0x05, count: 32)
    private let unknownStatusInvalidTransactionHash = Data(repeating: 0x06, count: 32)

    private var directory: URL!
    private var storage: GrdbStorage!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("BitcoinCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storage = try GrdbStorage(databaseFilePath: directory.appendingPathComponent("storage.sqlite").path)
    }

    override func tearDownWithError() throws {
        storage = nil
        try FileManager.default.removeItem(at: directory)

        try super.tearDownWithError()
    }

    private func execute(_ sql: String, _ arguments: StatementArguments = StatementArguments()) throws {
        try storage.dbPool.write { db in
            try db.execute(sql: sql, arguments: arguments)
        }
    }

    private func insertTransaction(table: String, hash: Data, status: Int?) throws {
        try execute(
            """
            INSERT INTO \(table) (uid, dataHash, version, lockTime, timestamp, "order", blockHash, isMine, isOutgoing, status, segWit, transactionInfoJson)
            VALUES (?, ?, 1, 0, 1000, 0, NULL, NULL, NULL, ?, NULL, NULL)
            """,
            [UUID().uuidString, hash, status]
        )
    }

    func testSentTransactionWithNullSendSuccessDecodesAsNotSent() throws {
        try execute(
            "INSERT INTO \(SentTransaction.databaseTableName) (dataHash, lastSendTime, retriesCount, sendSuccess) VALUES (?, 1.0, 0, NULL)",
            [sentTransactionHash]
        )

        let sentTransaction = try XCTUnwrap(storage.sentTransaction(byHash: sentTransactionHash))
        XCTAssertFalse(sentTransaction.sendSuccess)
    }

    func testBlockWithNullStaleDecodesAsNotStale() throws {
        try execute(
            """
            INSERT INTO \(Block.databaseTableName) (version, previousBlockHash, merkleRoot, timestamp, bits, nonce, headerHash, height, stale)
            VALUES (1, ?, ?, 1000, 0, 0, ?, 10, NULL)
            """,
            [Data(repeating: 0, count: 32), Data(repeating: 0, count: 32), blockHash]
        )

        let block = try XCTUnwrap(storage.block(byHash: blockHash))
        XCTAssertFalse(block.stale)
    }

    func testTransactionWithNullColumnsDecodesToFallbacks() throws {
        try insertTransaction(table: Transaction.databaseTableName, hash: transactionHash, status: nil)

        let transaction = try XCTUnwrap(storage.transaction(byHash: transactionHash))
        XCTAssertFalse(transaction.isMine)
        XCTAssertFalse(transaction.isOutgoing)
        XCTAssertFalse(transaction.segWit)
        XCTAssertEqual(transaction.status, .new)
        XCTAssertEqual(transaction.transactionInfoJson, Data())
    }

    func testTransactionWithUnknownStatusDecodesAsNew() throws {
        try insertTransaction(table: Transaction.databaseTableName, hash: unknownStatusTransactionHash, status: 7)

        let transaction = try XCTUnwrap(storage.transaction(byHash: unknownStatusTransactionHash))
        XCTAssertEqual(transaction.status, .new)
    }

    func testInvalidTransactionWithNullColumnsDecodesToFallbacks() throws {
        try insertTransaction(table: InvalidTransaction.databaseTableName, hash: invalidTransactionHash, status: nil)

        let transaction = try XCTUnwrap(storage.invalidTransaction(byHash: invalidTransactionHash))
        XCTAssertFalse(transaction.isMine)
        XCTAssertFalse(transaction.isOutgoing)
        XCTAssertFalse(transaction.segWit)
        XCTAssertEqual(transaction.status, .invalid)
        XCTAssertEqual(transaction.transactionInfoJson, Data())

        try insertTransaction(table: InvalidTransaction.databaseTableName, hash: unknownStatusInvalidTransactionHash, status: 7)
        let unknownStatusTransaction = try XCTUnwrap(storage.invalidTransaction(byHash: unknownStatusInvalidTransactionHash))
        XCTAssertEqual(unknownStatusTransaction.status, .invalid)
    }

    func testOutputsWithNullOrUnknownColumnsDecodeToFallbacks() throws {
        try insertTransaction(table: Transaction.databaseTableName, hash: transactionHash, status: 1)
        let sql = """
        INSERT INTO \(Output.databaseTableName) (value, lockingScript, "index", transactionHash, changeOutput, scriptType)
        VALUES (100, ?, ?, ?, NULL, ?)
        """
        try execute(sql, [Data([0x51]), 0, transactionHash, nil as Int?])
        try execute(sql, [Data([0x51]), 1, transactionHash, 42])

        let outputs = try storage.outputs(transactionHash: transactionHash).sorted { $0.index < $1.index }
        XCTAssertEqual(outputs.count, 2)
        for output in outputs {
            XCTAssertFalse(output.changeOutput)
            XCTAssertEqual(output.scriptType, .unknown)
        }
    }

    func testTransactionsListDecodesNullStatusAndDefaultMetadataType() throws {
        try insertTransaction(table: Transaction.databaseTableName, hash: transactionHash, status: nil)
        try insertTransaction(table: InvalidTransaction.databaseTableName, hash: invalidTransactionHash, status: nil)
        try insertTransaction(table: InvalidTransaction.databaseTableName, hash: unknownStatusInvalidTransactionHash, status: 7)
        // `type` is left at its column default of 0, which is not a valid `TransactionType`
        try execute("INSERT INTO \(TransactionMetadata.databaseTableName) (transactionHash) VALUES (?)", [transactionHash])

        let infos = try storage.validOrInvalidTransactionsFullInfo(fromTimestamp: nil, fromOrder: nil, descending: true, type: nil, limit: nil)
        XCTAssertEqual(infos.count, 3)

        let info = try XCTUnwrap(infos.first { $0.transactionWithBlock.transaction.dataHash == transactionHash })
        XCTAssertEqual(info.transactionWithBlock.transaction.status, .new)
        XCTAssertEqual(info.metaData.type, .incoming)

        // A NULL or unknown status in `invalid_transactions` stays invalid instead of decoding as a pending transaction
        for hash in [invalidTransactionHash, unknownStatusInvalidTransactionHash] {
            let invalidInfo = try XCTUnwrap(infos.first { $0.transactionWithBlock.transaction.dataHash == hash })
            XCTAssertEqual(invalidInfo.transactionWithBlock.transaction.status, .invalid)
            XCTAssertTrue(invalidInfo.transactionWithBlock.transaction is InvalidTransaction)
        }
    }
}
