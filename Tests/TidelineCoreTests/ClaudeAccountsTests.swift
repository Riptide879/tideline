import Foundation
import Testing
@testable import TidelineCore

// A class, so each test gets a fresh folder in init and deinit removes it.
final class ClaudeDataSwapTests {
    private let root: URL
    private let swap: ClaudeDataSwap

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-swap-\(UUID().uuidString)")
        swap = ClaudeDataSwap(live: root.appendingPathComponent("Claude"), store: root.appendingPathComponent("Store"))
        try FileManager.default.createDirectory(at: swap.live, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ text: String, in folder: URL? = nil) throws {
        let url = (folder ?? swap.live).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ name: String, in folder: URL? = nil) -> String? {
        try? String(contentsOf: (folder ?? swap.live).appendingPathComponent(name), encoding: .utf8)
    }

    private func liveNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: swap.live.path).sorted()
    }

    /// The first switch to an account never used: its side starts empty, so
    /// Claude opens to its sign-in page, and the shared parts stay.
    @Test func testFirstSwitchPutsTheAccountAwayAndKeepsSharedParts() throws {
        try write("Cookies", "work session")
        try write("Local Storage/leveldb/000003.log", "work state")
        try write("config.json", "{}")
        try write("vm_bundles/claudevm.bundle/disk.img", "image")
        try write("claude-code/2.1.309/claude", "binary")

        try swap.swap(from: "work", to: "personal")

        #expect(try liveNames() == ["claude-code", "vm_bundles"])
        #expect(read("Cookies", in: swap.stored("work")) == "work session")
        #expect(read("Local Storage/leveldb/000003.log", in: swap.stored("work")) == "work state")
        #expect(swap.hasStoredData("work"))
        #expect(!swap.hasStoredData("personal"))
        #expect(!swap.liveHasAccountData)
    }

    @Test func testSwitchingBackRestoresEachAccountsOwnFiles() throws {
        try write("Cookies", "work session")
        try write("vm_bundles/image", "image")
        try swap.swap(from: "work", to: "personal")
        try write("Cookies", "personal session")
        try write("window-state.json", "personal window")

        try swap.swap(from: "personal", to: "work")

        #expect(read("Cookies") == "work session")
        #expect(read("window-state.json") == nil)
        #expect(read("vm_bundles/image") == "image")
        #expect(read("Cookies", in: swap.stored("personal")) == "personal session")
        #expect(read("window-state.json", in: swap.stored("personal")) == "personal window")
        #expect(!swap.hasStoredData("work"), "work's files are live again, not left behind")

        try swap.swap(from: "work", to: "personal")
        #expect(read("Cookies") == "personal session")
        #expect(read("Cookies", in: swap.stored("work")) == "work session")
    }

    /// Files already put away for the account going out are kept, not mixed
    /// with its live ones.
    @Test func testLeftoverFilesAreKeptBesideTheAccount() throws {
        try write("Cookies", "live")
        try write("Cookies", "left over", in: swap.stored("work"))

        try swap.swap(from: "work", to: "personal", date: Date(timeIntervalSince1970: 0))

        #expect(read("Cookies", in: swap.stored("work")) == "live")
        let leftover = swap.store.appendingPathComponent("work/App left over 1970-01-01T00-00-00Z")
        #expect(read("Cookies", in: leftover) == "left over")
    }

    /// A shared part found among an account's put-away files stays there
    /// rather than replacing the live one.
    @Test func testSharedPartsAreNeverBroughtIn() throws {
        try write("vm_bundles/image", "live image")
        try write("Cookies", "work")
        try write("vm_bundles/image", "old image", in: swap.stored("personal"))
        try write("Cookies", "personal", in: swap.stored("personal"))

        try swap.swap(from: "work", to: "personal")

        #expect(read("vm_bundles/image") == "live image")
        #expect(read("Cookies") == "personal")
        #expect(read("vm_bundles/image", in: swap.stored("personal")) == "old image")
    }

    /// When a move fails, everything already moved goes back.
    @Test func testAFailedSwitchLeavesEverythingWhereItWas() throws {
        try write("Cookies", "work")
        try write("config.json", "{}")
        try write("Cookies", "personal", in: swap.stored("personal"))
        // The incoming account cannot be moved: its folder is read-only.
        let incoming = swap.stored("personal")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: incoming.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: incoming.path) }

        #expect(throws: (any Error).self) { try swap.swap(from: "work", to: "personal") }

        #expect(try liveNames() == ["Cookies", "config.json"])
        #expect(read("Cookies") == "work")
        #expect(read("Cookies", in: incoming) == "personal")
    }

    @Test func testExchangingNamesSwapsThePutAwayFiles() throws {
        try write("Cookies", "really work", in: swap.stored("personal"))
        try swap.exchangeNames("personal", "work")
        #expect(read("Cookies", in: swap.stored("work")) == "really work")
        #expect(!swap.hasStoredData("personal"))
    }
}

struct ClaudeCodeConfigTests {
    private let config = Data("""
    {
      "numStartups": 12,
      "projects": {"/Users/me/Code": {"allowedTools": []}},
      "oauthAccount": {"emailAddress": "me@work.example", "organizationName": "Work Inc", "organizationType": "claude_team"},
      "userID": "abc",
      "flag": true,
      "ratio": 0.25
    }
    """.utf8)

    @Test func testReadsTheAccountAndSummarisesIt() throws {
        let account = try #require(try ClaudeCodeConfig.account(in: config))
        let summary = try #require(ClaudeCodeConfig.summary(of: account))
        #expect(summary.email == "me@work.example")
        #expect(summary.organization == "Work Inc")
        #expect(summary.looksLikeWork)
    }

    @Test func testReplacingTheAccountKeepsEverythingElse() throws {
        let personal = Data(#"{"emailAddress":"me@home.example","organizationType":"claude_pro"}"#.utf8)
        let updated = try ClaudeCodeConfig.replacingAccount(in: config, with: personal)
        let object = try #require(try JSONSerialization.jsonObject(with: updated) as? [String: Any])
        #expect((object["oauthAccount"] as? [String: Any])?["emailAddress"] as? String == "me@home.example")
        #expect(object["numStartups"] as? Int == 12)
        #expect(object["userID"] as? String == "abc")
        #expect(object["flag"] as? Bool == true)
        #expect(object["ratio"] as? Double == 0.25)
        #expect((object["projects"] as? [String: Any])?["/Users/me/Code"] != nil)
        let account = try #require(try ClaudeCodeConfig.account(in: updated))
        #expect(!ClaudeCodeConfig.summary(of: account)!.looksLikeWork)
    }

    @Test func testNoAccountSignsClaudeCodeOut() throws {
        let updated = try ClaudeCodeConfig.replacingAccount(in: config, with: nil)
        #expect(try ClaudeCodeConfig.account(in: updated) == nil)
        let object = try #require(try JSONSerialization.jsonObject(with: updated) as? [String: Any])
        #expect(object.count == 5)
    }

    @Test func testRefusesAFileThatIsNotAnObject() {
        #expect(throws: (any Error).self) { try ClaudeCodeConfig.replacingAccount(in: Data("[1, 2]".utf8), with: nil) }
    }
}
