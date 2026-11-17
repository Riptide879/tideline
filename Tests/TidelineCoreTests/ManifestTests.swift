import Foundation
import Testing
@testable import TidelineCore

struct ManifestTests {
    /// The manifest shipped at the repository root must always load cleanly,
    /// since it is also bundled into the app as the first-run fallback.
    @Test func testRepositoryManifestLoadsWithoutIssues() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("manifest.yaml")
        let result = try Manifest.parse(String(contentsOf: url, encoding: .utf8))
        #expect(result.issues == [])

        let names = result.manifest.apps.map(\.name)
        #expect(names.contains("Thaw"))
        #expect(names.contains("Itsycal"))
        #expect(names.contains("NetBird"))

        let thaw = try #require(result.manifest.apps.first { $0.id == "thaw" })
        #expect(thaw.sources == [
            .github(repo: "thaw-app/Thaw", asset: "Thaw_*.zip", tag: nil),
            .brew(cask: "thaw"),
        ])
        #expect(thaw.teamID == "456BPWQ6U5")
        #expect(thaw.autoInstall)
        #expect(thaw.openAfterInstall)

        let duck = try #require(result.manifest.browsers.first { $0.id == "duckduckgo" })
        #expect(duck.app.bundleIDs == ["com.duckduckgo.macos.browser", "com.duckduckgo.mobile.ios"])
        #expect(!duck.app.autoInstall, "browsers are opt-in")
        #expect(duck.launcher)

        let safari = try #require(result.manifest.browsers.first { $0.id == "safari" })
        #expect(safari.icon == "icons/safari.icns")
        #expect(result.manifest.settings.syncIntervalHours == 6)
    }

    @Test func testShorthandSourcesKeepWrittenOrder() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Example
                bundle_id: com.example.app
                brew: example
                url: https://example.com/Example.zip
                sha256: \(String(repeating: "a", count: 64))
            """)
        #expect(result.issues == [])
        #expect(result.manifest.apps[0].sources == [
            .brew(cask: "example"),
            .url(URL(string: "https://example.com/Example.zip")!, sha256: String(repeating: "a", count: 64)),
        ])
    }

    @Test func testSourcesList() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Example
                bundle_id: com.example.app
                sources:
                  - github: a/b
                    tag: v1.2
                  - github: c/d
                    asset: "*.dmg"
            """)
        #expect(result.issues == [])
        #expect(result.manifest.apps[0].sources == [
            .github(repo: "a/b", asset: nil, tag: "v1.2"),
            .github(repo: "c/d", asset: "*.dmg", tag: nil),
        ])
    }

    @Test func testBadEntryIsSkippedButOthersApply() throws {
        let result = try Manifest.parse("""
            apps:
              - name: No Detection
                brew: nope
              - name: Good
                bundle_id: com.example.good
                brew: good
            """)
        #expect(result.manifest.apps.map(\.name) == ["Good"])
        #expect(result.issues.count == 1)
        #expect(result.issues[0].severity == .error)
        #expect(result.issues[0].message.contains("bundle_id"))
        #expect(result.issues[0].path.contains("No Detection"))
    }

    @Test func testTyposAreWarnedAbout() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Typo
                bundle_id: com.example.typo
                gihub: owner/repo
            """)
        #expect(result.manifest.apps.count == 1)
        #expect(result.issues.contains { $0.severity == .warning && $0.message.contains("gihub") })
    }

    @Test func testPlainHTTPDownloadsAreRefused() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Insecure
                bundle_id: com.example.insecure
                url: http://example.com/a.zip
            """)
        #expect(result.manifest.apps.isEmpty)
        #expect(result.issues[0].message.contains("https"))
    }

    @Test func testMisplacedPinIsAnError() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Pinned
                bundle_id: com.example.pinned
                github: a/b
                sha256: \(String(repeating: "0", count: 64))
            """)
        #expect(result.manifest.apps.isEmpty)
        #expect(result.issues[0].message.contains("sha256"))
    }

    @Test func testMixingSourceStylesIsAnError() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Mixed
                bundle_id: com.example.mixed
                brew: mixed
                sources:
                  - brew: other
            """)
        #expect(result.manifest.apps.isEmpty)
    }

    @Test func testDuplicateIDs() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Same Name
                bundle_id: com.example.one
              - name: same name
                bundle_id: com.example.two
            """)
        #expect(result.manifest.apps.count == 1)
        #expect(result.issues.contains { $0.severity == .error && $0.message.contains("already used") })
    }

    @Test func testTeamIDFormat() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Bad Team
                bundle_id: com.example.team
                team_id: abc
            """)
        #expect(result.manifest.apps.isEmpty)
    }

    @Test func testNewerVersionIsRefused() {
        #expect(throws: ManifestError.unsupportedVersion(2)) { try Manifest.parse("version: 2") }
    }

    @Test func testStructuralErrors() {
        #expect(throws: (any Error).self) { try Manifest.parse("- just\n- a list") }
        #expect(throws: (any Error).self) { try Manifest.parse("apps: nope") }
        do {
            _ = try Manifest.parse("apps: [\n")
            Issue.record("expected an error")
        } catch {
            guard case .yaml = error as? ManifestError else { Issue.record("\(error)"); return }
        }
    }

    @Test func testEmptyManifest() throws {
        let result = try Manifest.parse("")
        #expect(result.manifest == Manifest())
    }

    @Test func testSlug() {
        #expect(Manifest.slug("ChatGPT Atlas") == "chatgpt-atlas")
        #expect(Manifest.slug("  Zen!  ") == "zen")
    }
}

