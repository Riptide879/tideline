import AppKit

/// Carries settings over from the standalone Glimpse and EdgeSlide apps, once,
/// and offers to quit those apps: left running they would fight Tideline for
/// the capture hotkey and double every trackpad-edge step.
enum LegacyImport {
    static let glimpseID = "com.gregg.glimpse"
    static let edgeSlideID = "local.edgeslide"
    private static let doneKey = "legacyImport.done"

    /// Glimpse stored its keys unprefixed; map them onto `capture.*`.
    private static let glimpseKeys: [String: String] = [
        "captureHotKey": CapturePreferences.Key.hotKey,
        "saveDirectoryBookmark": CapturePreferences.Key.saveDirectory,
        "imageFormat": CapturePreferences.Key.imageFormat,
        "jpegQuality": CapturePreferences.Key.jpegQuality,
        "autoSaveEveryCapture": CapturePreferences.Key.autoSave,
        "copyToClipboardOnSave": CapturePreferences.Key.copyOnSave,
        "showMagnifier": CapturePreferences.Key.showMagnifier,
        "lastTool": CapturePreferences.Key.lastTool,
        "lastStyle": CapturePreferences.Key.lastStyle,
    ]

    static func importSettingsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        if let glimpse = defaults.persistentDomain(forName: glimpseID) {
            for (old, new) in glimpseKeys {
                if let value = glimpse[old], defaults.object(forKey: new) == nil { defaults.set(value, forKey: new) }
            }
            Log.app.info("Imported Glimpse settings")
        }
        // EdgeSlide's keys map one-to-one onto `gestures.<key>`. Only its own
        // settings: its domain also holds AppKit's bookkeeping, such as where
        // its menu-bar item sat.
        if let edgeSlide = defaults.persistentDomain(forName: edgeSlideID) {
            for new in GestureSettings.Key.all {
                let old = String(new.dropFirst("gestures.".count))
                if let value = edgeSlide[old], defaults.object(forKey: new) == nil { defaults.set(value, forKey: new) }
            }
            Log.app.info("Imported EdgeSlide settings")
        }
    }

    static var runningStandaloneApps: [NSRunningApplication] {
        [glimpseID, edgeSlideID].flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    }

    /// Asks once per launch while either standalone app is running. Launching
    /// with `-legacyImport.offer NO` skips the question (for test runs).
    /// Returns true when the user chose to quit them.
    @MainActor
    @discardableResult
    static func offerToQuitStandaloneApps() -> Bool {
        let running = runningStandaloneApps
        let defaults = UserDefaults.standard
        let offer = defaults.object(forKey: "legacyImport.offer") == nil || defaults.bool(forKey: "legacyImport.offer")
        guard !running.isEmpty, offer else { return false }
        let names = running.compactMap(\.localizedName).joined(separator: " and ")

        let alert = NSAlert()
        alert.messageText = "\(names) \(running.count == 1 ? "is" : "are") now part of Tideline"
        alert.informativeText = """
            Running both means two apps claim the capture shortcut and every trackpad-edge \
            step happens twice. Quit the standalone \(running.count == 1 ? "app" : "apps")? \
            Your settings have been copied over.

            To stop \(running.count == 1 ? "it" : "them") coming back at login, remove \
            \(running.count == 1 ? "it" : "them") under System Settings > General > Login Items.
            """
        alert.addButton(withTitle: "Quit \(running.count == 1 ? names : "Both")")
        alert.addButton(withTitle: "Keep Running")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        running.forEach { $0.terminate() }
        return true
    }
}
