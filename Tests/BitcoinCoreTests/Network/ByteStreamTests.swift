@testable import BitcoinCore
import HsExtensions
import XCTest

final class ByteStreamTests: XCTestCase {
    // MARK: - Fixed-width reads

    func testReadFixedWidth() throws {
        let stream = ByteStream(Data([0x01, 0x02, 0x03, 0x04, 0xAA]))

        XCTAssertEqual(try stream.read(UInt32.self), 0x0403_0201)
        XCTAssertEqual(try stream.read(UInt8.self), 0xAA)
        XCTAssertEqual(stream.availableBytes, 0)
    }

    func testTruncatedFixedWidthReadThrows() {
        let stream = ByteStream(Data([0x01, 0x02, 0x03]))

        XCTAssertThrowsError(try stream.read(UInt32.self)) { error in
            guard case let BitcoinCoreErrors.Deserialization.notEnoughData(needed, available) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(needed, 4)
            XCTAssertEqual(available, 3)
        }
        XCTAssertThrowsError(try ByteStream(Data()).read(UInt8.self))
        XCTAssertThrowsError(try ByteStream(Data(repeating: 0, count: 7)).read(UInt64.self))
    }

    func testFailedReadDoesNotConsume() throws {
        let stream = ByteStream(Data([0x01, 0x02]))

        XCTAssertThrowsError(try stream.read(UInt32.self))
        XCTAssertEqual(stream.availableBytes, 2)
        XCTAssertEqual(try stream.read(UInt16.self), 0x0201)
    }

    func testReadFixedWidthAtOddOffsetsOfSlice() throws {
        // A slice with a non-zero `startIndex`, so every multi-byte read is at an unaligned address
        let backing = Data([0xEE, 0xEE, 0x7F, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x11, 0x22, 0x33, 0x44, 0x55])
        let slice = backing[3...]
        XCTAssertEqual(slice.startIndex, 3)

        let stream = ByteStream(slice)
        XCTAssertEqual(try stream.read(UInt8.self), 0x01)
        XCTAssertEqual(try stream.read(UInt64.self), 0x1108_0706_0504_0302)
        XCTAssertEqual(try stream.read(UInt32.self), 0x5544_3322)
        XCTAssertEqual(stream.availableBytes, 0)
    }

    // MARK: - VarInt

    func testReadVarInt() throws {
        XCTAssertEqual(try ByteStream(Data([0xFC])).read(VarInt.self).underlyingValue, 0xFC)
        XCTAssertEqual(try ByteStream(Data([0xFD, 0x01, 0x02])).read(VarInt.self).underlyingValue, 0x0201)
        XCTAssertEqual(try ByteStream(Data([0xFE, 0x01, 0x02, 0x03, 0x04])).read(VarInt.self).underlyingValue, 0x0403_0201)
        XCTAssertEqual(try ByteStream(Data([0xFF, 1, 2, 3, 4, 5, 6, 7, 8])).read(VarInt.self).underlyingValue, 0x0807_0605_0403_0201)
    }

