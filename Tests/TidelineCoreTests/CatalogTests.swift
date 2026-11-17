import Foundation
import Testing
@testable import TidelineCore

struct ManifestWriterTests {
    private var repositoryManifest: String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("manifest.yaml")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    @Test func testAddingAnAppKeepsEverythingElse() throws {
        let original = repositoryManifest
        // A name the real manifest will never have, so this keeps working as it grows.
        let draft = EntryDraft(name: "Writer Test App", summary: "VPN tunnels", bundleIDs: ["com.example.writer-test"],
                               sources: [.mas(id: 1000000001)])
        let (text, id) = try ManifestWriter.adding(draft, to: original)
        #expect(id == "writer-test-app")

        let result = try Manifest.parse(text)
        #expect(result.issues == [])
        let added = try #require(result.manifest.apps.last)
        #expect(added.name == "Writer Test App")
        #expect(added.sources == [.mas(id: 1000000001)])
        // It goes at the end of apps:, before browsers:.
        let addedLine = try #require(result.entryLines["apps/writer-test-app"])
        let safariLine = try #require(result.entryLines["browsers/safari"])
        #expect(addedLine < safariLine)

        // Removing the added lines gives back the original byte for byte:
        // comments and blank lines all survive.
        let removed = try ManifestWriter.removing(entry: "apps/writer-test-app", from: text)
        #expect(removed == original)
    }

    @Test func testAddingABrowserAndADuplicateName() throws {
        var text = repositoryManifest
        text = try ManifestWriter.adding(EntryDraft(name: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"],
                                                    sources: [.brew(cask: "vivaldi")], isBrowser: true), to: text).text
        let second = try ManifestWriter.adding(EntryDraft(name: "Vivaldi", bundleIDs: ["com.vivaldi.Snapshot"],
                                                          sources: [.brew(cask: "vivaldi@snapshot")], isBrowser: true), to: text)
        #expect(second.id == "vivaldi-2")
        let browsers = try Manifest.parse(second.text).manifest.browsers
        #expect(browsers.suffix(2).map(\.id) == ["vivaldi", "vivaldi-2"])
        #expect(!(browsers.last!.app.autoInstall), "browsers stay opt-in")
    }

