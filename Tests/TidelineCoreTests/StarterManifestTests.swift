import Foundation
import Testing
@testable import TidelineCore

/// The manifest a new install starts from, and the defaults that keep App
/// Manager opt-in there without changing a Mac that had it on.
struct StarterManifestTests {
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let starterURL = repository.appendingPathComponent("Resources/starter-manifest.yaml")

    private var starter: String {
        get throws { try String(contentsOf: Self.starterURL, encoding: .utf8) }
    }

    @Test func testStarterListsBrowsersAndNoAppsOrRoutines() throws {
        let result = try Manifest.parse(starter)
        #expect(result.issues == [])
        #expect(result.manifest.apps.isEmpty)
        #expect(result.manifest.routines.isEmpty)
        #expect(result.manifest.browsers.map(\.name).prefix(3) == ["Safari", "Chrome", "Firefox"])
        #expect(result.manifest.browsers.allSatisfy { !$0.app.autoInstall })
    }

    @Test func testStarterIconsAreInTheRepository() throws {
        for browser in try Manifest.parse(starter).manifest.browsers {
            guard let icon = browser.icon else { continue }
            let file = Self.repository.appendingPathComponent(icon)
            #expect(FileManager.default.fileExists(atPath: file.path), "\(browser.name): \(icon)")
        }
    }

    @Test func testAddingAnAppToTheStarter() throws {
        let draft = EntryDraft(name: "Rectangle", bundleIDs: ["com.knollsoft.Rectangle"], teamID: nil,
                               sources: [.brew(cask: "rectangle")])
        let (text, _) = try ManifestWriter.adding(draft, to: try starter)
        let result = try Manifest.parse(text)
        #expect(result.manifest.apps.map(\.name) == ["Rectangle"])
        #expect(result.manifest.browsers == (try Manifest.parse(starter)).manifest.browsers)
    }

    @Test func testSavingRoutinesToTheStarter() throws {
        let routine = Routine(name: "Start Work", quit: [], open: ["Slack"], hide: [])
        let text = try ManifestWriter.replacingRoutines([routine], in: try starter)
        #expect(try Manifest.parse(text).manifest.routines == [routine])
        #expect(text.contains("# Routines are easiest to make"), "the comment leading into the section stays")
    }

    // MARK: PersonalManifest

    @Test func testPersonalManifestIsMadeOnceWithItsIcons() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("personal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("config/tideline/manifest.yaml")
        let icons = Self.repository.appendingPathComponent("icons", isDirectory: true)

        #expect(try PersonalManifest.createIfMissing(at: destination, starter: Self.starterURL, icons: icons))
        #expect(try String(contentsOf: destination, encoding: .utf8) == starter)
        let copied = destination.deletingLastPathComponent().appendingPathComponent("icons/safari.icns")
        #expect(FileManager.default.fileExists(atPath: copied.path))

        // Never over a manifest someone has edited.
        try Data("version: 1\n".utf8).write(to: destination)
        #expect(try !PersonalManifest.createIfMissing(at: destination, starter: Self.starterURL, icons: icons))
        #expect(try String(contentsOf: destination, encoding: .utf8) == "version: 1\n")
    }

    @Test func testPersonalManifestPath() {
        #expect(PersonalManifest.isPersonal(ManifestLocation.parse(PersonalManifest.path)!))
        #expect(!PersonalManifest.isPersonal(URL(string: OptInDefaults.earlierManifestSource)!))
        #expect(!PersonalManifest.isPersonal(URL(fileURLWithPath: "/tmp/manifest.yaml")))
    }

    // MARK: OptInDefaults

    /// What is saved, leaving out registered values, which every
    /// UserDefaults in the process shares.
    private func saved(_ key: String, in domain: String) -> Any? {
        UserDefaults.standard.persistentDomain(forName: domain)?[key]
    }

    private func withDefaults(_ body: (UserDefaults, String) throws -> Void) rethrows {
        let domain = "tideline-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(defaults, domain)
    }

    @Test func testNewInstallKeepsTheOptInDefaults() {
        withDefaults { defaults, domain in
            OptInDefaults.settle(defaults, domain: domain, ranBefore: false)
            #expect(saved(OptInDefaults.appManagerKey, in: domain) == nil)
            #expect(saved(OptInDefaults.autoInstallKey, in: domain) == nil)
            #expect(saved(OptInDefaults.manifestSourceKey, in: domain) == nil)
        }
    }

    @Test func testAMacThatRanBeforeKeepsWhatItHad() {
        withDefaults { defaults, domain in
            defaults.set(false, forKey: OptInDefaults.autoInstallKey)

            OptInDefaults.settle(defaults, domain: domain, ranBefore: true)
            #expect(saved(OptInDefaults.appManagerKey, in: domain) as? Bool == true)
            #expect(saved(OptInDefaults.autoInstallKey, in: domain) as? Bool == false, "a choice already made stays")
            #expect(saved(OptInDefaults.manifestSourceKey, in: domain) as? String == OptInDefaults.earlierManifestSource)
        }
    }

    @Test func testSettlesOnlyOnce() {
        withDefaults { defaults, domain in
            OptInDefaults.settle(defaults, domain: domain, ranBefore: false)
            OptInDefaults.settle(defaults, domain: domain, ranBefore: true)
            #expect(saved(OptInDefaults.appManagerKey, in: domain) == nil)
        }
    }
}
