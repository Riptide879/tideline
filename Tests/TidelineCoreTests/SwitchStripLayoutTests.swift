import XCTest
@testable import TidelineCore

final class SwitchStripLayoutTests: XCTestCase {
    typealias Layout = SwitchStripLayout

    /// On its own the strip has no limit; this used to crash at launch.
    func testUnlimitedRoomShowsEveryRowAtFullHeight() {
        XCTAssertEqual(Layout.rowHeight(rows: 5, room: .infinity, status: false), 36)
        XCTAssertEqual(Layout.columnsHeight(rows: 5, room: .infinity, status: false), 24 + 5 * 36)
        XCTAssertEqual(Layout.height(rows: 5, room: .infinity, status: true), 20 + 24 + 5 * 36 + 22)
        XCTAssertEqual(Layout.columnsHeight(rows: 12, room: .infinity, status: false), 24 + 6 * 36)
    }

    /// Above Search or Ask on the built-in display: about 209 points.
    func testRowsShrinkToFitBeforeScrolling() {
        XCTAssertEqual(Layout.rowHeight(rows: 5, room: 209, status: false), 33)
        XCTAssertEqual(Layout.height(rows: 5, room: 209, status: false), 209)
    }

    /// On the Sidecar display there is less room: whole rows, the rest scroll.
    func testTooLittleRoomShowsWholeRowsOnly() {
        XCTAssertEqual(Layout.rowHeight(rows: 5, room: 156, status: false), 30)
        XCTAssertEqual(Layout.columnsHeight(rows: 5, room: 156, status: false), 24 + 3 * 30)
        XCTAssertLessThanOrEqual(Layout.height(rows: 5, room: 156, status: false), 156)
    }

    func testNoRoomAtAllStillShowsOneRow() {
        XCTAssertEqual(Layout.columnsHeight(rows: 3, room: 0, status: false), 24 + 30)
        XCTAssertEqual(Layout.columnsHeight(rows: 3, room: -50, status: true), 24 + 30)
        XCTAssertEqual(Layout.columnsHeight(rows: 0, room: .infinity, status: false), 24 + 36)
    }
}
