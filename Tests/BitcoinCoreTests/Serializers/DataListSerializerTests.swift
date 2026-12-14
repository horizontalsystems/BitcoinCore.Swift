@testable import BitcoinCore
import GRDB
import XCTest

final class DataListSerializerTests: XCTestCase {
    func testTruncatedDataListThrows() {
        // claims 2 items, the first one 5 bytes long, but only 1 byte follows
        XCTAssertThrowsError(try DataListSerializer.deserialize(byteStream: ByteStream(Data([0x02, 0x05, 0xAA]))))
        // item count larger than the bytes left
        XCTAssertThrowsError(try DataListSerializer.deserialize(byteStream: ByteStream(Data([0xFD, 0xFF, 0xFF]))))
    }

    /// `fromDatabaseValue` can't throw and returning nil makes GRDB trap, so a corrupt blob decodes as an empty list.
    func testCorruptDataListBlobDecodesAsEmptyList() {
        let corrupt = Data([0x02, 0x05, 0xAA]).databaseValue
        XCTAssertEqual([Data].fromDatabaseValue(corrupt), [])

        let valid = [Data([0x01]), Data([0x02, 0x03])]
        XCTAssertEqual([Data].fromDatabaseValue(valid.databaseValue), valid)
    }
}