    @Test func testAddingCreatesAMissingSection() throws {
        let (text, _) = try ManifestWriter.adding(
            EntryDraft(name: "Thaw", bundleIDs: ["com.stonerl.Thaw"], teamID: "456BPWQ6U5",
                       sources: [.github(repo: "thaw-app/Thaw", asset: "Thaw_*.zip", tag: nil), .brew(cask: "thaw")]),
            to: "version: 1\n# just a comment\n")
        #expect(text == """
            version: 1
            # just a comment

            apps:
              - name: Thaw
                bundle_id: com.stonerl.Thaw
                team_id: 456BPWQ6U5
                github: thaw-app/Thaw
                asset: "Thaw_*.zip"
                brew: thaw

            """)
        #expect(try Manifest.parse(text).manifest.apps.first?.teamID == "456BPWQ6U5")
    }

    @Test func testAddingToAListLevelWithItsKey() throws {
        let original = "apps:\n- name: A\n  bundle_id: com.example.a\nbrowsers:\n- name: B\n  bundle_id: com.example.b\n"
        let (text, _) = try ManifestWriter.adding(EntryDraft(name: "C", bundleIDs: ["com.example.c"]), to: original)
        #expect(try Manifest.parse(text).manifest.apps.map(\.name) == ["A", "C"])
        #expect(try Manifest.parse(text).manifest.browsers.map(\.name) == ["B"])
    }

    @Test func testRepeatedSourceKindsUseAList() throws {
        let draft = EntryDraft(name: "Two", bundleIDs: ["com.example.two"], sources: [
            .github(repo: "a/b", asset: "*.dmg", tag: nil), .github(repo: "c/d", asset: nil, tag: "v1"),
        ])
        let (text, _) = try ManifestWriter.adding(draft, to: "apps:\n")
        #expect(try Manifest.parse(text).manifest.apps.first?.sources == draft.sources)
        #expect(text.contains("sources:\n      - github: a/b"))
    }

    @Test func testRemovingKeepsNeighbouringComments() throws {
        let original = repositoryManifest
        let text = try ManifestWriter.removing(entry: "apps/ghostty", from: original)
        #expect(!text.contains("ghostty"))
        // The comment that introduces the next group stays.
        #expect(text.contains("# Listed for the Apps view, but not installed on their own."))
        let withoutDuck = try ManifestWriter.removing(entry: "browsers/duckduckgo", from: original)
        #expect(!withoutDuck.contains("DuckDuckGo"))
        #expect(!withoutDuck.contains("reuses the iOS identifier"), "a comment inside the entry goes with it")
        #expect(!withoutDuck.contains("\n\n\n"))
        #expect(throws: (any Error).self) { try ManifestWriter.removing(entry: "apps/nope", from: original) }
    }

    @Test func testSettingAKey() throws {
        let original = repositoryManifest
        let pinned = try ManifestWriter.setting("team_id", to: "43AQ936H96", inEntry: "browsers/firefox", text: original)
        let firefox = try #require(try Manifest.parse(pinned).manifest.browsers.first { $0.id == "firefox" })
        #expect(firefox.app.teamID == "43AQ936H96")
        #expect(pinned.contains("    bundle_id: org.mozilla.firefox\n    team_id: 43AQ936H96\n"))

        let replaced = try ManifestWriter.setting("team_id", to: "ABCDE12345", inEntry: "browsers/chrome", text: original)
        #expect(try Manifest.parse(replaced).manifest.browsers.first { $0.id == "chrome" }?.app.teamID == "ABCDE12345")
        #expect(replaced.components(separatedBy: "\n").count == original.components(separatedBy: "\n").count)
    }

    @Test func testHomebrewGoesFirst() throws {
        let original = repositoryManifest
        let (text, id) = try ManifestWriter.adding(.homebrew, to: original.replacingOccurrences(of: "  - name: Homebrew\n", with: "  - name: Homebrew Gone\n"), atTop: true)
        let manifest = try Manifest.parse(text).manifest
        let homebrew = try #require(manifest.apps.first)
        #expect(homebrew.id == id)
        #expect(homebrew.providesHomebrew)
        #expect(homebrew.paths == ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
        #expect(homebrew.teamID == "927JGANW46")
        #expect(homebrew.sources == [.github(repo: "Homebrew/brew", asset: "Homebrew*.pkg", tag: nil)])
        #expect(!manifest.lacksHomebrew)

        let withoutIt = try Manifest.parse("apps:\n  - name: X\n    bundle_id: com.x.y\n    brew: x\n").manifest
        #expect(withoutIt.lacksHomebrew, "a brew source with nothing to install Homebrew")
        #expect(try !Manifest.parse("apps:\n  - name: X\n    bundle_id: com.x.y\n    mas: 123456789\n").manifest.lacksHomebrew)
    }

    @Test func testAddingAtTopKeepsTheSectionComment() throws {
        let original = "apps:\n  # The essentials\n  - name: A\n    bundle_id: com.example.a\n"
        let (text, _) = try ManifestWriter.adding(EntryDraft(name: "B", bundleIDs: ["com.example.b"]), to: original, atTop: true)
        #expect(text == "apps:\n  # The essentials\n  - name: B\n    bundle_id: com.example.b\n\n  - name: A\n    bundle_id: com.example.a\n")
    }

    @Test func testScalarsReadBackUnchanged() throws {
        let values = ["Menu bar: hides items", "yes", "1.10", "Perplexity's AI browser", "#tag", "https://x.test/a",
                      "trailing ", "- dash", "quote \" and \\ backslash", "Tab\there", "Ünïcødé", "null", "*star", "a: b # c"]
        for value in values {
            let text = "key: \(ManifestWriter.scalar(value))\n"
            #expect(try YAML.parse(text)["key"]?.string == value, "for \(value) written as \(ManifestWriter.scalar(value))")
        }
        #expect(ManifestWriter.scalar("com.wireguard.macos") == "com.wireguard.macos")
    }
}

struct CatalogTests {
    private let fixture = #"""
    [
      {"token": "thaw", "name": ["Thaw"], "desc": "Menu bar manager", "homepage": "https://github.com/thaw-app/Thaw",
       "version": "2.1.0", "url": "https://github.com/thaw-app/Thaw/releases/download/2.1.0/Thaw_2.1.0.zip",
       "deprecated": false, "disabled": false,
       "artifacts": [{"uninstall": [{"quit": ["com.stonerl.Thaw", "com.stonerl.Thaw.MenuBarItemService"]}]},
                     {"app": ["Thaw.app"]},
                     {"zap": [{"trash": ["~/Library/Preferences/com.stonerl.Thaw.plist"]}]}]},
      {"token": "brave-browser", "name": ["Brave"], "desc": "Web browser focusing on privacy", "homepage": "https://brave.com/",
       "version": "1.97.57.0", "url": "https://updates-cdn.bravesoftware.com/x.dmg", "deprecated": false, "disabled": false,
       "artifacts": [{"app": ["Brave Browser.app"]},
                     {"zap": [{"trash": ["~/Library/Application Support/BraveSoftware",
                                         "~/Library/Caches/com.brave.Browser",
                                         "~/Library/Preferences/com.brave.Browser.plist",
                                         "~/Library/Saved Application State/com.brave.Browser.savedState"]}]}]},
      {"token": "gone", "name": ["Gone"], "desc": "Removed", "version": "1", "url": "https://example.com/g.zip",
       "deprecated": true, "disabled": true, "artifacts": []},
      {"token": "rectangle", "name": ["Rectangle"], "desc": "Move and resize windows using keyboard shortcuts or snap areas",
       "version": "2.0.3", "url": "https://github.com/rxhanson/Rectangle/releases/download/v2.0.3/Rectangle2.0.3.dmg",
       "deprecated": false, "disabled": false,
       "artifacts": [{"uninstall": [{"quit": "com.knollsoft.Rectangle", "login_item": "Rectangle"}]}, {"app": ["Rectangle.app"]}]},
      {"token": "noid", "name": ["No ID"], "desc": "Nothing to go on", "version": "3.0,123",
       "url": "https://github.com/o/noid/releases/download/v3.0/NoID-3.0-123.dmg", "deprecated": false, "disabled": false,
       "artifacts": [{"app": ["No ID.app"]}]}
    ]
    """#

    private func casks() throws -> [CaskInfo] { try CaskCatalog.parse(Data(fixture.utf8)) }

    @Test func testParsingDropsDisabledCasks() throws {
        #expect(try casks().map(\.token) == ["thaw", "brave-browser", "rectangle", "noid"])
    }

    @Test func testBundleIdentifiers() throws {
        let byToken = Dictionary(uniqueKeysWithValues: try casks().map { ($0.token, $0) })
        #expect(byToken["thaw"]?.bundleIDs.first == "com.stonerl.Thaw", "the helper is dropped in favour of the app")
        #expect(byToken["brave-browser"]?.bundleIDs == ["com.brave.Browser"])
        #expect(byToken["rectangle"]?.bundleIDs == ["com.knollsoft.Rectangle"])
        #expect(byToken["noid"]?.bundleIDs == [])
    }

    @Test func testGitHubSources() {
        #expect(CaskCatalog.githubSource(url: "https://github.com/thaw-app/Thaw/releases/download/2.1.0/Thaw_2.1.0.zip", version: "2.1.0") == GitHubSourceGuess(repo: "thaw-app/Thaw", asset: "Thaw_*.zip"))
        #expect(CaskCatalog.githubSource(url: "https://github.com/rxhanson/Rectangle/releases/download/v2.0.3/Rectangle2.0.3.dmg", version: "2.0.3") == GitHubSourceGuess(repo: "rxhanson/Rectangle", asset: "Rectangle*.dmg"))
        #expect(CaskCatalog.githubSource(url: "https://github.com/o/noid/releases/download/v3.0/NoID-3.0-123.dmg", version: "3.0,123") == GitHubSourceGuess(repo: "o/noid", asset: "NoID-*-*.dmg"))
        #expect(CaskCatalog.githubSource(url: "https://github.com/utmapp/UTM/releases/download/v4.7.5/UTM.dmg", version: "4.7.5") == GitHubSourceGuess(repo: "utmapp/UTM", asset: "UTM.dmg"))
        #expect(CaskCatalog.githubSource(url: "https://dl.google.com/chrome/mac/googlechrome.dmg", version: "1") == nil)
    }

    @Test func testSearchRanking() throws {
        let all = try casks()
        #expect(CaskCatalog.search(all, for: "thaw").first?.token == "thaw")
        #expect(CaskCatalog.search(all, for: "BRAVE").map(\.token) == ["brave-browser"])
        #expect(CaskCatalog.search(all, for: "snap").map(\.token) == ["rectangle"], "matches the description")
        #expect(CaskCatalog.search(all, for: "  ") == [])
    }

    @Test func testDraftFromCask() throws {
        let byToken = Dictionary(uniqueKeysWithValues: try casks().map { ($0.token, $0) })
        let thaw = EntryDraft(cask: try #require(byToken["thaw"]))
        #expect(thaw.sources == [.github(repo: "thaw-app/Thaw", asset: "Thaw_*.zip", tag: nil), .brew(cask: "thaw")])
        #expect(thaw.bundleIDs == ["com.stonerl.Thaw"])
        #expect(thaw.teamID == nil)
        #expect(!thaw.isBrowser)

        let brave = EntryDraft(cask: try #require(byToken["brave-browser"]), installedBundleID: "com.brave.Browser",
                               installedTeamID: "KL8N8XSYF4")
        #expect(brave.isBrowser)
        #expect(brave.teamID == "KL8N8XSYF4")
        #expect(brave.sources == [.brew(cask: "brave-browser")])

        let noid = EntryDraft(cask: try #require(byToken["noid"]))
        #expect(noid.paths == ["/Applications/No ID.app"], "found by path when there is no identifier")
        #expect(throws: Never.self) { try ManifestWriter.adding(noid, to: "apps:\n") }
    }

    @Test func testAppStoreResults() throws {
        let json = #"""
        {"resultCount": 1, "results": [{"trackId": 1363637349, "trackName": "Unread: An RSS Reader",
          "bundleId": "com.goldenhillsoftware.Unread2", "sellerName": "John Brayton", "price": 0.0, "formattedPrice": "Free",
          "description": "Unread is an RSS reader for iPhone, iPad and Mac. It is designed for reading.\nMore text.",
          "trackViewUrl": "https://apps.apple.com/us/app/unread-an-rss-reader/id1363637349?mt=12&uo=4",
          "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.png", "genres": ["News", "Productivity"]}]}
        """#
        let app = try #require(JSONDecoder().decode(AppStoreSearch.Response.self, from: Data(json.utf8)).results.first)
        #expect(app.isFree)
        #expect(app.pageURL?.absoluteString == "https://apps.apple.com/us/app/unread-an-rss-reader/id1363637349")

        let draft = EntryDraft(appStore: app)
        #expect(draft.sources == [.mas(id: 1363637349)])
        #expect(draft.bundleIDs == ["com.goldenhillsoftware.Unread2"])
        #expect(draft.summary == "Unread is an RSS reader for iPhone, iPad and Mac")
        #expect(!draft.isBrowser)

        // The name has a colon-space, so it must be quoted to read back.
        let (text, id) = try ManifestWriter.adding(draft, to: "apps:\n")
        #expect(id == "unread-an-rss-reader")
        #expect(try Manifest.parse(text).manifest.apps.first?.name == "Unread: An RSS Reader")

        // A passing mention of a browser deep in the description is not a browser.
        let mention = #"{"results": [{"trackId": 1, "trackName": "Reader", "bundleId": "com.example.reader", "description": "Read articles.\nOpen links in your web browser."}]}"#
        let reader = try #require(JSONDecoder().decode(AppStoreSearch.Response.self, from: Data(mention.utf8)).results.first)
        #expect(!EntryDraft(appStore: reader).isBrowser)
        #expect(EntryDraft.shortSummary(String(repeating: "word ", count: 30)) == String(repeating: "word ", count: 17).trimmingCharacters(in: .whitespaces) + "…")

        #expect(AppStoreSearch.searchURL(term: "rss reader", country: "us").absoluteString == "https://itunes.apple.com/search?term=rss%20reader&entity=macSoftware&country=us&limit=25")
    }
}
