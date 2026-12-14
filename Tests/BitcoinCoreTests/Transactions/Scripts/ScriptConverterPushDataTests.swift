@testable import BitcoinCore
import XCTest

final class ScriptConverterPushDataTests: XCTestCase {
    private let converter = ScriptConverter()

    func testPushData4Decodes() throws {
        let data = Data([0x4E, 0x01, 0x00, 0x00, 0x00, 0xAA])
        let script = try converter.decode(data: data)

        XCTAssertEqual(script.chunks.count, 1)
        XCTAssertEqual(script.chunks[0].opCode, 0x4E)
        XCTAssertEqual(script.chunks[0].data, Data([0xAA]))
    }

    func testShortPushData4Throws() {
        // length says 1 byte, nothing follows
        XCTAssertThrowsError(try converter.decode(data: Data([0x4E, 0x01, 0x00, 0x00, 0x00])))
        // 6-byte script that used to read data[6]
        XCTAssertThrowsError(try converter.decode(data: Data([0x4E, 0x00, 0x00, 0x00, 0x00, 0x00]).dropLast(2)))
        XCTAssertNoThrow(try converter.decode(data: Data([0x4E, 0x00, 0x00, 0x00, 0x00, 0x00])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x4E])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x4E, 0x01, 0x00, 0x00])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x4E, 0xFF, 0xFF, 0xFF, 0xFF, 0xAA])))
    }

    func testShortPushData1And2Throw() {
        XCTAssertThrowsError(try converter.decode(data: Data([0x4C])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x4C, 0x02, 0xAA])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x4D, 0x01])))
        XCTAssertThrowsError(try converter.decode(data: Data([0x6A, 0x4D, 0x02])))
    }

    func testPushData1AfterOpReturnDecodesWithCorrectRange() throws {
        let data = Data([0x6A, 0x4C, 0x02, 0xAA, 0xBB])
        let script = try converter.decode(data: data)

        XCTAssertEqual(script.chunks.count, 2)
        XCTAssertEqual(script.chunks[0].opCode, 0x6A)
        XCTAssertNil(script.chunks[0].data)
        XCTAssertEqual(script.chunks[1].opCode, 0x4C)
        XCTAssertEqual(script.chunks[1].payloadRange, 3 ..< 5)
        XCTAssertEqual(script.chunks[1].data, Data([0xAA, 0xBB]))
    }

    func testPushData2InTheMiddleDecodesWithCorrectRange() throws {
        let payload = Data(repeating: 0xCD, count: 0x0103)
        // OP_DUP, push 1 byte, PUSHDATA2 0x0103 bytes, OP_CHECKSIG
        let data = Data([0x76, 0x01, 0xAB, 0x4D, 0x03, 0x01]) + payload + Data([0xAC])
        let script = try converter.decode(data: data)

        XCTAssertEqual(script.chunks.count, 4)
        XCTAssertEqual(script.chunks[1].data, Data([0xAB]))
        XCTAssertEqual(script.chunks[2].opCode, 0x4D)
        XCTAssertEqual(script.chunks[2].payloadRange, 6 ..< (6 + 0x0103))
        XCTAssertEqual(script.chunks[2].data, payload)
        XCTAssertEqual(script.chunks[3].opCode, 0xAC)
    }

    func testSliceInputIsRebased() throws {
        let full = Data([0xFF, 0xFF, 0x6A, 0x4C, 0x01, 0xEE])
        let script = try converter.decode(data: full[2...])

        XCTAssertEqual(script.chunks.count, 2)
        XCTAssertEqual(script.chunks[1].data, Data([0xEE]))
    }
}
