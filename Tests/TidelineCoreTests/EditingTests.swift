import XCTest
@testable import TidelineCore

final class EditingTests: XCTestCase {
    func testGitHubFileFromRawURL() throws {
        let file = try XCTUnwrap(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml")!))
        XCTAssertEqual(file, GitHubFile(owner: "Riptide879", repo: "tideline", branch: "main", path: "manifest.yaml"))
        XCTAssertEqual(file.contentsURL.absoluteString,
                       "https://api.github.com/repos/Riptide879/tideline/contents/manifest.yaml?ref=main")
        XCTAssertEqual(file.updateURL.absoluteString, "https://api.github.com/repos/Riptide879/tideline/contents/manifest.yaml")
        XCTAssertEqual(file.editURL.absoluteString, "https://github.com/Riptide879/tideline/edit/main/manifest.yaml")
        XCTAssertEqual(file.repository, "Riptide879/tideline")
    }

    func testGitHubFileOtherSpellings() {
        XCTAssertEqual(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/a/b/refs/heads/dev/cfg/m.yaml")!),
                       GitHubFile(owner: "a", repo: "b", branch: "dev", path: "cfg/m.yaml"))
        XCTAssertEqual(GitHubFile(url: URL(string: "https://github.com/a/b/blob/main/manifest.yaml")!),
                       GitHubFile(owner: "a", repo: "b", branch: "main", path: "manifest.yaml"))
        XCTAssertNil(GitHubFile(url: URL(string: "https://example.com/a/b/main/manifest.yaml")!))
        XCTAssertNil(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/a/b/main")!))
        XCTAssertNil(GitHubFile(url: URL(fileURLWithPath: "/Users/me/manifest.yaml")))
    }

    func testContentDecodingAndUpdateBody() throws {
        // GitHub wraps base64 with newlines.
        let encoded = Data("apps:\n  - name: Thaw\n".utf8).base64EncodedString()
        let wrapped = encoded.prefix(10) + "\n" + encoded.dropFirst(10)
        let json = #"{"sha":"abc123","encoding":"base64","content":"\#(wrapped)"}"#.replacingOccurrences(of: "\n", with: "\\n")
        let content = try JSONDecoder().decode(GitHubContent.self, from: Data(json.utf8))
        XCTAssertEqual(content.sha, "abc123")
        XCTAssertEqual(content.text, "apps:\n  - name: Thaw\n")

        let body = try GitHubContent.updateBody(text: "version: 1\n", sha: "abc123", branch: "main", message: "Edit")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(object["sha"], "abc123")
        XCTAssertEqual(object["branch"], "main")
        XCTAssertEqual(object["message"], "Edit")
        XCTAssertEqual(object["content"].flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }, "version: 1\n")
    }

    func testEntryLines() throws {
        let result = try Manifest.parse("""
            apps:
              - name: Thaw
                bundle_id: com.stonerl.Thaw

              - name: Itsycal
                bundle_id: com.mowglii.ItsycalApp
            browsers:
              - name: Brave
                bundle_id: com.brave.Browser
            """)
        XCTAssertEqual(result.entryLines["apps/thaw"], 2)
        XCTAssertEqual(result.entryLines["apps/itsycal"], 5)
        XCTAssertEqual(result.entryLines["browsers/brave"], 8)
    }

    func testChangesSummary() throws {
        let old = try Manifest.parse("""
            settings:
              sync_interval_hours: 6
            apps:
              - name: Thaw
                bundle_id: com.stonerl.Thaw
              - name: Itsycal
                bundle_id: com.mowglii.ItsycalApp
            browsers:
              - name: Opera
                bundle_id: com.operasoftware.Opera
              - name: Safari
                bundle_id: com.apple.Safari
            """).manifest
        let new = try Manifest.parse("""
            settings:
              sync_interval_hours: 3
            apps:
              - name: Thaw
                bundle_id: com.stonerl.Thaw
                open_after_install: true
              - name: Rectangle
                bundle_id: com.knollsoft.Rectangle
            browsers:
              - name: Safari
                bundle_id: com.apple.Safari
                icon: icons/safari.icns
              - name: Brave
                bundle_id: com.brave.Browser
            """).manifest
        XCTAssertEqual(new.changes(from: old), [
            "changes Thaw", "adds Rectangle", "removes Itsycal",
            "adds browser Brave", "removes browser Opera",
            "changes browser Safari", "changes settings",
        ])
        XCTAssertEqual(new.changes(from: new), [])
    }

    func testCredentialHosts() {
        XCTAssertTrue(GitHubHosts.mayCarryCredential(URL(string: "https://raw.githubusercontent.com/a/b/main/m.yaml")!))
        XCTAssertTrue(GitHubHosts.mayCarryCredential(URL(string: "https://API.GITHUB.COM/repos/a/b")!))
        // Never over plain http, never to release downloads, never to look-alikes.
        XCTAssertFalse(GitHubHosts.mayCarryCredential(URL(string: "http://api.github.com/repos/a/b")!))
        XCTAssertFalse(GitHubHosts.mayCarryCredential(URL(string: "https://github.com/a/b/releases/download/v1/x.dmg")!))
        XCTAssertFalse(GitHubHosts.mayCarryCredential(URL(string: "https://objects.githubusercontent.com/x")!))
        XCTAssertFalse(GitHubHosts.mayCarryCredential(URL(string: "https://raw.githubusercontent.com.evil.test/a")!))
        XCTAssertFalse(GitHubHosts.mayCarryCredential(URL(string: "https://evil.test/?u=https://api.github.com")!))
    }

    func testOwnerOfAGitHubURL() {
        XCTAssertEqual(GitHubHosts.owner(of: URL(string: "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml")!), "Riptide879")
        XCTAssertEqual(GitHubHosts.owner(of: URL(string: "https://api.github.com/repos/thaw-app/Thaw/releases/latest")!), "thaw-app")
        XCTAssertNil(GitHubHosts.owner(of: URL(string: "https://api.github.com/user")!))
        XCTAssertNil(GitHubHosts.owner(of: URL(string: "https://example.com/Riptide879/x")!))
    }

    func testTagWithASlashIsOneSegment() {
        XCTAssertEqual(GitHubRelease.apiURL(repo: "a/b", tag: "release/1.0").absoluteString,
                       "https://api.github.com/repos/a/b/releases/tags/release%2F1.0")
    }
}
