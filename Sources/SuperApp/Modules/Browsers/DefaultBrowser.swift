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
        /// The diagnostic asked for a switch and pressed "Keep …" instead.
        case kept
        /// The change was requested but nobody pressed the button: SuperApp is
        /// not trusted for Accessibility, so the user has to click it.
        case needsManualConfirmation
        /// The change was declined, or no button could be found. When it was
        /// the button, the dialog's structure is written to `diagnosticsFile`.
        case notConfirmed
        /// macOS is still waiting for an answer to its dialog.
        case awaitingConfirmation
    }

    /// Which of the dialog's two buttons to press.
    enum Answer {
        /// `Use "Safari"`: make the change.
        case use
        /// `Keep "Google Chrome"`: decline it. Only the diagnostic uses this,
        /// to exercise the button search without changing anything.
        case keep

        var verb: String { self == .use ? "Use" : "Keep" }
    }

    /// Owns the "Do you want to change your default web browser?" dialog.
    private static let dialogAgent = "com.apple.coreservices.uiagent"
    private static let dialogAgentName = "CoreServicesUIAgent"
    private static let timeout: TimeInterval = 5
    private static let pollInterval: UInt64 = 250_000_000

    /// What the dialog looked like the last time no button matched.
    static let diagnosticsFile = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.gregg.superapp", isDirectory: true)
        .appendingPathComponent("browser-dialog.txt")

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

    static func set(_ bundleID: String, answer: Answer = .use) async -> Outcome {
        let outcome = await request(bundleID, answer: answer)
        // The Keep test must never leave a change behind. If macOS made the
        // switch without asking, put the previous browser back.
        if answer == .keep, outcome == .confirmed, let previous = previousDefault,
           let previousURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: previous) {
            Log.browsers.error("macOS switched without asking during the Keep test; restoring \(previous, privacy: .public)")
            try? await NSWorkspace.shared.setDefaultApplication(at: previousURL, toOpenURLsWithScheme: "http")
        }
        return outcome
    }

    private static var previousDefault: String?

    private static func request(_ bundleID: String, answer: Answer) async -> Outcome {
        if isDefault(bundleID) { return .alreadyDefault }
        previousDefault = currentBundleID
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return .notConfirmed }

        // The buttons name the browsers: `Use "Safari"` and `Keep "Chrome"`.
        let wanted = names(for: answer == .use ? bundleID : currentBundleID)

        // A confirmation already waiting (from an earlier request that went
        // unanswered) is answered rather than stacked on. Its "Use" button
        // is only pressed if it names this browser; "Keep" is always safe.
        let pending = dialogWindowsExist()
        var decision: Decision?
        if pending {
            Log.browsers.info("A confirmation is already waiting; answering it instead of asking again")
        } else {
            lastRequest = Date()
            // macOS presents the confirmation for the app in front. SuperApp
            // lives in the menu bar and is never in front on its own (the old
            // applets were, by being launched), so it steps forward to ask.
            await MainActor.run { NSApp.activate(ignoringOtherApps: true) }

            // Apple's call for this since macOS 12, and the one Chrome uses. It
            // returns once the question is answered, so the result is known
            // rather than inferred from polling.
            let started = Decision()
            Task.detached {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "http")
                    started.set(true)
                } catch {
                    Log.browsers.info("Default browser change not made: \(error.localizedDescription, privacy: .public)")
                    started.set(false)
                }
            }
            decision = started
            Log.browsers.info("Requested default browser \(bundleID, privacy: .public)")
        }

        guard AXIsProcessTrusted() else {
            // Nobody can press the button for you; wait a while for you to.
            guard let decision else { return .awaitingConfirmation }
            return await decision.wait(seconds: 60) == true ? finish(bundleID, appURL) : .needsManualConfirmation
        }

        let attempts = Int(timeout * 1_000_000_000 / Double(pollInterval))
        var seen: [DialogButton] = []
        for attempt in 0..<attempts {
            if let answered = decision?.result {
                // Answered without SuperApp pressing anything: auto-approved,
                // or clicked by you.
                if answered { return answer == .use ? finish(bundleID, appURL) : .confirmed }
                return answer == .keep ? .kept : .notConfirmed
            }
            // Scanning every app is the fallback, so only do it once a second.
            let buttons = dialogButtons(scanAllApps: attempt % 4 == 3)
            if !buttons.isEmpty { seen = buttons }
            let verbOnly = !pending || answer == .keep
            if let button = choose(buttons, verb: answer.verb, names: wanted, allowVerbOnly: verbOnly) {
                let pressed = AXUIElementPerformAction(button.element, kAXPressAction as CFString) == .success
                Log.browsers.info("Pressed \(button.label, privacy: .public): \(pressed)")
                if pressed {
                    if answer == .keep { return .kept }
                    if let decision {
                        return await decision.wait(seconds: 5) == true ? finish(bundleID, appURL) : .notConfirmed
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    return isDefault(bundleID) ? .confirmed : .notConfirmed
                }
            }
            try? await Task.sleep(nanoseconds: pollInterval)
        }
        writeDiagnostics(wanted: "\(answer.verb) \(wanted.first ?? "?")", seen: seen)
        guard let decision else { return .awaitingConfirmation }
        // The dialog may still be answered by hand; give that a little time.
        switch await decision.wait(seconds: 25) {
        case true?: return answer == .use ? finish(bundleID, appURL) : .confirmed
        case false?: return answer == .keep ? .kept : .notConfirmed
        case nil: return .awaitingConfirmation
        }
    }

    /// When SuperApp last asked, so a second request does not stack a dialog.
    private static var lastRequest: Date?

    private static func dialogWindowsExist() -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowOwnerName as String] as? String == dialogAgentName }
    }

    /// Setting the http handler normally moves https with it; if it did not,
    /// set that too (no second question: the browser is already approved).
    private static func finish(_ bundleID: String, _ appURL: URL) -> Outcome {
        if !isDefault(bundleID) {
            NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: "https") { _ in }
        }
        return .confirmed
    }

    /// The answer to the confirmation, set from the request's task and read
    /// by the polling loop.
    private final class Decision: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool?

        var result: Bool? { lock.withLock { value } }
        func set(_ answered: Bool) { lock.withLock { value = answered } }

        func wait(seconds: Double) async -> Bool? {
            let deadline = Date().addingTimeInterval(seconds)
            while result == nil, Date() < deadline {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            return result
        }
    }

    /// Every name the dialog might call an app by. It does not use the file
    /// name: Google Chrome.app appears as "Chrome", its short bundle name.
    private static func names(for bundleID: String?) -> [String] {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return [] }
        let info = AppLocator.info(of: url) ?? [:]
        var names = [info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String,
                     FileManager.default.displayName(atPath: url.path)]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
            .filter { !$0.isEmpty }
        names = names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        return names
    }

    // MARK: - Finding the dialog's buttons

    struct DialogButton {
        let element: AXUIElement
        /// What the button says, from whichever attribute carries it.
        let label: String
        /// In the system's own browser dialog, rather than some other app.
        let inSystemDialog: Bool

        /// `Use "Safari"`, `Use “Safari”`, `use safari`: the verb first.
        func starts(with verb: String) -> Bool {
            let text = label.lowercased()
            return text.hasPrefix(verb.lowercased() + " ") || text == verb.lowercased()
        }

        /// The verb, then one of the browser's names somewhere after it.
        func matches(verb: String, names: [String]) -> Bool {
            starts(with: verb) && names.contains { label.localizedCaseInsensitiveContains($0) }
        }
    }

    /// The button to press: one naming the browser, or, in the system's own
    /// dialog (which has exactly one Use and one Keep button), the only one
    /// with the verb when the name is spelled some other way. Elsewhere the
    /// name must match, so another app's "Use …" button is never pressed.
    static func choose(_ buttons: [DialogButton], verb: String, names: [String], allowVerbOnly: Bool) -> DialogButton? {
        if let named = buttons.first(where: { $0.matches(verb: verb, names: names) }) { return named }
        guard allowVerbOnly else { return nil }
        let candidates = buttons.filter { $0.inSystemDialog && $0.starts(with: verb) }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Buttons in the dialog agent's windows. The agent is found both by
    /// bundle ID and by owning an on-screen window, and each window is
    /// searched deeply: on recent macOS the dialog's buttons sit several
    /// groups down. With `scanAllApps`, also searches every app's dialogs,
    /// in case the dialog has moved to another process.
    private static func dialogButtons(scanAllApps: Bool) -> [DialogButton] {
        var buttons: [DialogButton] = []
        for pid in agentPIDs() {
            buttons += collectButtons(in: pid, maxDepth: 10, dialogsOnly: false, systemDialog: true)
        }
        guard buttons.isEmpty, scanAllApps else { return buttons }
        let agents = Set(agentPIDs())
        for app in NSWorkspace.shared.runningApplications where !agents.contains(app.processIdentifier)
            && app.processIdentifier != getpid() {
            buttons += collectButtons(in: app.processIdentifier, maxDepth: 6, dialogsOnly: true, systemDialog: false)
        }
        return buttons
    }

    private static func agentPIDs() -> [pid_t] {
        var pids = NSRunningApplication.runningApplications(withBundleIdentifier: dialogAgent).map(\.processIdentifier)
        // Owner names and PIDs of on-screen windows need no permission.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerName as String] as? String == dialogAgentName {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t, !pids.contains(pid) { pids.append(pid) }
        }
        return pids
    }

    private static func collectButtons(in pid: pid_t, maxDepth: Int, dialogsOnly: Bool, systemDialog: Bool) -> [DialogButton] {
        let app = AXUIElementCreateApplication(pid)
        // A busy app must not stall the poll.
        AXUIElementSetMessagingTimeout(app, 0.25)
        var buttons: [DialogButton] = []
        var windows = windows(of: app)
        // On macOS 27 the agent lists no windows at all, so for the agent the
        // dialog is also found by where it is on screen.
        if !dialogsOnly {
            for window in windowsOnScreen(ownedBy: pid) where !windows.contains(where: { CFEqual($0, window) }) {
                windows.append(window)
            }
        }
        for window in windows {
            if dialogsOnly {
                let subrole = string(window, kAXSubroleAttribute) ?? ""
                guard subrole == kAXDialogSubrole as String || subrole == kAXSystemDialogSubrole as String else { continue }
            }
            visit(window, depth: 0, maxDepth: maxDepth) { element, role in
                guard role == kAXButtonRole as String, let label = label(of: element) else { return }
                buttons.append(DialogButton(element: element, label: label, inSystemDialog: systemDialog))
            }
        }
        return buttons
    }

    /// The windows the app lists (as windows, as its focused window, or among
    /// its children). Only real windows count: on macOS 27 the dialog agent
    /// answers "windows" with the application object itself.
    private static func windows(of app: AXUIElement) -> [AXUIElement] {
        var candidates = elements(app, kAXWindowsAttribute) + elements(app, kAXChildrenAttribute)
        if let focused = element(app, kAXFocusedWindowAttribute) { candidates.append(focused) }
        var result: [AXUIElement] = []
        for candidate in candidates where isWindow(candidate) && !result.contains(where: { CFEqual($0, candidate) }) {
            result.append(candidate)
        }
        return result
    }

    private static func isWindow(_ element: AXUIElement) -> Bool {
        let role = string(element, kAXRoleAttribute)
        return role == kAXWindowRole as String || role == kAXSheetRole as String
    }

    /// Finds `pid`'s on-screen windows by position: the window server says
    /// where they are (owner and bounds need no permission), and asking
    /// Accessibility what is at a point inside one leads back to its window.
    /// Points near the bottom are tried too, where an alert's buttons sit.
    private static func windowsOnScreen(ownedBy pid: pid_t) -> [AXUIElement] {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [AXUIElement] = []
        for info in infos where info[kCGWindowOwnerPID as String] as? pid_t == pid {
            guard let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary), bounds.width > 20, bounds.height > 20
            else { continue }
            let points = [
                CGPoint(x: bounds.midX, y: bounds.midY),
                CGPoint(x: bounds.midX, y: bounds.maxY - 30),
                CGPoint(x: bounds.midX, y: bounds.maxY - 75),
                CGPoint(x: bounds.midX, y: bounds.minY + 40),
            ]
            for point in points {
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
                      let hit else { continue }
                // Something else may be on top of the dialog; only its own elements count.
                var hitPID: pid_t = 0
                guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == pid,
                      let window = enclosingWindow(of: hit), !result.contains(where: { CFEqual($0, window) }) else { continue }
                result.append(window)
            }
        }
        return result
    }

    private static func enclosingWindow(of start: AXUIElement) -> AXUIElement? {
        if let window = element(start, kAXWindowAttribute), isWindow(window) { return window }
        var current = start
        for _ in 0..<20 {
            if isWindow(current) { return current }
            guard let parent = element(current, kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    /// Walks the tree below `element`, visiting each element once: some
    /// trees loop back on themselves (the dialog agent's application object
    /// lists itself as its own child), so a seen-set, not only the depth
    /// limit, keeps this finite.
    private static func visit(_ element: AXUIElement, depth: Int, maxDepth: Int,
                              _ body: (AXUIElement, String?) -> Void) {
        var seen: [AXUIElement] = []
        visit(element, depth: depth, maxDepth: maxDepth, seen: &seen, body)
    }

    private static func visit(_ element: AXUIElement, depth: Int, maxDepth: Int, seen: inout [AXUIElement],
                              _ body: (AXUIElement, String?) -> Void) {
        guard !seen.contains(where: { CFEqual($0, element) }), seen.count < 2000 else { return }
        seen.append(element)
        let role = string(element, kAXRoleAttribute)
        body(element, role)
        // Menus are never where a dialog's buttons are.
        guard depth < maxDepth, role != kAXMenuBarRole as String, role != kAXApplicationRole as String || depth == 0 else { return }
        for child in elements(element, kAXChildrenAttribute) {
            visit(child, depth: depth + 1, maxDepth: maxDepth, seen: &seen, body)
        }
    }

    /// A button's text: its title, else its description (SwiftUI and remote
    /// views often leave the title empty), else the text inside it.
    private static func label(of button: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = string(button, attribute)?.trimmingCharacters(in: .whitespaces), !text.isEmpty { return text }
        }
        var inner: String?
        visit(button, depth: 0, maxDepth: 3) { element, role in
            guard inner == nil, role == kAXStaticTextRole as String else { return }
            inner = string(element, kAXValueAttribute)?.trimmingCharacters(in: .whitespaces)
        }
        return inner.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    // MARK: - Diagnostics

    /// Writes what the dialog agent's windows contain, so a dialog whose
    /// buttons could not be matched can be fixed from the file rather than
    /// guessed at.
    private static func writeDiagnostics(wanted: String, seen: [DialogButton]) {
        var lines = [
            "SuperApp default-browser dialog report, \(Date().formatted(.iso8601))",
            "Looking for a button: \(wanted)",
            "Accessibility trusted: \(AXIsProcessTrusted())",
            "Buttons seen: \(seen.isEmpty ? "none" : seen.map { "\"\($0.label)\"" }.joined(separator: ", "))",
            "",
        ]
        for pid in agentPIDs() {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            let listed = windows(of: app)
            let onScreen = windowsOnScreen(ownedBy: pid).filter { window in !listed.contains { CFEqual($0, window) } }
            lines.append("\(dialogAgentName) pid \(pid): \(listed.count) listed window(s), \(onScreen.count) more found on screen")
            var seen: [AXUIElement] = []
            for window in listed + onScreen {
                dump(window, depth: 1, into: &lines, seen: &seen)
            }
        }
        try? FileManager.default.createDirectory(at: diagnosticsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: diagnosticsFile, atomically: true, encoding: .utf8)
        Log.browsers.error("No \(wanted, privacy: .public) button found; details in \(diagnosticsFile.path, privacy: .public)")
    }

    private static func dump(_ element: AXUIElement, depth: Int, into lines: inout [String], seen: inout [AXUIElement]) {
        guard depth <= 12, lines.count < 400, !seen.contains(where: { CFEqual($0, element) }) else { return }
        seen.append(element)
        var parts = [string(element, kAXRoleAttribute) ?? "?"]
        if let subrole = string(element, kAXSubroleAttribute) { parts.append("(\(subrole))") }
        for (name, attribute) in [("title", kAXTitleAttribute), ("description", kAXDescriptionAttribute),
                                  ("value", kAXValueAttribute), ("identifier", kAXIdentifierAttribute)] {
            if let text = string(element, attribute), !text.isEmpty { parts.append("\(name)=\"\(text.prefix(80))\"") }
        }
        lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " "))
        for child in elements(element, kAXChildrenAttribute) {
            dump(child, depth: depth + 1, into: &lines, seen: &seen)
        }
    }
}
