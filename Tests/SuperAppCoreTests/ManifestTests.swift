import XCTest
@testable import SuperAppCore

final class ManifestTests: XCTestCase {
    /// The manifest shipped at the repository root must always load cleanly,
    /// since it is also bundled into the app as the first-run fallback.
    func testRepositoryManifestLoadsWithoutIssues() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("manifest.yaml")
        let result = try Manifest.parse(String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(result.issues, [])

        let names = result.manifest.apps.map(\.name)
        XCTAssertTrue(names.contains("Thaw"))
        XCTAssertTrue(names.contains("Itsycal"))
        XCTAssertTrue(names.contains("NetBird"))

        let thaw = try XCTUnwrap(result.manifest.apps.first { $0.id == "thaw" })
        XCTAssertEqual(thaw.sources, [
            .github(repo: "thaw-app/Thaw", asset: "Thaw_*.zip", tag: nil),
            .brew(cask: "thaw"),
        ])
        XCTAssertEqual(thaw.teamID, "456BPWQ6U5")
        XCTAssertTrue(thaw.autoInstall)
        XCTAssertTrue(thaw.openAfterInstall)

        let duck = try XCTUnwrap(result.manifest.browsers.first { $0.id == "duckduckgo" })
        XCTAssertEqual(duck.app.bundleIDs, ["com.duckduckgo.macos.browser", "com.duckduckgo.mobile.ios"])
        XCTAssertFalse(duck.app.autoInstall, "browsers are opt-in")
        XCTAssertTrue(duck.launcher)

        let safari = try XCTUnwrap(result.manifest.browsers.first { $0.id == "safari" })
        XCTAssertEqual(safari.icon, "icons/safari.icns")
        XCTAssertEqual(result.manifest.settings.syncIntervalHours, 6)
    }

