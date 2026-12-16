@testable import BitcoinCore
import XCTest

final class TransactionMetadataExtractorOverflowTests: XCTestCase {
    private final class EmptyOutputStorage: IOutputStorage {
        func previousOutput(ofInput _: Input) -> Output? { nil }
        func outputsWithPublicKeys() -> [OutputWithPublicKey] { [] }
    }

    private func transaction(outputs: [(value: Int, mine: Bool)]) -> FullTransaction {
        let input = Input(withPreviousOutputTxHash: Data(repeating: 0x22, count: 32), previousOutputIndex: 0, script: Data(), sequence: 0)
        let outputs = outputs.enumerated().map { index, item -> Output in
            let output = Output(withValue: item.value, index: index, lockingScript: Data([0x6A]))
            if item.mine {
                output.publicKeyPath = "0/0/\(index)"
            }
            return output
        }
        return FullTransaction(header: Transaction(version: 1, lockTime: 0), inputs: [input], outputs: outputs)
    }

    func testIncomingTransactionIsInterpreted() throws {
        let transaction = transaction(outputs: [(value: 1000, mine: true), (value: 500, mine: false)])

        try TransactionMetadataExtractor(storage: EmptyOutputStorage()).extract(transaction: transaction)

        XCTAssertTrue(transaction.header.isMine)
        XCTAssertFalse(transaction.header.isOutgoing)
        XCTAssertEqual(transaction.metaData.amount, 1000)
        XCTAssertEqual(transaction.metaData.type, .incoming)
        XCTAssertNil(transaction.metaData.fee)
    }

    func testOutputSumOverflowDoesNotTrapAndLeavesTransactionUninterpreted() throws {
        let transaction = transaction(outputs: [(value: Int.max, mine: true), (value: 1, mine: false)])

        try TransactionMetadataExtractor(storage: EmptyOutputStorage()).extract(transaction: transaction)

        XCTAssertFalse(transaction.header.isMine)
        XCTAssertFalse(transaction.header.isOutgoing)
        XCTAssertEqual(transaction.metaData.amount, 0)
    }

    func testMyOutputsSumOverflowDoesNotTrap() throws {
        let transaction = transaction(outputs: [(value: Int.max, mine: true), (value: Int.max, mine: true)])

        try TransactionMetadataExtractor(storage: EmptyOutputStorage()).extract(transaction: transaction)

        XCTAssertFalse(transaction.header.isMine)
    }
}
