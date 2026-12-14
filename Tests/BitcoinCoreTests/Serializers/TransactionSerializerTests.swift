@testable import BitcoinCore
import HsCryptoKit
import XCTest

final class TransactionSerializerTests: XCTestCase {
    private typealias TestData = NetworkMessageTestData

    func testValidTransactionRoundTrips() throws {
        let data = TestData.transaction()
        let transaction = try TransactionSerializer.deserialize(data: data)

        XCTAssertEqual(transaction.inputs.count, 1)
        XCTAssertEqual(transaction.outputs.count, 1)
        XCTAssertEqual(transaction.outputs[0].value, 1000)
        XCTAssertEqual(TransactionSerializer.serialize(transaction: transaction), data)
    }

    func testFourBytePayloadThrows() {
        XCTAssertThrowsError(try TransactionSerializer.deserialize(data: Data([0x01, 0x00, 0x00, 0x00])))
    }

    func testTruncatedInputThrows() {
        // version + input count 1 + only half of the previous output hash
        let data = TestData.le(Int32(1)) + Data([0x01]) + Data(repeating: 0x55, count: 16)
        XCTAssertThrowsError(try TransactionSerializer.deserialize(data: data))

        // input count claims more inputs than the data could hold
        let tooManyInputs = TestData.le(Int32(1)) + Data([0xFD, 0xFF, 0xFF]) + Data(repeating: 0, count: 100)
        XCTAssertThrowsError(try TransactionSerializer.deserialize(data: tooManyInputs))

        // script length larger than the data
        let longScript = TestData.le(Int32(1)) + Data([0x01]) + Data(repeating: 0x55, count: 36) + Data([0xFE, 0xFF, 0xFF, 0xFF, 0x7F]) + Data(repeating: 0, count: 8)
        XCTAssertThrowsError(try TransactionSerializer.deserialize(data: longScript))
    }

    func testTruncatedWitnessThrows() {
        // segwit marker and flag, one input, one output, witness count 2 but no witness data
        var data = TestData.le(Int32(2))
        data += Data([0x00, 0x01]) // marker, flag
        data += Data([0x01])
        data += TestData.input
        data += Data([0x01])
        data += TestData.output
        data += Data([0x02, 0x05]) // 2 witness items, the first one 5 bytes long, no data
        XCTAssertThrowsError(try TransactionSerializer.deserialize(data: data))
    }
}

final class TransactionVersionRoundTripTests: XCTestCase {
    /// version | 1 input (outpoint, empty script, sequence) | 1 output (value, empty script) | lockTime
    private func rawTransaction(version: [UInt8]) -> Data {
        var data = Data(version)
        data += Data([0x01]) + Data(repeating: 0x11, count: 32) + Data([0x00, 0x00, 0x00, 0x00]) + Data([0x00]) + Data([0xFF, 0xFF, 0xFF, 0xFF])
        data += Data([0x01]) + Data([0xE8, 0x03, 0, 0, 0, 0, 0, 0]) + Data([0x00])
        data += Data([0x00, 0x00, 0x00, 0x00])
        return data
    }

    private func assertRoundTrip(version: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws {
        let raw = rawTransaction(version: version)

        let transaction = try TransactionSerializer.deserialize(data: raw)

        XCTAssertEqual(TransactionSerializer.serialize(transaction: transaction), raw, file: file, line: line)
        XCTAssertEqual(transaction.header.dataHash, Crypto.doubleSha256(raw), file: file, line: line)
    }

    func testVersionAllBitsSetRoundTrips() throws {
        try assertRoundTrip(version: [0xFF, 0xFF, 0xFF, 0xFF])
    }

    func testVersionHighBitSetRoundTrips() throws {
        try assertRoundTrip(version: [0x00, 0x00, 0x00, 0x80])
    }

    func testRegularVersionRoundTrips() throws {
        try assertRoundTrip(version: [0x02, 0x00, 0x00, 0x00])
    }
}
