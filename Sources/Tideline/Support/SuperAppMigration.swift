import AppKit
import Security
import TidelineCore

/// Tideline was called SuperApp until October 2026, with its own bundle
/// identifier, link scheme and files. On a Mac that ran SuperApp, the first
/// Tideline launch carries everything over and retires SuperApp:
///
/// 1. `migrateData()`, before anything reads settings: copies SuperApp's
///    settings, moves its Application Support folder, and moves a saved
///    GitHub token to Tideline's Keychain item.
/// 2. `quitSuperApp()`, before the modules start: SuperApp still running
///    would hold the capture shortcut and double every trackpad-edge step.
/// 3. `retireSuperApp()`, once the browsers are known: rebuilds SuperApp's
///    launchers as Tideline's (they open superapp:// links, which nothing
///    answers once SuperApp is gone), and moves SuperApp to the Trash.
///
/// Privacy grants do not carry over: macOS ties them to the bundle
/// identifier, so Screen Recording and Accessibility are granted again.
enum SuperAppMigration {
    static let oldBundleID = "com.gregg.superapp"
    static let oldLauncherPrefix = "com.gregg.superapp.launcher."
    private static let oldKeychainService = "com.gregg.superapp.github"
    private static let doneKey = "migration.superapp.done"
    private static let pendingKey = "migration.superapp.pending"

    /// Not copied: Tideline needs its permissions granted afresh, so its
    /// first-run window should show again.
    private static let skippedKeys: Set<String> = ["app.onboarded"]

    /// Whether this Mac had SuperApp and the move to Tideline is still to finish.
    static var isPending: Bool { UserDefaults.standard.bool(forKey: pendingKey) }

    // MARK: 1. Data

    static func migrateData() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)

        let fm = FileManager.default
        let oldSupport = Paths.support.deletingLastPathComponent().appendingPathComponent("SuperApp", isDirectory: true)
        let oldDomain = defaults.persistentDomain(forName: oldBundleID)
        let hadSuperApp = oldDomain != nil || fm.fileExists(atPath: oldSupport.path)
            || !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: oldBundleID).isEmpty
        guard hadSuperApp else { return }
        defaults.set(true, forKey: pendingKey)

        for (key, value) in oldDomain ?? [:] where !skippedKeys.contains(key) && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        // A manifest source saved under the repository's old name.
        if let source = defaults.string(forKey: "apps.manifestSource"), source.contains("Riptide879/superapp") {
            defaults.set(source.replacingOccurrences(of: "Riptide879/superapp", with: "Riptide879/tideline"),
                         forKey: "apps.manifestSource")
        }

        // Cache, icons, Homebrew's catalog and the install log.
        if fm.fileExists(atPath: oldSupport.path), !fm.fileExists(atPath: Paths.support.path) {
            try? fm.moveItem(at: oldSupport, to: Paths.support)
        }
        // Caches hold nothing worth keeping; SuperApp's diagnostics go.
        let oldCaches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(oldBundleID)
        try? fm.removeItem(at: oldCaches)

        moveKeychainToken()
        Log.app.info("Carried SuperApp's settings and files over to Tideline")
    }

    /// Reading another app's Keychain item can ask for permission once, so
    /// it is only read when one exists.
    private static func moveKeychainToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: oldKeychainService,
            kSecAttrAccount as String: "token",
        ]
        var exists: CFTypeRef?
        guard SecItemCopyMatching(query.merging([kSecReturnAttributes as String: true]) { $1 } as CFDictionary, &exists) == errSecSuccess else { return }
        var data: CFTypeRef?
        if GitHubAuth.savedToken() == nil,
           SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &data) == errSecSuccess,
           let data = data as? Data, let token = String(data: data, encoding: .utf8) {
            try? GitHubAuth.save(token)
        }
        SecItemDelete(query as CFDictionary)
    }

    // MARK: 2. Quit

    @MainActor
    static func quitSuperApp() async {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: oldBundleID)
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        for _ in 0..<20 where running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    // MARK: 3. Retire

    /// Rebuilds SuperApp's launchers, trashes SuperApp, and says what it did.
    @MainActor
    static func retireSuperApp(browsers: BrowsersModule) async -> [String] {
        guard isPending else { return [] }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        var done: [String] = ["Your settings, app list cache and icons moved over."]

        let fm = FileManager.default
        var rebuilt: [String] = []
        for launcher in launchers(withPrefix: oldLauncherPrefix, folders: [browsers.settings.launcherFolder]) {
            let oldID = AppLocator.bundleIdentifier(of: launcher) ?? ""
            let browserID = String(oldID.dropFirst(oldLauncherPrefix.count))
            if let item = browsers.browsers.first(where: { $0.id == browserID }), item.isInstalled,
               await browsers.buildLauncher(for: item) {
                rebuilt.append(item.name)
            }
            // A launcher whose browser is gone, or that was built under another
            // name, would only open a dead link.
            if fm.fileExists(atPath: launcher.path), AppLocator.bundleIdentifier(of: launcher)?.hasPrefix(oldLauncherPrefix) == true {
                try? fm.trashItem(at: launcher, resultingItemURL: nil)
            }
        }
        if !rebuilt.isEmpty { done.append("Rebuilt the launchers for \(rebuilt.joined(separator: ", ")).") }

        var trashed = false
        for app in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: oldBundleID)
        where !Inventory.isEphemeralLocation(app.path) && fm.fileExists(atPath: app.path) {
            if (try? fm.trashItem(at: app, resultingItemURL: nil)) != nil { trashed = true }
        }
        if trashed { done.append("SuperApp is in the Trash.") }

        // SuperApp's privacy grants are useless now; clear them so the lists
        // in System Settings do not show a stale entry.
        _ = try? await ProcessRunner.run("/usr/bin/tccutil", ["reset", "All", oldBundleID], check: false)
        // `defaults delete` also removes the now-empty preferences file.
        UserDefaults.standard.removePersistentDomain(forName: oldBundleID)
        _ = try? await ProcessRunner.run("/usr/bin/defaults", ["delete", oldBundleID], check: false)
        // An emptied domain can leave its file behind; it holds nothing now.
        let plist = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preferences/\(oldBundleID).plist")
        if (NSDictionary(contentsOf: plist)?.count ?? 0) == 0 { try? fm.removeItem(at: plist) }
        return done
    }

    /// Launcher apps whose bundle identifier starts with `prefix`, in the
    /// given folders plus both Applications folders.
    static func launchers(withPrefix prefix: String, folders: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for folder in folders + AppLocator.applicationFolders where seen.insert(folder.standardizedFileURL.path).inserted {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" {
                if AppLocator.bundleIdentifier(of: item)?.hasPrefix(prefix) == true { result.append(item) }
            }
        }
        return result
    }
}
