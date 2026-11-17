import Foundation
import Testing
@testable import TidelineCore

struct EditingTests {
    @Test func testGitHubFileFromRawURL() throws {
        let file = try #require(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml")!))
        #expect(file == GitHubFile(owner: "Riptide879", repo: "tideline", branch: "main", path: "manifest.yaml"))
        #expect(file.contentsURL.absoluteString == "https://api.github.com/repos/Riptide879/tideline/contents/manifest.yaml?ref=main")
        #expect(file.updateURL.absoluteString == "https://api.github.com/repos/Riptide879/tideline/contents/manifest.yaml")
        #expect(file.editURL.absoluteString == "https://github.com/Riptide879/tideline/edit/main/manifest.yaml")
        #expect(file.repository == "Riptide879/tideline")
    }

    @Test func testGitHubFileOtherSpellings() {
        #expect(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/a/b/refs/heads/dev/cfg/m.yaml")!) == GitHubFile(owner: "a", repo: "b", branch: "dev", path: "cfg/m.yaml"))
        #expect(GitHubFile(url: URL(string: "https://github.com/a/b/blob/main/manifest.yaml")!) == GitHubFile(owner: "a", repo: "b", branch: "main", path: "manifest.yaml"))
        #expect(GitHubFile(url: URL(string: "https://example.com/a/b/main/manifest.yaml")!) == nil)
        #expect(GitHubFile(url: URL(string: "https://raw.githubusercontent.com/a/b/main")!) == nil)
        #expect(GitHubFile(url: URL(fileURLWithPath: "/Users/me/manifest.yaml")) == nil)
    }

    @Test func testContentDecodingAndUpdateBody() throws {
        // GitHub wraps base64 with newlines.
        let encoded = Data("apps:\n  - name: Thaw\n".utf8).base64EncodedString()
        let wrapped = encoded.prefix(10) + "\n" + encoded.dropFirst(10)
        let json = #"{"sha":"abc123","encoding":"base64","content":"\#(wrapped)"}"#.replacingOccurrences(of: "\n", with: "\\n")
        let content = try JSONDecoder().decode(GitHubContent.self, from: Data(json.utf8))
        #expect(content.sha == "abc123")
        #expect(content.text == "apps:\n  - name: Thaw\n")

        let body = try GitHubContent.updateBody(text: "version: 1\n", sha: "abc123", branch: "main", message: "Edit")
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object["sha"] == "abc123")
        #expect(object["branch"] == "main")
        #expect(object["message"] == "Edit")
        #expect(object["content"].flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) } == "version: 1\n")
    }

    @Test func testEntryLines() throws {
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
        #expect(result.entryLines["apps/thaw"] == 2)
        #expect(result.entryLines["apps/itsycal"] == 5)
        #expect(result.entryLines["browsers/brave"] == 8)
    }

    @Test func testChangesSummary() throws {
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
        #expect(new.changes(from: old) == [
            "changes Thaw", "adds Rectangle", "removes Itsycal",
            "adds browser Brave", "removes browser Opera",
            "changes browser Safari", "changes settings",
        ])
        #expect(new.changes(from: new) == [])
    }

    @Test func testCredentialHosts() {
        #expect(GitHubHosts.mayCarryCredential(URL(string: "https://raw.githubusercontent.com/a/b/main/m.yaml")!))
        #expect(GitHubHosts.mayCarryCredential(URL(string: "https://API.GITHUB.COM/repos/a/b")!))
        // Never over plain http, never to release downloads, never to look-alikes.
        #expect(!(GitHubHosts.mayCarryCredential(URL(string: "http://api.github.com/repos/a/b")!)))
        #expect(!(GitHubHosts.mayCarryCredential(URL(string: "https://github.com/a/b/releases/download/v1/x.dmg")!)))
        #expect(!(GitHubHosts.mayCarryCredential(URL(string: "https://objects.githubusercontent.com/x")!)))
        #expect(!(GitHubHosts.mayCarryCredential(URL(string: "https://raw.githubusercontent.com.evil.test/a")!)))
        #expect(!(GitHubHosts.mayCarryCredential(URL(string: "https://evil.test/?u=https://api.github.com")!)))
    }

    @Test func testOwnerOfAGitHubURL() {
        #expect(GitHubHosts.owner(of: URL(string: "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml")!) == "Riptide879")
        #expect(GitHubHosts.owner(of: URL(string: "https://api.github.com/repos/thaw-app/Thaw/releases/latest")!) == "thaw-app")
        #expect(GitHubHosts.owner(of: URL(string: "https://api.github.com/user")!) == nil)
        #expect(GitHubHosts.owner(of: URL(string: "https://example.com/Riptide879/x")!) == nil)
    }

    @Test func testTagWithASlashIsOneSegment() {
        #expect(GitHubRelease.apiURL(repo: "a/b", tag: "release/1.0").absoluteString == "https://api.github.com/repos/a/b/releases/tags/release%2F1.0")
    }
}
