@testable import BitcoinCore
import XCTest

final class ValueOverflowTests: XCTestCase {
    private typealias TestData = NetworkMessageTestData

    private var directory: URL!
    private var storage: GrdbStorage!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ValueOverflowTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storage = try GrdbStorage(databaseFilePath: directory.appendingPathComponent("db.sqlite").path)
    }

    override func tearDownWithError() throws {
        storage = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Output deserializer

    private func outputBytes(value: Int64) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) } + Data([0x00]) // value + empty locking script
    }

    func testOutputDeserializerRejectsNegativeValue() {
        XCTAssertThrowsError(try TransactionOutputSerializer.deserialize(byteStream: ByteStream(outputBytes(value: -1)))) { error in
            guard case BitcoinCoreErrors.Deserialization.negativeValue = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
        XCTAssertThrowsError(try TransactionOutputSerializer.deserialize(byteStream: ByteStream(outputBytes(value: Int64.min))))
    }

    func testOutputDeserializerAcceptsZeroAndMaxValue() throws {
        XCTAssertEqual(try TransactionOutputSerializer.deserialize(byteStream: ByteStream(outputBytes(value: 0))).value, 0)
        XCTAssertEqual(try TransactionOutputSerializer.deserialize(byteStream: ByteStream(outputBytes(value: Int64.max))).value, Int(Int64.max))
    }

    func testTxMessageWithNegativeOutputIsRejected() {
        var payload = Data([0x01, 0x00, 0x00, 0x00])
        payload += Data([0x01]) + Data(repeating: 0x11, count: 32) + Data([0x00, 0x00, 0x00, 0x00]) + Data([0x00]) + Data([0xFF, 0xFF, 0xFF, 0xFF])
        payload += Data([0x01]) + outputBytes(value: -5)
        payload += Data([0x00, 0x00, 0x00, 0x00])

        XCTAssertThrowsError(try TestData.parser().parse(data: TestData.frame(command: "tx", payload: payload))) { error in
            guard case let BitcoinCoreErrors.NetworkMessageParsing.invalidPayload(command, underlyingError) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(command, "tx")
            guard case BitcoinCoreErrors.Deserialization.negativeValue = underlyingError else {
                return XCTFail("Unexpected underlying error \(underlyingError)")
            }
        }
    }

    // MARK: - Balance

    private func storeOutgoingTransactions(values: [Int]) throws {
        let publicKey = PublicKey(path: "0/0/0", hashP2pkh: Data(repeating: 0x01, count: 20))
        try storage.add(publicKeys: [publicKey])

        for (index, value) in values.enumerated() {
            let header = Transaction(version: 1, lockTime: index)
            header.isMine = true
            header.isOutgoing = true // pending outgoing outputs count as spendable
            let input = Input(withPreviousOutputTxHash: Data(repeating: UInt8(index + 1), count: 32), previousOutputIndex: 0, script: Data(), sequence: 0)
            let output = Output(withValue: value, index: 0, lockingScript: Data([0x76]), type: .p2pkh, publicKey: publicKey)
            let transaction = FullTransaction(header: header, inputs: [input], outputs: [output])
            XCTAssertNoThrow(try storage.add(transaction: transaction))
        }
    }

    private func provider() -> UnspentOutputProvider {
        UnspentOutputProvider(storage: storage, pluginManager: PluginManager(scriptConverter: ScriptConverter()), confirmationsThreshold: 6)
    }

    func testBalanceWithNormalValuesIsUnchanged() throws {
        try storeOutgoingTransactions(values: [1000, 2000])

        XCTAssertEqual(try provider().balanceInfo.spendable, 3000)
    }

    func testBalanceWithMaxValuesDoesNotTrap() throws {
        try storeOutgoingTransactions(values: [Int.max, Int.max])

        XCTAssertEqual(try provider().balanceInfo.spendable, Int.max)
    }

    func testBalanceWithMinValuesFromOldDataDoesNotTrap() throws {
        // negative values can't be received any more, but a database written by an older release may contain them
        try storeOutgoingTransactions(values: [Int.min, Int.min])

        // negative rows are excluded from the unspent outputs
        XCTAssertEqual(try provider().balanceInfo.spendable, 0)
    }

    func testNegativeStoredOutputsAreExcluded() throws {
        try storeOutgoingTransactions(values: [-5, 1000, 2000])

        let provider = provider()
        XCTAssertEqual(try provider.spendableUtxo(filters: UtxoFilters()).map(\.output.value).sorted(), [1000, 2000])
        XCTAssertEqual(try provider.balanceInfo.spendable, 3000)
    }

    func testZeroValueStoredOutputIsKept() throws {
        try storeOutgoingTransactions(values: [0, 1000])

        XCTAssertEqual(try provider().spendableUtxo(filters: UtxoFilters()).map(\.output.value).sorted(), [0, 1000])
    }

    func testUnspendableSaturates() {
        XCTAssertEqual(BalanceInfo(spendable: 0, unspendableTimeLocked: Int.max, unspendableNotRelayed: Int.max).unspendable, Int.max)
        XCTAssertEqual(BalanceInfo(spendable: 0, unspendableTimeLocked: 300, unspendableNotRelayed: 200).unspendable, 500)
    }

    // MARK: - Coin selection

    private func queue(values: [Int], sendValue: Int) -> UnspentOutputQueue {
        let sizeCalculator = TransactionSizeCalculator()
        let params = UnspentOutputQueue.Parameters(
            sendParams: SendParameters(value: sendValue, feeRate: 1),
            outputsLimit: nil,
            outputScriptType: .p2pkh,
            changeType: .p2pkh,
            pluginDataOutputSize: 0
        )
        let publicKey = PublicKey(path: "0/0/0", hashP2pkh: Data(repeating: 0x01, count: 20))
        let outputs = values.enumerated().map { index, value in
            UnspentOutput(
                output: Output(withValue: value, index: index, lockingScript: Data([0x76]), type: .p2pkh, publicKey: publicKey),
                publicKey: publicKey,
                transaction: Transaction()
            )
        }
        return UnspentOutputQueue(parameters: params, sizeCalculator: sizeCalculator, dustCalculator: DustCalculator(dustRelayTxFee: 3, sizeCalculator: sizeCalculator), outputs: outputs)
    }

    func testCoinSelectionWithOverflowingValuesThrows() {
        XCTAssertThrowsError(try queue(values: [Int.max, Int.max], sendValue: 10000).calculate()) { error in
            guard case BitcoinCoreErrors.ValueOverflow.overflow = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
        // senderPay: value + fee overflows
        XCTAssertThrowsError(try queue(values: [100_000], sendValue: Int.max).calculate()) { error in
            guard case BitcoinCoreErrors.ValueOverflow.overflow = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testCoinSelectionWithNormalValuesIsUnchanged() throws {
        let info = try queue(values: [100_000, 50000], sendValue: 120_000).calculate()
        // same formula as master: total - value - feeWithoutChange - changeOutputFee (feeRate 1)
        let sizeCalculator = TransactionSizeCalculator()
        let feeWithoutChange = sizeCalculator.transactionSize(previousOutputs: info.unspentOutputs.map(\.output), outputScriptTypes: [.p2pkh], memo: nil, pluginDataOutputSize: 0)
        let changeFee = sizeCalculator.outputSize(type: .p2pkh)

        XCTAssertEqual(info.unspentOutputs.count, 2)
        XCTAssertEqual(info.recipientValue, 120_000)
        XCTAssertEqual(info.changeValue, 150_000 - 120_000 - feeWithoutChange - changeFee)
    }
}
