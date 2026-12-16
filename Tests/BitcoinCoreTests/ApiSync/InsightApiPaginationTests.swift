@testable import BitcoinCore
import XCTest

final class InsightApiPaginationTests: XCTestCase {
    func testStopsWhenAllItemsFetched() throws {
        XCTAssertNil(try InsightApi.nextPageStart(totalItems: 120, from: 100, to: 120))
        XCTAssertNil(try InsightApi.nextPageStart(totalItems: 120, from: 100, to: 150))
        XCTAssertNil(try InsightApi.nextPageStart(totalItems: 0, from: 0, to: 0))
    }

    func testContinuesFromCursor() throws {
        XCTAssertEqual(try InsightApi.nextPageStart(totalItems: 120, from: 0, to: 50), 50)
    }

    func testCursorThatDoesNotAdvanceWhileItemsRemainThrows() {
        for to in [40, 50] {
            XCTAssertThrowsError(try InsightApi.nextPageStart(totalItems: 120, from: 50, to: to)) { error in
                guard case InsightApi.InsightApiError.invalidPagination = error else {
                    return XCTFail("Unexpected error \(error)")
                }
            }
        }
    }
}
