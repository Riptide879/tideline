import AppKit
import Carbon.HIToolbox

/// Diagnostics: opens Spotlight with ⌘Space, writes down how its window
/// shows up (process, activation, window layer and frame, accessibility
/// role), then closes it with Esc.
enum SpotlightProbe {
    static let file = Snapshot.folder.appendingPathComponent("spotlight-probe.txt")
    nonisolated(unsafe) static var events: [String] = []
    nonisolated(unsafe) static var start = Date()
    nonisolated(unsafe) static var observer: AXObserver?
    nonisolated(unsafe) static var siri: pid_t?

    /// Roles and frames of everything in Siri's windows, a few levels deep.
    static func dumpTree(_ root: AXUIElement) -> [String] {
        var out: [String] = []
        func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
        }
        func frame(_ e: AXUIElement) -> String {
            var point = CGPoint.zero, size = CGSize.zero
            if let p = attr(e, kAXPositionAttribute) { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
            if let s = attr(e, kAXSizeAttribute) { AXValueGetValue(s as! AXValue, .cgSize, &size) }
            return "\(Int(point.x)),\(Int(point.y)) \(Int(size.width))x\(Int(size.height))"
        }
        func visit(_ e: AXUIElement, depth: Int) {
            guard depth < 9, out.count < 120 else { return }
            let role = attr(e, kAXRoleAttribute) as? String ?? "-"
            let subrole = attr(e, kAXSubroleAttribute) as? String ?? ""
            let label = (attr(e, kAXDescriptionAttribute) as? String) ?? (attr(e, kAXTitleAttribute) as? String) ?? (attr(e, kAXPlaceholderValueAttribute) as? String) ?? ""
            out.append(String(repeating: "  ", count: depth) + "\(role) \(subrole) '\(label.prefix(40))' \(frame(e))")
            for child in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
        }
        for window in attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] { visit(window, depth: 1) }
        return out
    }

    @MainActor
    static func run() {
        var lines: [String] = []
        func note(_ label: String) {
            let front = NSWorkspace.shared.frontmostApplication
            lines.append("[\(label)] frontmost: \(front?.bundleIdentifier ?? "-") pid \(front?.processIdentifier ?? 0)")
            for app in NSWorkspace.shared.runningApplications where (app.bundleIdentifier ?? "").localizedCaseInsensitiveContains("spotlight") {
                lines.append("  running: \(app.bundleIdentifier ?? "-") pid \(app.processIdentifier) active \(app.isActive) policy \(app.activationPolicy.rawValue)")
                let element = AXUIElementCreateApplication(app.processIdentifier)
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
                   let windows = value as? [AXUIElement] {
                    for window in windows {
                        var role: CFTypeRef?, subrole: CFTypeRef?, title: CFTypeRef?
                        AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role)
                        AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
                        AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                        lines.append("    ax window: \(role as? String ?? "-") \(subrole as? String ?? "-") \(title as? String ?? "-")")
                    }
                }
            }
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for window in list {
                let owner = window[kCGWindowOwnerName as String] as? String ?? ""
                let layer = window[kCGWindowLayer as String] as? Int ?? 0
                guard owner.localizedCaseInsensitiveContains("spotlight") || owner == "Tideline" && layer > 0
                        || (layer > 0 && layer < 24 && owner != "Dock") else { continue }
                let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
                lines.append("  window: \(owner) pid \(window[kCGWindowOwnerPID as String] ?? 0) layer \(layer) \(bounds["X"] ?? 0),\(bounds["Y"] ?? 0) \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0)")
            }
        }
        func press(_ key: Int, _ flags: CGEventFlags) {
            let source = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
        }

        // Which accessibility notifications Siri's process sends as the bar opens and closes.
        if let siri = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Siri" }) {
            lines.append("siri: \(siri.bundleIdentifier ?? "-") pid \(siri.processIdentifier)")
            var observer: AXObserver?
            AXObserverCreate(siri.processIdentifier, { _, element, name, _ in
                var role: CFTypeRef?, position: CFTypeRef?, size: CFTypeRef?
                AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                var point = CGPoint.zero, extent = CGSize.zero
                if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success {
                    AXValueGetValue(position as! AXValue, .cgPoint, &point)
                }
                if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success {
                    AXValueGetValue(size as! AXValue, .cgSize, &extent)
                }
                guard (name as String) != kAXFocusedUIElementChangedNotification else { return }
                SpotlightProbe.events.append("\(String(format: "%.3f", Date().timeIntervalSince(SpotlightProbe.start))) \(name) \(role as? String ?? "-") \(Int(point.x)),\(Int(point.y)) \(Int(extent.width))x\(Int(extent.height))")
            }, &observer)
            if let observer {
                let app = AXUIElementCreateApplication(siri.processIdentifier)
                for name in [kAXWindowCreatedNotification, kAXUIElementDestroyedNotification, kAXFocusedUIElementChangedNotification,
                             kAXFocusedWindowChangedNotification, kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
                             kAXApplicationShownNotification, kAXApplicationHiddenNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
                    let result = AXObserverAddNotification(observer, app, name as CFString, nil)
                    lines.append("  observe \(name): \(result.rawValue)")
                }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
                SpotlightProbe.observer = observer
            }
            SpotlightProbe.siri = siri.processIdentifier
        }
        SpotlightProbe.start = Date()

        note("before")
        // Every 20 ms for a second: when the bar and the switches are on
        // screen, and where, to see the delay between them and any jumping.
        let start = Date()
        var timeline: [String] = []
        let sampler = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            var row = String(format: "%4.0f ms", Date().timeIntervalSince(start) * 1000)
            for window in list {
                let owner = window[kCGWindowOwnerName as String] as? String ?? ""
                let layer = window[kCGWindowLayer as String] as? Int ?? 0
                guard (owner == "Siri" && layer == 23) || (owner == "Tideline" && layer == 101) else { continue }
                let b = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
                let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
                row += "  \(owner) \(b["X"] ?? 0),\(b["Y"] ?? 0) \(b["Width"] ?? 0)x\(b["Height"] ?? 0) a\(String(format: "%.2f", alpha))"
            }
            timeline.append(row)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            sampler.invalidate()
            lines.append("timeline:")
            lines += timeline
        }
        press(kVK_Space, .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            note("open")
            if let strip = AppDelegate.shared?.switcher.window, strip.isVisible {
                lines.append("  switches: \(strip.frame)")
                Task { _ = try? await Snapshot.capture(strip, name: "switches-above-search") }
            }
            if let pid = SpotlightProbe.siri { lines += dumpTree(AXUIElementCreateApplication(pid)) }
            SpotlightProbe.events.append(String(format: "%.3f Escape pressed", Date().timeIntervalSince(SpotlightProbe.start)))
            press(kVK_Escape, [])
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                note("closed")
                lines.append("  switches visible after closing: \(AppDelegate.shared?.switcher.isVisible ?? false)")
                lines.append("notifications:")
                lines += SpotlightProbe.events
                try? FileManager.default.createDirectory(at: Snapshot.folder, withIntermediateDirectories: true)
                try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }
}
