@testable import BitcoinCore
import XCTest

final class SignatureScriptSerializerTests: XCTestCase {
    func testValidScriptParses() throws {
        XCTAssertEqual(try SignatureScriptSerializer.deserialize(data: Data([0x02, 0x01, 0x02])), [Data([0x01, 0x02])])
    }

    func testTruncatedScriptThrows() {
        // push of 5 bytes with only 2 available
        XCTAssertThrowsError(try SignatureScriptSerializer.deserialize(data: Data([0x05, 0x01, 0x02])))
        // PUSHDATA2 with a truncated length
        XCTAssertThrowsError(try SignatureScriptSerializer.deserialize(data: Data([0x4D, 0x01])))
    }

    func testInventoryItemTruncatedThrows() throws {
        XCTAssertThrowsError(try InventoryItem(byteStream: ByteStream(Data([0x02, 0x00, 0x00, 0x00, 0xAB]))))

        let item = try InventoryItem(byteStream: ByteStream(Data([0x02, 0x00, 0x00, 0x00]) + Data(repeating: 0xAB, count: 32)))
        XCTAssertEqual(item.type, 2)
    }
}
