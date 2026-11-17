import Foundation
import Testing
@testable import TidelineCore

struct RoutineTests {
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
        github: "greggd-asec"
    )

    @Test func testParsing() throws {
        let result = try Manifest.parse("""
            routines:
              - name: Start Work
                open: [1Password, Claude]
                open_hidden: [Mail, "Notion Calendar"]
                browser: com.google.Chrome
                github: greggd-asec
                shortcut: Work Focus
              - name: Stop Work
                quit:
                  - Mail
                  - Slack
              - name: Typo
                opne: [Mail]
            """)
        let routines = result.manifest.routines
        #expect(routines.map(\.id) == ["start-work", "stop-work", "typo"])
        #expect(routines[0].open == ["1Password", "Claude"])
        #expect(routines[0].openHidden == ["Mail", "Notion Calendar"])
        #expect(routines[0].browser == "com.google.Chrome")
        #expect(routines[0].github == "greggd-asec")
        #expect(routines[0].shortcut == "Work Focus")
        #expect(routines[1].quit == ["Mail", "Slack"])
        #expect(result.issues.contains { $0.severity == .warning && $0.message.contains("opne") })
        #expect(routines[0].link.absoluteString == "tideline://routine/start-work")
    }

    @Test func testStepsRunQuitFirstAndRoundTrip() {
        var routine = Routine(name: "Swap", quit: ["Safari"], open: ["Google Chrome"], hide: ["Mail"])
        #expect(routine.steps.map(\.action) == [.quit, .open, .hide])
        let steps = routine.steps
        routine.setSteps(steps.reversed())
        #expect(routine.quit == ["Safari"])
        #expect(routine.open == ["Google Chrome"])
        #expect(routine.hide == ["Mail"])
    }

    @Test func testWritingKeepsTheRestOfTheManifest() throws {
        let original = repositoryManifest
        let stop = Routine(name: "Stop Work", quit: ["Mail", "Slack", "Zoom"], github: "Riptide879")
        let empty = Routine(name: "Open Apps")
        let written = try ManifestWriter.replacingRoutines([startWork, stop, empty], in: original)
        let parsed = try Manifest.parse(written)
        #expect(parsed.manifest.routines == [startWork, stop, empty])
        #expect(try parsed.manifest.apps == Manifest.parse(original).manifest.apps, "apps untouched")
        #expect(try parsed.manifest.browsers == Manifest.parse(original).manifest.browsers, "browsers untouched")

        // Rewriting replaces the section in place rather than adding another.
        let again = try ManifestWriter.replacingRoutines([stop], in: written)
        #expect(try Manifest.parse(again).manifest.routines == [stop])
        #expect(again.components(separatedBy: "\nroutines:").count == 2)
        #expect(again.hasPrefix(String(original.prefix(200))), "the start of the file is untouched")
        #expect(try Manifest.parse(again).manifest.changes(from: parsed.manifest) == ["removes routine Start Work", "removes routine Open Apps"], "Stop Work is unchanged")
    }

    @Test func testAwkwardAppNamesAreQuotedInLists() throws {
        let routine = Routine(name: "Odd", open: ["Plain", "Comma, Inc", "[Brackets]", "Colon: App", "yes", "1Password"])
        let text = try ManifestWriter.replacingRoutines([routine], in: "apps:\n")
        #expect(try Manifest.parse(text).manifest.routines.first?.open == routine.open)
    }

    @Test func testRoutinesSectionBeforeOtherSections() throws {
        let original = "routines:\n  - name: Old\n    open: [Mail]\n\n# Apps\napps:\n  - name: A\n    bundle_id: com.example.a\n"
        let text = try ManifestWriter.replacingRoutines([Routine(name: "New", open: ["Notes"])], in: original)
        let manifest = try Manifest.parse(text).manifest
        #expect(manifest.routines.map(\.name) == ["New"])
        #expect(manifest.apps.map(\.name) == ["A"])
        #expect(text.contains("\n\n# Apps\napps:"), "the comment heading the next section stays")
    }
}
