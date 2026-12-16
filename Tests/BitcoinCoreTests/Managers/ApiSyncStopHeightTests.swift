@testable import BitcoinCore
import XCTest

final class ApiSyncStopHeightTests: XCTestCase {
    func testStoredCutoffWins() {
        XCTAssertEqual(ApiSyncStateManager.scanStopHeight(storedCutoff: 700), 700)
    }

    func testWithoutCutoffScansEverything() {
        XCTAssertEqual(ApiSyncStateManager.scanStopHeight(storedCutoff: nil), 0)
    }

    func testCompletedScanNeverLowersCutoff() {
        XCTAssertEqual(ApiSyncStateManager.nextCutoff(existing: 900, new: 700), 900)
        XCTAssertEqual(ApiSyncStateManager.nextCutoff(existing: 700, new: 900), 900)
        XCTAssertEqual(ApiSyncStateManager.nextCutoff(existing: nil, new: 700), 700)
    }
}
