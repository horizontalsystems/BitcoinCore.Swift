@testable import BitcoinCore
import XCTest

final class Bip69Tests: XCTestCase {
    private func output(value: Int, payload: Data) -> Output {
        Output(withValue: value, index: 0, lockingScript: Data(), lockingScriptPayload: payload)
    }

    func testOutputsWithEqualValueAndSlicedPayloadsSortLexicographically() {
        // `dropFirst()` slices have `startIndex == 1`, like the payload `Base58AddressConverter` used to build
        let smaller = Data([0xFF, 0x00, 0x01, 0x02]).dropFirst()
        let larger = Data([0xFF, 0x00, 0x01, 0x03]).dropFirst()
        XCTAssertEqual(smaller.startIndex, 1)

        let smallerOutput = output(value: 1000, payload: smaller)
        let largerOutput = output(value: 1000, payload: larger)

        XCTAssertTrue(Bip69.outputComparator(smallerOutput, largerOutput))
        XCTAssertFalse(Bip69.outputComparator(largerOutput, smallerOutput))
        XCTAssertFalse(Bip69.outputComparator(smallerOutput, smallerOutput))

        let sorted = [largerOutput, smallerOutput].sorted(by: Bip69.outputComparator)
        XCTAssertTrue(sorted[0] === smallerOutput)
    }
}