struct SupportTests {
    @Test func testVersionComparison() {
        #expect(Versions.compare("1.10", "1.9") == .orderedDescending)
        #expect(Versions.compare("v2.0", "2.0.0") == .orderedSame)
        #expect(Versions.compare("0.15.12", "0.15.14") == .orderedAscending)
        #expect(Versions.compare("2.0.1-beta3", "2.0.1") == .orderedSame)
        #expect(Versions.isAtLeast("154.0.8037.58", "150"))
        #expect(!Versions.isAtLeast("1.100", "2.0"))
    }

    @Test func testInventoryStatus() {
        let entry = AppEntry(id: "x", name: "X", bundleIDs: ["com.x"], minVersion: "2.0")
        let old = InstalledApp(path: "/Applications/X.app", bundleID: "com.x", version: "1.9")
        let new = InstalledApp(path: "/Applications/X.app", bundleID: "com.x", version: "2.1")
        #expect(Inventory.status(of: entry, installed: nil) == .missing)
        #expect(Inventory.status(of: entry, installed: old) == .outdated(old, required: "2.0"))
        #expect(Inventory.status(of: entry, installed: new) == .installed(new))
    }

    @Test func testUnattendedInstallsNeedATeamID() {
        var entry = AppEntry(id: "x", name: "X", bundleIDs: ["com.x"], sources: [.brew(cask: "x")])
        #expect(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true) == .noTeamPin)
        entry.teamID = "ABCDE12345"
        #expect(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true) == nil)
        #expect(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: false) == .turnedOff)
        entry.autoInstall = false
        #expect(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true) == .optedOut)

        // Switching automatic installs off is a choice, not a problem.
        #expect(!AutoInstallBlocker.turnedOff.needsAttention)
        #expect(AutoInstallBlocker.noTeamPin.needsAttention)
    }

    @Test func testAppStoreEntriesNeedNoTeamPin() throws {
        let result = try Manifest.parse("""
            apps:
              - name: WireGuard
                bundle_id: com.wireguard.macos
                mas: 1451685025
              - name: Windows App
                bundle_id: com.microsoft.rdc.macos
                mas: https://apps.apple.com/us/app/windows-app/id1295203466?mt=12
            """)
        #expect(result.issues == [])
        let wireguard = result.manifest.apps[0]
        #expect(wireguard.sources == [.mas(id: 1451685025)])
        #expect(wireguard.isAppStoreOnly)
        #expect(Inventory.autoInstallBlocker(for: wireguard, autoInstallEnabled: true) == .appStore(id: 1451685025))
        #expect(result.manifest.apps[1].sources == [.mas(id: 1295203466)])
        #expect(InstallSource.appStoreURL(id: 1451685025).absoluteString == "macappstore://apps.apple.com/app/id1451685025")

        let bad = try Manifest.parse("apps:\n  - name: X\n    bundle_id: com.x.y\n    mas: wireguard\n")
        #expect(bad.manifest.apps.isEmpty)
        #expect(bad.issues[0].message.contains("App Store ID"))
    }

