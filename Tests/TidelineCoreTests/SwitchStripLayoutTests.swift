import Foundation
import Testing
@testable import TidelineCore

struct SwitchStripLayoutTests {
    typealias Layout = SwitchStripLayout

    /// On its own the strip has no limit; this used to crash at launch.
    @Test func testUnlimitedRoomShowsEveryRowAtFullHeight() {
        #expect(Layout.rowHeight(rows: 5, room: .infinity, status: false) == 36)
        #expect(Layout.columnsHeight(rows: 5, room: .infinity, status: false) == CGFloat(24 + 5 * 36))
        #expect(Layout.height(rows: 5, room: .infinity, status: true) == CGFloat(20 + 24 + 5 * 36 + 22))
        #expect(Layout.columnsHeight(rows: 12, room: .infinity, status: false) == CGFloat(24 + 6 * 36))
    }

    /// Above Search or Ask on the built-in display: about 209 points.
    @Test func testRowsShrinkToFitBeforeScrolling() {
        #expect(Layout.rowHeight(rows: 5, room: 209, status: false) == 33)
        #expect(Layout.height(rows: 5, room: 209, status: false) == 209)
    }

    /// On the Sidecar display there is less room: whole rows, the rest scroll.
    @Test func testTooLittleRoomShowsWholeRowsOnly() {
        #expect(Layout.rowHeight(rows: 5, room: 156, status: false) == 30)
        #expect(Layout.columnsHeight(rows: 5, room: 156, status: false) == CGFloat(24 + 3 * 30))
        #expect(Layout.height(rows: 5, room: 156, status: false) <= 156)
    }

    @Test func testNoRoomAtAllStillShowsOneRow() {
        #expect(Layout.columnsHeight(rows: 3, room: 0, status: false) == CGFloat(24 + 30))
        #expect(Layout.columnsHeight(rows: 3, room: -50, status: true) == CGFloat(24 + 30))
        #expect(Layout.columnsHeight(rows: 0, room: .infinity, status: false) == CGFloat(24 + 36))
    }
}