    private func assertNotEnoughData(_ data: Data, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ByteStream(data).read(VarInt.self), file: file, line: line) { error in
            guard case BitcoinCoreErrors.Deserialization.notEnoughData = error else {
                return XCTFail("Unexpected error \(error)", file: file, line: line)
            }
        }
    }

    func testVarIntPrefixFDWithTooFewBytesThrows() {
        assertNotEnoughData(Data([0xFD]))
        assertNotEnoughData(Data([0xFD, 0x01]))
    }

    func testVarIntPrefixFEWithTooFewBytesThrows() {
        assertNotEnoughData(Data([0xFE]))
        assertNotEnoughData(Data([0xFE, 0x01, 0x02, 0x03]))
    }

    func testVarIntPrefixFFWithTooFewBytesThrows() {
        assertNotEnoughData(Data([0xFF]))
        assertNotEnoughData(Data([0xFF, 1, 2, 3, 4, 5, 6, 7]))
    }

    func testVarIntAtEndOfDataReturnsZero() throws {
        XCTAssertEqual(try ByteStream(Data()).read(VarInt.self).underlyingValue, 0)

        let stream = ByteStream(Data([0x05]))
        _ = try stream.read(UInt8.self)
        XCTAssertEqual(try stream.read(VarInt.self).underlyingValue, 0)
    }

    // MARK: - VarString

    func testReadVarString() throws {
        let value = try ByteStream(Data([0x03]) + "abc".data(using: .ascii)!).read(VarString.self)
        XCTAssertEqual(value.value, "abc")
    }

    func testVarStringLongerThanDataThrows() {
        // The production crash: a length prefix of 0xF4 (244) with only 3 bytes left
        XCTAssertThrowsError(try ByteStream(Data([0xF4, 0x00, 0x00, 0x00])).read(VarString.self))
    }

    func testVarStringWithHugeLengthThrows() {
        // length = 2^63, does not fit into Int
        let data = Data([0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80])
        XCTAssertThrowsError(try ByteStream(data).read(VarString.self)) { error in
            guard case BitcoinCoreErrors.Deserialization.invalidLength = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }

        // length = 2^64 - 1
        XCTAssertThrowsError(try ByteStream(Data([0xFF] + [UInt8](repeating: 0xFF, count: 8))).read(VarString.self))
    }

    func testNonAsciiVarStringDoesNotCrash() throws {
        XCTAssertEqual(try ByteStream(Data([0x02, 0xC3, 0xA9])).read(VarString.self).value, "é")
        XCTAssertEqual(try ByteStream(Data([0x02, 0xFF, 0x41])).read(VarString.self).value, "\u{FFFD}A")
        XCTAssertEqual(try ByteStream(Data([0x03, 0x41, 0x00, 0x42])).read(VarString.self).value, "AB")
    }

    // MARK: - Data

    func testDataCountLargerThanRemainingBytesThrows() {
        let stream = ByteStream(Data([0x01, 0x02, 0x03]))
        _ = try? stream.read(UInt8.self)

        XCTAssertThrowsError(try stream.read(Data.self, count: 3)) { error in
            guard case let BitcoinCoreErrors.Deserialization.notEnoughData(needed, available) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(needed, 3)
            XCTAssertEqual(available, 2)
        }
    }

    func testCountNotFittingIntThrows() {
        // VarInt 2^64 - 1 does not fit into Int
        let huge = Data([0xFF] + [UInt8](repeating: 0xFF, count: 8))

        XCTAssertThrowsError(try ByteStream(huge).readCount(maxItems: Int.max, minItemSize: 0)) { error in
            guard case BitcoinCoreErrors.Deserialization.tooManyItems = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
        XCTAssertThrowsError(try ByteStream(huge).read(VarString.self)) { error in
            guard case BitcoinCoreErrors.Deserialization.invalidLength = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testReadDataNegativeOrOversizedCountThrows() {
        let stream = ByteStream(Data([0x01, 0x02, 0x03]))

        XCTAssertThrowsError(try stream.read(Data.self, count: -1))
        XCTAssertThrowsError(try stream.read(Data.self, count: 4))
        XCTAssertThrowsError(try stream.read(Data.self, count: Int.max))
        XCTAssertEqual(try stream.read(Data.self, count: 3), Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(try stream.read(Data.self, count: 0), Data())
    }

    // MARK: - last

    func testLastAtEndIsNil() throws {
        let stream = ByteStream(Data([0x07]))

        XCTAssertEqual(stream.last, 0x07)
        _ = try stream.read(UInt8.self)
        XCTAssertNil(stream.last)
        XCTAssertNil(ByteStream(Data()).last)
    }

    // MARK: - Slices

    func testSliceWithNonZeroStartIndex() throws {
        let full = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05])
        let slice = full[2...]
        XCTAssertEqual(slice.startIndex, 2)

        let stream = ByteStream(slice)
        XCTAssertEqual(stream.availableBytes, 4)
        XCTAssertEqual(stream.last, 0x02)
        XCTAssertEqual(try stream.read(UInt8.self), 0x02)
        XCTAssertEqual(try stream.read(UInt16.self), 0x0403)
        XCTAssertEqual(try stream.read(Data.self, count: 1), Data([0x05]))
        XCTAssertNil(stream.last)
        XCTAssertThrowsError(try stream.read(UInt8.self))
    }

    // MARK: - readCount

    func testReadCount() throws {
        let stream = ByteStream(Data([0x02, 0xAA, 0xBB]))
        XCTAssertEqual(try stream.readCount(maxItems: 10, minItemSize: 1), 2)
    }

    func testReadCountAboveMaxItemsThrows() {
        XCTAssertThrowsError(try ByteStream(Data([0x03, 0, 0, 0])).readCount(maxItems: 2, minItemSize: 1)) { error in
            guard case BitcoinCoreErrors.Deserialization.tooManyItems = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testReadCountExceedingAvailableBytesThrows() {
        XCTAssertThrowsError(try ByteStream(Data([0x02, 0, 0, 0])).readCount(maxItems: 100, minItemSize: 2))
    }

    func testReadCountOverflowThrows() {
        // count = Int.max as VarInt, multiplied by item size would overflow
        let data = Data([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])
        XCTAssertThrowsError(try ByteStream(data).readCount(maxItems: Int.max, minItemSize: 36))
        // count = 2^64 - 1 does not fit into Int
        XCTAssertThrowsError(try ByteStream(Data([0xFF] + [UInt8](repeating: 0xFF, count: 8))).readCount(maxItems: Int.max, minItemSize: 0))
    }

    // MARK: - subStream

    func testSubStream() throws {
        let stream = ByteStream(Data([0x01, 0x02, 0x03, 0x04]))

        let sub = try stream.subStream(count: 2)
        XCTAssertEqual(sub.availableBytes, 2)
        XCTAssertEqual(try sub.read(UInt16.self), 0x0201)
        XCTAssertThrowsError(try sub.read(UInt8.self))

        XCTAssertEqual(stream.availableBytes, 2)
        XCTAssertEqual(try stream.read(UInt8.self), 0x03)
    }

    func testSubStreamBeyondDataThrows() {
        let stream = ByteStream(Data([0x01, 0x02]))

        XCTAssertThrowsError(try stream.subStream(count: 3))
        XCTAssertThrowsError(try stream.subStream(count: -1))
        XCTAssertEqual(stream.availableBytes, 2)
    }

    // MARK: - string(from:)

    func testStringFromData() {
        XCTAssertEqual(ByteStream.string(from: Data("version".utf8) + Data(repeating: 0, count: 5)), "version")
        XCTAssertEqual(ByteStream.string(from: Data([0xFF, 0xFE])), "\u{FFFD}\u{FFFD}")
    }
}