    func testShorthandSourcesKeepWrittenOrder() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Example
                bundle_id: com.example.app
                brew: example
                url: https://example.com/Example.zip
                sha256: \(String(repeating: "a", count: 64))
            """)
        XCTAssertEqual(result.issues, [])
        XCTAssertEqual(result.manifest.apps[0].sources, [
            .brew(cask: "example"),
            .url(URL(string: "https://example.com/Example.zip")!, sha256: String(repeating: "a", count: 64)),
        ])
    }

    func testSourcesList() throws {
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
        XCTAssertEqual(result.issues, [])
        XCTAssertEqual(result.manifest.apps[0].sources, [
            .github(repo: "a/b", asset: nil, tag: "v1.2"),
            .github(repo: "c/d", asset: "*.dmg", tag: nil),
        ])
    }

    func testBadEntryIsSkippedButOthersApply() throws {
        let result = try Manifest.parse("""
            apps:
              - name: No Detection
                brew: nope
              - name: Good
                bundle_id: com.example.good
                brew: good
            """)
        XCTAssertEqual(result.manifest.apps.map(\.name), ["Good"])
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues[0].severity, .error)
        XCTAssertTrue(result.issues[0].message.contains("bundle_id"))
        XCTAssertTrue(result.issues[0].path.contains("No Detection"))
    }

    func testTyposAreWarnedAbout() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Typo
                bundle_id: com.example.typo
                gihub: owner/repo
            """)
        XCTAssertEqual(result.manifest.apps.count, 1)
        XCTAssertTrue(result.issues.contains { $0.severity == .warning && $0.message.contains("gihub") })
    }

    func testPlainHTTPDownloadsAreRefused() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Insecure
                bundle_id: com.example.insecure
                url: http://example.com/a.zip
            """)
        XCTAssertTrue(result.manifest.apps.isEmpty)
        XCTAssertTrue(result.issues[0].message.contains("https"))
    }

    func testMisplacedPinIsAnError() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Pinned
                bundle_id: com.example.pinned
                github: a/b
                sha256: \(String(repeating: "0", count: 64))
            """)
        XCTAssertTrue(result.manifest.apps.isEmpty)
        XCTAssertTrue(result.issues[0].message.contains("sha256"))
    }

    func testMixingSourceStylesIsAnError() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Mixed
                bundle_id: com.example.mixed
                brew: mixed
                sources:
                  - brew: other
            """)
        XCTAssertTrue(result.manifest.apps.isEmpty)
    }

    func testDuplicateIDs() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Same Name
                bundle_id: com.example.one
              - name: same name
                bundle_id: com.example.two
            """)
        XCTAssertEqual(result.manifest.apps.count, 1)
        XCTAssertTrue(result.issues.contains { $0.severity == .error && $0.message.contains("already used") })
    }

    func testTeamIDFormat() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Bad Team
                bundle_id: com.example.team
                team_id: abc
            """)
        XCTAssertTrue(result.manifest.apps.isEmpty)
    }

    func testNewerVersionIsRefused() {
        XCTAssertThrowsError(try Manifest.parse("version: 2")) { error in
            XCTAssertEqual(error as? ManifestError, .unsupportedVersion(2))
        }
    }

    func testStructuralErrors() {
        XCTAssertThrowsError(try Manifest.parse("- just\n- a list"))
        XCTAssertThrowsError(try Manifest.parse("apps: nope"))
        XCTAssertThrowsError(try Manifest.parse("apps: [\n")) { error in
            guard case .yaml = error as? ManifestError else { return XCTFail("\(error)") }
        }
    }

    func testEmptyManifest() throws {
        let result = try Manifest.parse("")
        XCTAssertEqual(result.manifest, Manifest())
    }

    func testSlug() {
        XCTAssertEqual(Manifest.slug("ChatGPT Atlas"), "chatgpt-atlas")
        XCTAssertEqual(Manifest.slug("  Zen!  "), "zen")
    }
}

final class SupportTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertEqual(Versions.compare("1.10", "1.9"), .orderedDescending)
        XCTAssertEqual(Versions.compare("v2.0", "2.0.0"), .orderedSame)
        XCTAssertEqual(Versions.compare("0.15.12", "0.15.14"), .orderedAscending)
        XCTAssertEqual(Versions.compare("2.0.1-beta3", "2.0.1"), .orderedSame)
        XCTAssertTrue(Versions.isAtLeast("154.0.8037.58", "150"))
        XCTAssertFalse(Versions.isAtLeast("1.100", "2.0"))
    }

    func testInventoryStatus() {
        let entry = AppEntry(id: "x", name: "X", bundleIDs: ["com.x"], minVersion: "2.0")
        let old = InstalledApp(path: "/Applications/X.app", bundleID: "com.x", version: "1.9")
        let new = InstalledApp(path: "/Applications/X.app", bundleID: "com.x", version: "2.1")
        XCTAssertEqual(Inventory.status(of: entry, installed: nil), .missing)
        XCTAssertEqual(Inventory.status(of: entry, installed: old), .outdated(old, required: "2.0"))
        XCTAssertEqual(Inventory.status(of: entry, installed: new), .installed(new))
    }

    func testUnattendedInstallsNeedATeamID() {
        var entry = AppEntry(id: "x", name: "X", bundleIDs: ["com.x"], sources: [.brew(cask: "x")])
        XCTAssertEqual(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true), .noTeamPin)
        entry.teamID = "ABCDE12345"
        XCTAssertNil(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true))
        XCTAssertEqual(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: false), .turnedOff)
        entry.autoInstall = false
        XCTAssertEqual(Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: true), .optedOut)

        // Switching automatic installs off is a choice, not a problem.
        XCTAssertFalse(AutoInstallBlocker.turnedOff.needsAttention)
        XCTAssertTrue(AutoInstallBlocker.noTeamPin.needsAttention)
    }

    func testAppStoreEntriesNeedNoTeamPin() throws {
        let result = try Manifest.parse("""
            apps:
              - name: WireGuard
                bundle_id: com.wireguard.macos
                mas: 1451685025
              - name: Windows App
                bundle_id: com.microsoft.rdc.macos
                mas: https://apps.apple.com/us/app/windows-app/id1295203466?mt=12
            """)
        XCTAssertEqual(result.issues, [])
        let wireguard = result.manifest.apps[0]
        XCTAssertEqual(wireguard.sources, [.mas(id: 1451685025)])
        XCTAssertTrue(wireguard.isAppStoreOnly)
        XCTAssertEqual(Inventory.autoInstallBlocker(for: wireguard, autoInstallEnabled: true), .appStore(id: 1451685025))
        XCTAssertEqual(result.manifest.apps[1].sources, [.mas(id: 1295203466)])
        XCTAssertEqual(InstallSource.appStoreURL(id: 1451685025).absoluteString, "macappstore://apps.apple.com/app/id1451685025")

        let bad = try Manifest.parse("apps:\n  - name: X\n    bundle_id: com.x.y\n    mas: wireguard\n")
        XCTAssertTrue(bad.manifest.apps.isEmpty)
        XCTAssertTrue(bad.issues[0].message.contains("App Store ID"))
    }

    func testEphemeralLocations() {
        XCTAssertTrue(Inventory.isEphemeralLocation("/Volumes/Thaw/Thaw.app"))
        XCTAssertTrue(Inventory.isEphemeralLocation("/Users/me/.Trash/Old.app"))
        XCTAssertFalse(Inventory.isEphemeralLocation("/Applications/Thaw.app"))
        // Where Launch Services reports Safari on current macOS.
        XCTAssertFalse(Inventory.isEphemeralLocation("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"))
    }

    func testAssetSelectionWithPattern() {
        let thaw = assets("Thaw.dmg", "Thaw.dmg.sha256", "Thaw56-55.delta", "Thaw_2.0.1.zip", "Thaw_2.0.1.cdx.json")
        XCTAssertEqual(AssetSelector.select(from: thaw, pattern: "Thaw_*.zip")?.name, "Thaw_2.0.1.zip")
        XCTAssertNil(AssetSelector.select(from: thaw, pattern: "*.pkg"))
    }

    func testAssetSelectionHeuristics() {
        let thaw = assets("Thaw.dmg", "Thaw.dmg.sha256", "Thaw.dmg.sigstore.json", "Thaw56-55.delta", "Thaw_2.0.1.zip")
        XCTAssertEqual(AssetSelector.select(from: thaw, pattern: nil)?.name, "Thaw.dmg")

        let rust = assets("rustdesk-1.4.9-x86_64.dmg", "rustdesk-1.4.9-aarch64.dmg", "rustdesk-1.4.9.exe")
        XCTAssertEqual(AssetSelector.select(from: rust, pattern: nil, arch: "arm64")?.name, "rustdesk-1.4.9-aarch64.dmg")
        XCTAssertEqual(AssetSelector.select(from: rust, pattern: "*.dmg", arch: "x86_64")?.name, "rustdesk-1.4.9-x86_64.dmg")

        let netbird = assets("netbird_0.79.0_darwin.pkg", "netbird_0.79.0_darwin_arm64.pkg", "netbird_0.79.0_linux_amd64.tar.gz")
        XCTAssertEqual(AssetSelector.select(from: netbird, pattern: "netbird_*_darwin.pkg")?.name, "netbird_0.79.0_darwin.pkg")
    }

    func testReleaseDecoding() throws {
        let json = #"{"tag_name":"2.0.1","assets":[{"name":"Thaw.dmg","browser_download_url":"https://github.com/x/y/releases/download/2.0.1/Thaw.dmg","size":10}]}"#
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        XCTAssertEqual(release.tagName, "2.0.1")
        XCTAssertEqual(release.assets.first?.size, 10)
        XCTAssertEqual(GitHubRelease.apiURL(repo: "a/b", tag: nil).absoluteString, "https://api.github.com/repos/a/b/releases/latest")
        XCTAssertEqual(GitHubRelease.apiURL(repo: "a/b", tag: "v1").absoluteString, "https://api.github.com/repos/a/b/releases/tags/v1")
    }

    func testManifestLocations() {
        XCTAssertNil(ManifestLocation.parse("http://example.com/manifest.yaml"))
        XCTAssertEqual(ManifestLocation.parse("~/x.yaml")?.isFileURL, true)
        XCTAssertEqual(ManifestLocation.parse("https://raw.githubusercontent.com/a/b/main/manifest.yaml")?.host, "raw.githubusercontent.com")

        let raw = URL(string: "https://raw.githubusercontent.com/Riptide879/superapp/main/manifest.yaml")!
        XCTAssertEqual(ManifestLocation.githubEditURL(for: raw)?.absoluteString,
                       "https://github.com/Riptide879/superapp/edit/main/manifest.yaml")
        let refs = URL(string: "https://raw.githubusercontent.com/a/b/refs/heads/dev/cfg/m.yaml")!
        XCTAssertEqual(ManifestLocation.githubEditURL(for: refs)?.absoluteString, "https://github.com/a/b/edit/dev/cfg/m.yaml")

        XCTAssertEqual(ManifestLocation.resolve("icons/brave.icns", relativeTo: raw)?.absoluteString,
                       "https://raw.githubusercontent.com/Riptide879/superapp/main/icons/brave.icns")
        XCTAssertNil(ManifestLocation.resolve("../secrets", relativeTo: raw))
        XCTAssertNil(ManifestLocation.resolve("http://example.com/a.icns", relativeTo: raw))
        let local = URL(fileURLWithPath: "/Users/me/superapp/manifest.yaml")
        XCTAssertEqual(ManifestLocation.resolve("icons/a.icns", relativeTo: local)?.path, "/Users/me/superapp/icons/a.icns")
    }

    private func assets(_ names: String...) -> [GitHubRelease.Asset] {
        names.map { GitHubRelease.Asset(name: $0, browserDownloadURL: URL(string: "https://example.com/\($0)")!) }
    }
}
