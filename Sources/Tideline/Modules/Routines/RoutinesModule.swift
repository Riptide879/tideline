import AppKit
import Combine
import TidelineCore

/// Runs routines (Start Work, Stop Work, …) and saves edits to them.
///
/// Routines live in the manifest, so editing one here is a commit, and both
/// Macs get it on their next sync. A routine runs from the menu, the quick
/// switcher, or a `tideline://routine/<id>` link, which is how an Apple
/// Shortcut, a Focus automation or a desktop button runs one.
@MainActor
final class RoutinesModule: ObservableObject {
    @Published private(set) var running: String?
    @Published var lastReport: String?

    private let apps: AppsModule
    private let browsers: BrowsersModule
    private let git: GitAccountsModule
    private var manifestChanges: AnyCancellable?

    init(apps: AppsModule, browsers: BrowsersModule, git: GitAccountsModule) {
        self.apps = apps
        self.browsers = browsers
        self.git = git
        // Routines come from the manifest, so a sync or an edit changes them.
        manifestChanges = apps.store.$manifest.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var routines: [Routine] { apps.store.manifest?.routines ?? [] }

    func routine(id: String) -> Routine? {
        let key = id.lowercased()
        return routines.first { $0.id == key || Manifest.slug($0.name) == key }
    }

    // MARK: Running

    @discardableResult
    func run(_ routine: Routine) async -> String {
        guard running == nil else { return "Another routine is running." }
        running = routine.id
        defer { running = nil }

        var done: [String: Int] = [:]
        var missing: [String] = []
        for (name, action) in routine.steps {
            guard let url = AppFinder.url(for: name) else {
                missing.append(name)
                continue
            }
            let bundleID = AppLocator.bundleIdentifier(of: url)
            let runningCopies = bundleID.map { NSRunningApplication.runningApplications(withBundleIdentifier: $0) } ?? []
            switch action {
            case .quit, .hide:
                // Nothing to report for an app that is not running.
                guard !runningCopies.isEmpty else { continue }
                runningCopies.forEach { action == .quit ? $0.terminate() : $0.hide() }
            case .open:
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            case .openHidden:
                if !runningCopies.isEmpty {
                    runningCopies.forEach { $0.hide() }
                } else {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    configuration.hides = true
                    if let launched = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) {
                        hideAgainSoon(launched)
                    }
                }
            }
            done[action.title, default: 0] += 1
        }

        var parts = Routine.Action.allCases.compactMap { action in done[action.title].map { "\(action.title.lowercased()) \($0)" } }
        if let browserID = routine.browser {
            browsers.refresh()
            if let item = browsers.item(matching: browserID) {
                await browsers.makeDefault(item)
                parts.append("browser \(item.name)")
            } else {
                missing.append("browser \(browserID)")
            }
        }
        if let login = routine.github {
            await git.refresh()
            parts.append(await git.switchTo(login) ? "GitHub \(login)" : "GitHub switch to \(login) failed")
        }
        if let shortcut = routine.shortcut {
            let result = try? await ProcessRunner.run("/usr/bin/shortcuts", ["run", shortcut], check: false)
            parts.append(result?.succeeded == true ? "ran “\(shortcut)”" : "shortcut “\(shortcut)” failed")
        }

        var report = "\(routine.name): " + (parts.isEmpty ? "nothing to do" : parts.joined(separator: ", "))
        if !missing.isEmpty { report += ". Not on this Mac: \(missing.joined(separator: ", "))" }
        lastReport = report
        Log.app.info("Routine \(report, privacy: .public)")
        return report
    }

    /// Some apps (Electron ones especially) show a window a moment after
    /// launching, ignoring "launch hidden"; hide them again once they do.
    private func hideAgainSoon(_ app: NSRunningApplication) {
        for delay in [1.0, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if !app.isHidden && !app.isTerminated { app.hide() }
            }
        }
    }

    /// The names `shortcuts list` prints: the Apple Shortcuts a routine can run.
    static func appleShortcuts() async -> [String] {
        guard let result = try? await ProcessRunner.run("/usr/bin/shortcuts", ["list"], check: false), result.succeeded else { return [] }
        return result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Saving

    /// Rewrites the manifest's routines section: a commit, for a manifest on GitHub.
    func save(_ routines: [Routine]) async throws {
        let names = routines.map(\.name).joined(separator: ", ")
        try await apps.editManifest("Update routines" + (names.isEmpty ? "" : ": \(names)")) {
            try ManifestWriter.replacingRoutines(routines, in: $0)
        }
    }
}

/// Finds an installed app by the name a person would use, as Shortcuts shows
/// it, or by bundle identifier.
enum AppFinder {
    struct InstalledApp: Identifiable, Hashable {
        let name: String
        let url: URL
        let bundleID: String?
        var id: String { url.path }
    }

    static let folders: [URL] = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
    ].map { URL(fileURLWithPath: $0, isDirectory: true) } + [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
    ]

    private static var cache: (apps: [InstalledApp], read: Date)?

    /// Every app in the usual folders, by Finder name, cached for a minute.
    static func installedApps() -> [InstalledApp] {
        if let cache, Date().timeIntervalSince(cache.read) < 60 { return cache.apps }
        var seen = Set<String>()
        var apps: [InstalledApp] = []
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" && !item.lastPathComponent.hasPrefix(".") {
                let bundleID = AppLocator.bundleIdentifier(of: item)
                // Safari appears in /Applications and in its cryptex; list it once.
                guard seen.insert(bundleID ?? item.path).inserted else { continue }
                apps.append(InstalledApp(name: item.deletingPathExtension().lastPathComponent, url: item, bundleID: bundleID))
            }
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cache = (apps, Date())
        return apps
    }

    /// `name` as Finder shows it ("Notion Calendar"), as the app calls itself
    /// ("Chrome"), its first word before a dot ("Zoom" for zoom.us), or a
    /// bundle identifier.
    static func url(for name: String) -> URL? {
        if name.contains("."), !name.contains(" "),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) {
            return url
        }
        let wanted = normalize(name)
        let apps = installedApps()
        if let exact = apps.first(where: { names(of: $0).contains(wanted) }) { return exact.url }
        return apps.first { normalize(String($0.name.split(separator: ".").first ?? "")) == wanted }?.url
    }

    private static func names(of app: InstalledApp) -> Set<String> {
        let info = AppLocator.info(of: app.url) ?? [:]
        return Set([app.name, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String]
            .compactMap { $0 }.map(normalize))
    }

    /// Case-insensitive, without the invisible marks some apps put in their
    /// names (WhatsApp's display name starts with a left-to-right mark).
    static func normalize(_ name: String) -> String {
        String(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .format })
            .trimmingCharacters(in: .whitespaces).lowercased()
    }
}