    @Test func testEphemeralLocations() {
        #expect(Inventory.isEphemeralLocation("/Volumes/Thaw/Thaw.app"))
        #expect(Inventory.isEphemeralLocation("/Users/me/.Trash/Old.app"))
        #expect(!Inventory.isEphemeralLocation("/Applications/Thaw.app"))
        // Where Launch Services reports Safari on current macOS.
        #expect(!Inventory.isEphemeralLocation("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"))
    }

    @Test func testAssetSelectionWithPattern() {
        let thaw = assets("Thaw.dmg", "Thaw.dmg.sha256", "Thaw56-55.delta", "Thaw_2.0.1.zip", "Thaw_2.0.1.cdx.json")
        #expect(AssetSelector.select(from: thaw, pattern: "Thaw_*.zip")?.name == "Thaw_2.0.1.zip")
        #expect(AssetSelector.select(from: thaw, pattern: "*.pkg") == nil)
    }

    @Test func testAssetSelectionHeuristics() {
        let thaw = assets("Thaw.dmg", "Thaw.dmg.sha256", "Thaw.dmg.sigstore.json", "Thaw56-55.delta", "Thaw_2.0.1.zip")
        #expect(AssetSelector.select(from: thaw, pattern: nil)?.name == "Thaw.dmg")

        let rust = assets("rustdesk-1.4.9-x86_64.dmg", "rustdesk-1.4.9-aarch64.dmg", "rustdesk-1.4.9.exe")
        #expect(AssetSelector.select(from: rust, pattern: nil, arch: "arm64")?.name == "rustdesk-1.4.9-aarch64.dmg")
        #expect(AssetSelector.select(from: rust, pattern: "*.dmg", arch: "x86_64")?.name == "rustdesk-1.4.9-x86_64.dmg")

        let netbird = assets("netbird_0.79.0_darwin.pkg", "netbird_0.79.0_darwin_arm64.pkg", "netbird_0.79.0_linux_amd64.tar.gz")
        #expect(AssetSelector.select(from: netbird, pattern: "netbird_*_darwin.pkg")?.name == "netbird_0.79.0_darwin.pkg")
    }

    @Test func testReleaseDecoding() throws {
        let json = #"{"tag_name":"2.0.1","assets":[{"name":"Thaw.dmg","browser_download_url":"https://github.com/x/y/releases/download/2.0.1/Thaw.dmg","size":10}]}"#
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        #expect(release.tagName == "2.0.1")
        #expect(release.assets.first?.size == 10)
        #expect(GitHubRelease.apiURL(repo: "a/b", tag: nil).absoluteString == "https://api.github.com/repos/a/b/releases/latest")
        #expect(GitHubRelease.apiURL(repo: "a/b", tag: "v1").absoluteString == "https://api.github.com/repos/a/b/releases/tags/v1")
    }

    @Test func testManifestLocations() {
        #expect(ManifestLocation.parse("http://example.com/manifest.yaml") == nil)
        #expect(ManifestLocation.parse("~/x.yaml")?.isFileURL == true)
        #expect(ManifestLocation.parse("https://raw.githubusercontent.com/a/b/main/manifest.yaml")?.host == "raw.githubusercontent.com")

        let raw = URL(string: "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml")!
        #expect(ManifestLocation.githubEditURL(for: raw)?.absoluteString == "https://github.com/Riptide879/tideline/edit/main/manifest.yaml")
        let refs = URL(string: "https://raw.githubusercontent.com/a/b/refs/heads/dev/cfg/m.yaml")!
        #expect(ManifestLocation.githubEditURL(for: refs)?.absoluteString == "https://github.com/a/b/edit/dev/cfg/m.yaml")

        #expect(ManifestLocation.resolve("icons/brave.icns", relativeTo: raw)?.absoluteString == "https://raw.githubusercontent.com/Riptide879/tideline/main/icons/brave.icns")
        #expect(ManifestLocation.resolve("../secrets", relativeTo: raw) == nil)
        #expect(ManifestLocation.resolve("http://example.com/a.icns", relativeTo: raw) == nil)
        let local = URL(fileURLWithPath: "/Users/me/tideline/manifest.yaml")
        #expect(ManifestLocation.resolve("icons/a.icns", relativeTo: local)?.path == "/Users/me/tideline/icons/a.icns")
    }

    private func assets(_ names: String...) -> [GitHubRelease.Asset] {
        names.map { GitHubRelease.Asset(name: $0, browserDownloadURL: URL(string: "https://example.com/\($0)")!) }
    }
}
