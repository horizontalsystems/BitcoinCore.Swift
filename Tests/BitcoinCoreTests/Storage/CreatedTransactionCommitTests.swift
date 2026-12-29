@testable import BitcoinCore
import XCTest

final class CreatedTransactionCommitTests: XCTestCase {
    private var directory: URL!
    private var storage: GrdbStorage!
    private var funding: FullTransaction!

    override func setUpWithError() throws {
        try super.setUpWithError()

        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CreatedTransactionCommitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storage = try GrdbStorage(databaseFilePath: directory.appendingPathComponent("storage.sqlite").path)

        funding = FullTransaction(header: Transaction(version: 2), inputs: [], outputs: [output(value: 100_000)])
        try storage.add(transaction: funding)
    }

    override func tearDownWithError() throws {
        funding = nil
        storage = nil
        try? FileManager.default.removeItem(at: directory)
        directory = nil

        try super.tearDownWithError()
    }

    private func output(value: Int) -> Output {
        Output(withValue: value, index: 0, lockingScript: Data([0x51]))
    }

    /// Spends the funding output. Two spends with different sequences are different transactions with different input rows.
    private func spend(sequence: Int, of previousOutputTxHash: Data? = nil) -> FullTransaction {
        let input = Input(withPreviousOutputTxHash: previousOutputTxHash ?? funding.header.dataHash, previousOutputIndex: 0, script: Data(), sequence: sequence)

        return FullTransaction(header: Transaction(version: 2), inputs: [input], outputs: [output(value: 90000 + sequence)])
    }

    private func isStored(_ transaction: FullTransaction) throws -> Bool {
        try storage.transaction(byHash: transaction.header.dataHash) != nil
    }

    private func assertInputsAlreadySpent(_ expression: @autoclosure () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual(error as? BitcoinCore.SendError, .inputsAlreadySpent, file: file, line: line)
        }
    }

    func testStoresATransactionWhoseInputsAreUnspent() throws {
        let transaction = spend(sequence: 0)

        try storage.add(createdTransaction: transaction, checksInputs: true, commitCheck: {})

        XCTAssertTrue(try isStored(transaction))
        XCTAssertEqual(try storage.inputsUsing(previousOutputTxHash: funding.header.dataHash, previousOutputIndex: 0).count, 1)
    }

    func testRefusesATransactionWhoseInputAnotherTransactionSpends() throws {
        let first = spend(sequence: 0)
        let second = spend(sequence: 1)

        try storage.add(createdTransaction: first, checksInputs: true, commitCheck: {})
        assertInputsAlreadySpent(try storage.add(createdTransaction: second, checksInputs: true, commitCheck: {}))

        XCTAssertFalse(try isStored(second))
        XCTAssertEqual(try storage.inputsUsing(previousOutputTxHash: funding.header.dataHash, previousOutputIndex: 0).count, 1)
    }

    /// The transaction that funded the input was invalidated and removed while the signer worked.
    func testRefusesATransactionWhoseFundingOutputIsGone() throws {
        let transaction = spend(sequence: 0, of: Data(repeating: 0x77, count: 32))

        assertInputsAlreadySpent(try storage.add(createdTransaction: transaction, checksInputs: true, commitCheck: {}))

        XCTAssertFalse(try isStored(transaction))
    }

    /// A replacement spends the outputs the replaced transaction spends.
    func testStoresAReplacementWithoutCheckingItsInputs() throws {
        let original = spend(sequence: 0)
        let replacement = spend(sequence: 1)

        try storage.add(createdTransaction: original, checksInputs: true, commitCheck: {})
        try storage.add(createdTransaction: replacement, checksInputs: false, commitCheck: {})

        XCTAssertTrue(try isStored(replacement))
    }

    /// The transaction that funded the input is still stored, but a competing transaction was seen while the signer worked.
    func testRefusesATransactionWhoseFundingTransactionConflicts() throws {
        funding.header.conflictingTxHash = Data(repeating: 0x55, count: 32)
        try storage.update(transaction: funding.header)
        let transaction = spend(sequence: 0)

        assertInputsAlreadySpent(try storage.add(createdTransaction: transaction, checksInputs: true, commitCheck: {}))

        XCTAssertFalse(try isStored(transaction))
    }

    /// The check runs when the write begins and again after the inserts; a throw at either point stores nothing.
    func testStoresNothingWhenTheCommitCheckThrowsInsideTheWrite() throws {
        let transaction = spend(sequence: 0)

        for failingCall in [1, 2] {
            var calls = 0

            XCTAssertThrowsError(try storage.add(createdTransaction: transaction, checksInputs: true, commitCheck: {
                calls += 1
                if calls == failingCall {
                    throw CancellationError()
                }
            })) { error in
                XCTAssertTrue(error is CancellationError)
            }

            XCTAssertEqual(calls, failingCall)
            XCTAssertFalse(try isStored(transaction))
            XCTAssertTrue(try storage.inputsUsing(previousOutputTxHash: funding.header.dataHash, previousOutputIndex: 0).isEmpty)
        }

        // the refused write left nothing behind: the same transaction is stored by the next one
        try storage.add(createdTransaction: transaction, checksInputs: true, commitCheck: {})
        XCTAssertTrue(try isStored(transaction))
    }

    /// Sends that overlap: every one of them saw the output unspent when it was built, and exactly one is stored.
    func testOnlyOneOfSeveralConcurrentSpendsOfAnOutputIsStored() throws {
        let transactions = (0 ..< 8).map { spend(sequence: $0) }
        let lock = NSLock()
        var stored = 0
        var refused = 0

        DispatchQueue.concurrentPerform(iterations: transactions.count) { index in
            do {
                try storage.add(createdTransaction: transactions[index], checksInputs: true, commitCheck: {})
                lock.lock()
                stored += 1
                lock.unlock()
            } catch let error as BitcoinCore.SendError where error == .inputsAlreadySpent {
                lock.lock()
                refused += 1
                lock.unlock()
            } catch {
                XCTFail("unexpected error \(error)")
            }
        }

        XCTAssertEqual(stored, 1)
        XCTAssertEqual(refused, transactions.count - 1)
        XCTAssertEqual(try storage.inputsUsing(previousOutputTxHash: funding.header.dataHash, previousOutputIndex: 0).count, 1)
    }
}
