import Testing
@testable import TidelineCore

struct SwitchColumnTests {
    private let all = Set(SwitchColumn.allCases)

    @Test func testEveryColumnChosenAndOnShowsInStripOrder() {
        #expect(SwitchColumn.shown(chosen: all, isOn: { _ in true }) == [.routines, .browser, .github, .claude])
    }

    /// Two chosen, two shown: nothing else takes their place.
    @Test func testOnlyChosenColumnsShow() {
        #expect(SwitchColumn.shown(chosen: [.claude, .github], isOn: { _ in true }) == [.github, .claude])
        #expect(SwitchColumn.shown(chosen: [.browser], isOn: { _ in true }) == [.browser])
    }

    /// Turning Default Browser off on General hides its column, though the
    /// column itself is still chosen.
    @Test func testColumnWhoseComponentIsOffStaysHidden() {
        let browserOff = SwitchColumn.shown(chosen: all, isOn: { $0 != .browser })
        #expect(browserOff == [.routines, .github, .claude])
    }

    @Test func testNothingChosenShowsNothing() {
        #expect(SwitchColumn.shown(chosen: [], isOn: { _ in true }).isEmpty)
        #expect(SwitchColumn.shown(chosen: [.claude], isOn: { $0 != .claude }).isEmpty)
    }

    @Test func testOnlyFourColumnsAreCompact() {
        #expect(!SwitchColumn.isCompact(columns: 1))
        #expect(!SwitchColumn.isCompact(columns: 3))
        #expect(SwitchColumn.isCompact(columns: 4))
    }
}
