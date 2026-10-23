import XCTest
@testable import TidelineCore

final class RoutineTests: XCTestCase {
    private var repositoryManifest: String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("manifest.yaml")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private let startWork = Routine(
        name: "Start Work",
        open: ["1Password", "Claude"],
        openHidden: ["Mail", "Notion", "Notion Calendar", "Slack", "WhatsApp", "Zoom", "Google Chrome"],
        github: "work-account"
    )

    func testParsing() throws {
        let result = try Manifest.parse("""
            routines:
              - name: Start Work
                open: [1Password, Claude]
                open_hidden: [Mail, "Notion Calendar"]
                browser: com.google.Chrome
                github: work-account
                shortcut: Work Focus
              - name: Stop Work
                quit:
                  - Mail
                  - Slack
              - name: Typo
                opne: [Mail]
            """)
        let routines = result.manifest.routines
        XCTAssertEqual(routines.map(\.id), ["start-work", "stop-work", "typo"])
        XCTAssertEqual(routines[0].open, ["1Password", "Claude"])
        XCTAssertEqual(routines[0].openHidden, ["Mail", "Notion Calendar"])
        XCTAssertEqual(routines[0].browser, "com.google.Chrome")
        XCTAssertEqual(routines[0].github, "work-account")
        XCTAssertEqual(routines[0].shortcut, "Work Focus")
        XCTAssertEqual(routines[1].quit, ["Mail", "Slack"])
        XCTAssertTrue(result.issues.contains { $0.severity == .warning && $0.message.contains("opne") })
        XCTAssertEqual(routines[0].link.absoluteString, "tideline://routine/start-work")
    }

    func testStepsRunQuitFirstAndRoundTrip() {
        var routine = Routine(name: "Swap", quit: ["Safari"], open: ["Google Chrome"], hide: ["Mail"])
        XCTAssertEqual(routine.steps.map(\.action), [.quit, .open, .hide])
        let steps = routine.steps
        routine.setSteps(steps.reversed())
        XCTAssertEqual(routine.quit, ["Safari"])
        XCTAssertEqual(routine.open, ["Google Chrome"])
        XCTAssertEqual(routine.hide, ["Mail"])
    }

    func testWritingKeepsTheRestOfTheManifest() throws {
        let original = repositoryManifest
        let stop = Routine(name: "Stop Work", quit: ["Mail", "Slack", "Zoom"], github: "Riptide879")
        let empty = Routine(name: "Open Apps")
        let written = try ManifestWriter.replacingRoutines([startWork, stop, empty], in: original)
        let parsed = try Manifest.parse(written)
        XCTAssertEqual(parsed.manifest.routines, [startWork, stop, empty])
        XCTAssertEqual(parsed.manifest.apps, try Manifest.parse(original).manifest.apps, "apps untouched")
        XCTAssertEqual(parsed.manifest.browsers, try Manifest.parse(original).manifest.browsers, "browsers untouched")

        // Rewriting replaces the section in place rather than adding another.
        let again = try ManifestWriter.replacingRoutines([stop], in: written)
        XCTAssertEqual(try Manifest.parse(again).manifest.routines, [stop])
        XCTAssertEqual(again.components(separatedBy: "\nroutines:").count, 2)
        XCTAssertTrue(again.hasPrefix(String(original.prefix(200))), "the start of the file is untouched")
        XCTAssertEqual(try Manifest.parse(again).manifest.changes(from: parsed.manifest),
                       ["removes routine Start Work", "removes routine Open Apps"], "Stop Work is unchanged")
    }

    func testAwkwardAppNamesAreQuotedInLists() throws {
        let routine = Routine(name: "Odd", open: ["Plain", "Comma, Inc", "[Brackets]", "Colon: App", "yes", "1Password"])
        let text = try ManifestWriter.replacingRoutines([routine], in: "apps:\n")
        XCTAssertEqual(try Manifest.parse(text).manifest.routines.first?.open, routine.open)
    }

    func testRoutinesSectionBeforeOtherSections() throws {
        let original = "routines:\n  - name: Old\n    open: [Mail]\n\n# Apps\napps:\n  - name: A\n    bundle_id: com.example.a\n"
        let text = try ManifestWriter.replacingRoutines([Routine(name: "New", open: ["Notes"])], in: original)
        let manifest = try Manifest.parse(text).manifest
        XCTAssertEqual(manifest.routines.map(\.name), ["New"])
        XCTAssertEqual(manifest.apps.map(\.name), ["A"])
        XCTAssertTrue(text.contains("\n\n# Apps\napps:"), "the comment heading the next section stays")
    }
}
