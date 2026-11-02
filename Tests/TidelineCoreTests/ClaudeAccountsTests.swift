import XCTest
@testable import TidelineCore

final class ClaudeDataSwapTests: XCTestCase {
    private var root: URL!
    private var swap: ClaudeDataSwap!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-swap-\(UUID().uuidString)")
        swap = ClaudeDataSwap(live: root.appendingPathComponent("Claude"), store: root.appendingPathComponent("Store"))
        try FileManager.default.createDirectory(at: swap.live, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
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
    func testFirstSwitchPutsTheAccountAwayAndKeepsSharedParts() throws {
        try write("Cookies", "work session")
        try write("Local Storage/leveldb/000003.log", "work state")
        try write("config.json", "{}")
        try write("vm_bundles/claudevm.bundle/disk.img", "image")
        try write("claude-code/2.1.309/claude", "binary")

        try swap.swap(from: "work", to: "personal")

        XCTAssertEqual(try liveNames(), ["claude-code", "vm_bundles"])
        XCTAssertEqual(read("Cookies", in: swap.stored("work")), "work session")
        XCTAssertEqual(read("Local Storage/leveldb/000003.log", in: swap.stored("work")), "work state")
        XCTAssertTrue(swap.hasStoredData("work"))
        XCTAssertFalse(swap.hasStoredData("personal"))
        XCTAssertFalse(swap.liveHasAccountData)
    }

    func testSwitchingBackRestoresEachAccountsOwnFiles() throws {
        try write("Cookies", "work session")
        try write("vm_bundles/image", "image")
        try swap.swap(from: "work", to: "personal")
        try write("Cookies", "personal session")
        try write("window-state.json", "personal window")

        try swap.swap(from: "personal", to: "work")

        XCTAssertEqual(read("Cookies"), "work session")
        XCTAssertNil(read("window-state.json"))
        XCTAssertEqual(read("vm_bundles/image"), "image")
        XCTAssertEqual(read("Cookies", in: swap.stored("personal")), "personal session")
        XCTAssertEqual(read("window-state.json", in: swap.stored("personal")), "personal window")
        XCTAssertFalse(swap.hasStoredData("work"), "work's files are live again, not left behind")

        try swap.swap(from: "work", to: "personal")
        XCTAssertEqual(read("Cookies"), "personal session")
        XCTAssertEqual(read("Cookies", in: swap.stored("work")), "work session")
    }

    /// Files already put away for the account going out are kept, not mixed
    /// with its live ones.
    func testLeftoverFilesAreKeptBesideTheAccount() throws {
        try write("Cookies", "live")
        try write("Cookies", "left over", in: swap.stored("work"))

        try swap.swap(from: "work", to: "personal", date: Date(timeIntervalSince1970: 0))

        XCTAssertEqual(read("Cookies", in: swap.stored("work")), "live")
        let leftover = swap.store.appendingPathComponent("work/App left over 1970-01-01T00-00-00Z")
        XCTAssertEqual(read("Cookies", in: leftover), "left over")
    }

    /// A shared part found among an account's put-away files stays there
    /// rather than replacing the live one.
    func testSharedPartsAreNeverBroughtIn() throws {
        try write("vm_bundles/image", "live image")
        try write("Cookies", "work")
        try write("vm_bundles/image", "old image", in: swap.stored("personal"))
        try write("Cookies", "personal", in: swap.stored("personal"))

        try swap.swap(from: "work", to: "personal")

        XCTAssertEqual(read("vm_bundles/image"), "live image")
        XCTAssertEqual(read("Cookies"), "personal")
        XCTAssertEqual(read("vm_bundles/image", in: swap.stored("personal")), "old image")
    }

    /// When a move fails, everything already moved goes back.
    func testAFailedSwitchLeavesEverythingWhereItWas() throws {
        try write("Cookies", "work")
        try write("config.json", "{}")
        try write("Cookies", "personal", in: swap.stored("personal"))
        // The incoming account cannot be moved: its folder is read-only.
        let incoming = swap.stored("personal")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: incoming.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: incoming.path) }

        XCTAssertThrowsError(try swap.swap(from: "work", to: "personal"))

        XCTAssertEqual(try liveNames(), ["Cookies", "config.json"])
        XCTAssertEqual(read("Cookies"), "work")
        XCTAssertEqual(read("Cookies", in: incoming), "personal")
    }

    func testExchangingNamesSwapsThePutAwayFiles() throws {
        try write("Cookies", "really work", in: swap.stored("personal"))
        try swap.exchangeNames("personal", "work")
        XCTAssertEqual(read("Cookies", in: swap.stored("work")), "really work")
        XCTAssertFalse(swap.hasStoredData("personal"))
    }
}

final class ClaudeCodeConfigTests: XCTestCase {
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

    func testReadsTheAccountAndSummarisesIt() throws {
        let account = try XCTUnwrap(ClaudeCodeConfig.account(in: config))
        let summary = try XCTUnwrap(ClaudeCodeConfig.summary(of: account))
        XCTAssertEqual(summary.email, "me@work.example")
        XCTAssertEqual(summary.organization, "Work Inc")
        XCTAssertTrue(summary.looksLikeWork)
    }

    func testReplacingTheAccountKeepsEverythingElse() throws {
        let personal = Data(#"{"emailAddress":"me@home.example","organizationType":"claude_pro"}"#.utf8)
        let updated = try ClaudeCodeConfig.replacingAccount(in: config, with: personal)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        XCTAssertEqual((object["oauthAccount"] as? [String: Any])?["emailAddress"] as? String, "me@home.example")
        XCTAssertEqual(object["numStartups"] as? Int, 12)
        XCTAssertEqual(object["userID"] as? String, "abc")
        XCTAssertEqual(object["flag"] as? Bool, true)
        XCTAssertEqual(object["ratio"] as? Double, 0.25)
        XCTAssertNotNil((object["projects"] as? [String: Any])?["/Users/me/Code"])
        XCTAssertFalse(ClaudeCodeConfig.summary(of: try XCTUnwrap(ClaudeCodeConfig.account(in: updated)))!.looksLikeWork)
    }

    func testNoAccountSignsClaudeCodeOut() throws {
        let updated = try ClaudeCodeConfig.replacingAccount(in: config, with: nil)
        XCTAssertNil(try ClaudeCodeConfig.account(in: updated))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        XCTAssertEqual(object.count, 5)
    }

    func testRefusesAFileThatIsNotAnObject() {
        XCTAssertThrowsError(try ClaudeCodeConfig.replacingAccount(in: Data("[1, 2]".utf8), with: nil))
    }
}
