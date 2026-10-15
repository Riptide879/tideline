import AppKit
import ApplicationServices

/// Reads and changes the default web browser, confirming the system dialog.
///
/// This is `set-default-browser.applescript` done natively. That script needed
/// the `defaultbrowser` Homebrew formula to make the change and System Events
/// to press the button; both steps now happen in-process, so the only grant
/// involved is SuperApp's own Accessibility permission, which Trackpad Edges
/// already needs.
enum DefaultBrowser {
    enum Outcome: Equatable {
        case alreadyDefault
        /// The dialog was found and "Use …" pressed.
        case confirmed
        /// The change was requested but nobody pressed the button: SuperApp is
        /// not trusted for Accessibility, so the user has to click it.
        case needsManualConfirmation
        /// The request went through, but no dialog appeared and the default did
        /// not change within the timeout.
        case notConfirmed
    }

    /// Owns the "Do you want to change your default web browser?" dialog.
    private static let dialogAgent = "com.apple.coreservices.uiagent"
    private static let timeout: TimeInterval = 5
    private static let pollInterval: UInt64 = 250_000_000

    static var currentBundleID: String? {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else {
            return nil
        }
        return AppLocator.bundleIdentifier(of: url)
    }

    static func isDefault(_ bundleID: String) -> Bool {
        currentBundleID?.caseInsensitiveCompare(bundleID) == .orderedSame
    }

    /// Every installed app that can open web links, which is what macOS offers
    /// in its own default-browser picker.
    static func installedHandlers() -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
    }

    static func set(_ bundleID: String) async -> Outcome {
        if isDefault(bundleID) { return .alreadyDefault }

        // The same two calls the `defaultbrowser` CLI makes. They are
        // deprecated in favour of NSWorkspace's async API, but these are the
        // calls whose confirmation dialog the old script was proven against.
        _ = LSSetDefaultHandlerForURLScheme("http" as CFString, bundleID as CFString)
        _ = LSSetDefaultHandlerForURLScheme("https" as CFString, bundleID as CFString)
        Log.browsers.info("Requested default browser \(bundleID, privacy: .public)")

        guard AXIsProcessTrusted() else { return .needsManualConfirmation }

        // The button reads `Use "Brave Browser"`. Matching the name as well as
        // the verb keeps this from pressing some other app's "Use …" button.
        let appName = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
        let attempts = Int(timeout * 1_000_000_000 / Double(pollInterval))
        // Launch Services may already report the new browser while the
        // confirmation dialog is still appearing; returning then would leave
        // the dialog unpressed. Only a change that holds with no dialog in
        // sight for a few polls counts as made without asking.
        var quietPolls = 0
        for attempt in 0..<attempts {
            // Scanning every app is the fallback, so only do it once a second.
            if pressUseButton(naming: appName, scanAllApps: attempt % 4 == 3) { return .confirmed }
            quietPolls = isDefault(bundleID) ? quietPolls + 1 : 0
            if quietPolls >= 4 { return .confirmed }
            try? await Task.sleep(nanoseconds: pollInterval)
        }
        return isDefault(bundleID) ? .confirmed : .notConfirmed
    }

    // MARK: - Confirmation dialog

    /// Presses the "Use …" button in the dialog agent's windows. With
    /// `scanAllApps`, also looks through every running app, in case the dialog
    /// has moved to a different process on this macOS version; that pass only
    /// looks at the top of each window, as the old script did.
    private static func pressUseButton(naming appName: String?, scanAllApps: Bool) -> Bool {
        let agents = NSRunningApplication.runningApplications(withBundleIdentifier: dialogAgent)
        for app in agents where press(in: app.processIdentifier, naming: appName, maxDepth: 4) { return true }
        guard scanAllApps else { return false }

        let others = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier != dialogAgent && $0.processIdentifier != getpid()
        }
        for app in others where press(in: app.processIdentifier, naming: appName, maxDepth: 1) { return true }
        return false
    }

    private static func press(in pid: pid_t, naming appName: String?, maxDepth: Int) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        // A busy app must not stall the poll.
        AXUIElementSetMessagingTimeout(app, 0.25)
        for window in elements(app, kAXWindowsAttribute) {
            if let button = findUseButton(in: window, naming: appName, depth: 0, maxDepth: maxDepth) {
                return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    private static func findUseButton(in element: AXUIElement, naming appName: String?,
                                      depth: Int, maxDepth: Int) -> AXUIElement? {
        guard depth <= maxDepth else { return nil }
        for child in elements(element, kAXChildrenAttribute) {
            if string(child, kAXRoleAttribute) == kAXButtonRole as String,
               let title = string(child, kAXTitleAttribute), title.hasPrefix("Use "),
               appName.map({ title.localizedCaseInsensitiveContains($0) }) ?? true {
                return child
            }
            if let found = findUseButton(in: child, naming: appName, depth: depth + 1, maxDepth: maxDepth) {
                return found
            }
        }
        return nil
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
