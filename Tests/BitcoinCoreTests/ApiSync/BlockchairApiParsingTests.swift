@testable import BitcoinCore
import XCTest

/// `BlockchairApi.lastBlockHeader()` needs the network, so the validation it applies to the `/stats` response is
/// tested through the extracted `blockHeaderItem(hash:height:timestamp:)`.
final class BlockchairApiParsingTests: XCTestCase {
    private let validHash = "00000000000000000002a7c4c1e48d76c5a37902165a270156b7a8d72728a054"

    func testValidResponseIsAccepted() throws {
        let item = try BlockchairApi.blockHeaderItem(hash: validHash, height: 800_000, timestamp: 1_690_168_629)

        XCTAssertEqual(item.height, 800_000)
        XCTAssertEqual(item.hash.count, 32)
    }

    func testNonHexOrWrongLengthBlockHashThrows() {
        // non-hex, empty, 31 bytes, odd number of hex digits
        let hashes = ["not a hash", "", String(validHash.dropFirst(2)), String(validHash.dropFirst())]

        for hash in hashes {
            XCTAssertThrowsError(try BlockchairApi.blockHeaderItem(hash: hash, height: 800_000, timestamp: 0), "hash: \(hash)") { error in
                guard case BlockchairApi.ResponseError.invalidBlockHash = error else {
                    return XCTFail("Unexpected error \(error)")
                }
            }
        }
    }

    func testBlockHeightOutsideInt32RangeThrows() {
        for height in [Int(Int32.max) + 1, -1] {
            XCTAssertThrowsError(try BlockchairApi.blockHeaderItem(hash: validHash, height: height, timestamp: 0)) { error in
                guard case BlockchairApi.ResponseError.invalidBlockHeight = error else {
                    return XCTFail("Unexpected error \(error)")
                }
            }
        }
    }
}
