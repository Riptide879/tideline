import AppKit
import ServiceManagement

/// Removes Tideline and everything it put on the Mac.
///
/// Dragging Tideline.app to the Trash is not enough: it leaves the launcher
/// apps in /Applications (which would open links nothing answers), the login
/// item, a GitHub token in the Keychain, settings and caches, entries in the
/// privacy lists, and, if Trackpad Edges ever adjusted the keyboard
/// backlight, the keyboard switched off auto-brightness.
///
/// What it does not touch: apps installed from the manifest, the default
/// browser, the manifest on GitHub, and Homebrew. Those are yours.
enum Uninstaller {
    private static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.gregg.tideline" }
    private static var caches: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(bundleID)
    }

    static func launchers(in launcherFolder: URL) -> [URL] {
        SuperAppMigration.launchers(withPrefix: LauncherBuilder.bundlePrefix, folders: [launcherFolder])
            + SuperAppMigration.launchers(withPrefix: LauncherBuilder.superAppPrefix, folders: [launcherFolder])
    }

    /// What uninstalling will remove on this Mac, in plain words.
    static func plan(launcherFolder: URL) -> [String] {
        var items: [String] = []
        let launchers = launchers(in: launcherFolder)
        if !launchers.isEmpty {
            items.append("\(launchers.count) launcher app\(launchers.count == 1 ? "" : "s"): "
                + launchers.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: ", "))
        }
        if SMAppService.mainApp.status == .enabled { items.append("Opening Tideline at login") }
        if GitHubAuth.savedToken() != nil { items.append("The GitHub token saved in Tideline (Keychain)") }
        if let kept = ClaudeAccountsModule.keptAccount() {
            items.append("Your \(kept.title) Claude account's app files and Claude Code login, kept while not in use. Switch to it first to keep using it on this Mac")
        }
        if GestureSettings.shared.keyboardAutoBrightnessDisabled {
            items.append("Keyboard auto-brightness, which Trackpad Edges switched off, is switched back on")
        }
        if FileManager.default.fileExists(atPath: Paths.support.path) {
            items.append("Settings data, the app list cache and icons (~/Library/Application Support/Tideline)")
        }
        items.append("Tideline's settings and caches")
        items.append("Tideline's Screen Recording and Accessibility permissions")
        items.append("Tideline itself (\(Bundle.main.bundleURL.path))")
        return items
    }

    /// Everything removable goes to the Trash, so a change of mind is a
    /// drag back out. Returns what could not be done; Tideline quits after.
    @MainActor
    static func run(gestures: GesturesModule, launcherFolder: URL) -> [String] {
        var problems: [String] = []
        let fm = FileManager.default

        if GestureSettings.shared.keyboardAutoBrightnessDisabled {
            KeyboardBacklight.restoreAutoBrightness()
        }
        gestures.stop()

        if SMAppService.mainApp.status == .enabled {
            do { try SMAppService.mainApp.unregister() } catch { problems.append("Login item: \(error.localizedDescription)") }
        }
        for launcher in launchers(in: launcherFolder) {
            do { try fm.trashItem(at: launcher, resultingItemURL: nil) } catch { problems.append("\(launcher.lastPathComponent): \(error.localizedDescription)") }
        }
        GitHubAuth.deleteToken()
        ClaudeAccountsModule.forgetStoredLogins()
        for folder in [Paths.support, caches] where fm.fileExists(atPath: folder.path) {
            do { try fm.trashItem(at: folder, resultingItemURL: nil) } catch { problems.append("\(folder.path): \(error.localizedDescription)") }
        }
        do { try fm.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil) } catch {
            problems.append("Tideline.app: \(error.localizedDescription)")
        }

        // Settings and permissions are cleared a moment after Tideline quits:
        // a running app writes its settings back on the way out.
        let cleanup = Process()
        cleanup.executableURL = URL(fileURLWithPath: "/bin/sh")
        cleanup.arguments = ["-c", "sleep 2; /usr/bin/defaults delete \"$0\" 2>/dev/null; /usr/bin/tccutil reset All \"$0\" >/dev/null 2>&1", bundleID]
        do { try cleanup.run() } catch { problems.append("Settings and permissions: \(error.localizedDescription)") }

        Log.app.info("Uninstalled Tideline\(problems.isEmpty ? "" : " with problems: \(problems.joined(separator: "; "))", privacy: .public)")
        return problems
    }
}
