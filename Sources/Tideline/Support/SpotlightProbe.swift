import AppKit
import Carbon.HIToolbox

/// Diagnostics: opens Spotlight with ⌘Space, writes down how its window
/// shows up (process, activation, window layer and frame, accessibility
/// role), then closes it with Esc. Its `steps` act on the open bar first:
/// `hover` moves the pointer, which brings up Siri's categories under the
/// bar, and `type` types a search; either starts with the pointer parked in
/// a corner and still, so the bar arrives without its categories.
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
            let label = (attr(e, kAXValueAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (attr(e, kAXDescriptionAttribute) as? String)
                ?? (attr(e, kAXTitleAttribute) as? String) ?? (attr(e, kAXPlaceholderValueAttribute) as? String) ?? ""
            out.append(String(repeating: "  ", count: depth) + "\(role) \(subrole) '\(label.prefix(40))' \(frame(e))")
            for child in attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
        }
        for window in attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] { visit(window, depth: 1) }
        return out
    }

    @MainActor
    static func run(steps: String? = nil) {
        // A bar left open (by an earlier probe whose Esc only cleared its
        // search) is closed instead, as ⌘Space would not open a new one.
        if pointer == nil, barWindow() != nil { return closeBar() }
        // Parked a while before, so the bar arrives with the pointer still.
        if steps != nil, pointer == nil {
            parkPointer()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { run(steps: steps) }
            return
        }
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
        let opened = steps != nil ? 3.0 : 1.2
        var timeline: [String] = []
        let sampler = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            var row = String(format: "%4.0f ms", Date().timeIntervalSince(start) * 1000)
            for window in list {
                let owner = window[kCGWindowOwnerName as String] as? String ?? ""
                let layer = window[kCGWindowLayer as String] as? Int ?? 0
                guard owner == "Siri" || (owner == "Tideline" && layer == 101) else { continue }
                let b = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
                let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
                row += "  \(owner) L\(layer) \(b["X"] ?? 0),\(b["Y"] ?? 0) \(b["Width"] ?? 0)x\(b["Height"] ?? 0) a\(String(format: "%.2f", alpha))"
            }
            timeline.append(row)
        }
        let sampled = steps != nil ? 2.4 : 1.3
        DispatchQueue.main.asyncAfter(deadline: .now() + opened + sampled) {
            sampler.invalidate()
            lines.append("timeline:")
            lines += timeline
        }
        press(kVK_Space, .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            switch steps {
            case "hover": moveOverBar()
            case "type": type([kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_T, kVK_ANSI_E, kVK_ANSI_S])
            default: break
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + opened) {
            note("open")
            if let strip = AppDelegate.shared?.switcher.window, strip.isVisible {
                lines.append("  switches: \(strip.frame)")
                // The bar and the switches together, over the desktop picture.
                let ids = siriBarWindowIDs() + [CGWindowID(strip.windowNumber)]
                Task { _ = try? await Snapshot.capture(around: ids, margin: 48, name: "switches-above-search") }
            }
            if let pid = SpotlightProbe.siri { lines += dumpTree(AXUIElementCreateApplication(pid)) }
            SpotlightProbe.events.append(String(format: "%.3f Escape pressed", Date().timeIntervalSince(SpotlightProbe.start)))
            closeBar()
            restorePointer()
            DispatchQueue.main.asyncAfter(deadline: .now() + sampled + 0.7) {
                note("closed")
                lines.append("  switches visible after closing: \(AppDelegate.shared?.switcher.isVisible ?? false)")
                lines.append("notifications:")
                lines += SpotlightProbe.events
                try? FileManager.default.createDirectory(at: Snapshot.folder, withIntermediateDirectories: true)
                try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Where the pointer was before the probe moved it.
    nonisolated(unsafe) static var pointer: CGPoint?

    /// Puts the pointer in a corner, away from where the bar will be, so the
    /// bar arrives without its categories.
    @MainActor
    private static func parkPointer() {
        let original = CGEvent(source: nil)?.location ?? .zero
        pointer = original
        let primary = NSScreen.screens.first?.frame ?? .zero
        post(CGPoint(x: primary.minX + 60, y: primary.height - 60))
    }

    /// Nudges the pointer where it is parked, then glides it across the bar,
    /// a third of a second each, then puts it back where it was.
    @MainActor
    private static func moveOverBar() {
        let primary = NSScreen.screens.first?.frame ?? .zero
        let bar = { () -> CGRect? in
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.lazy.compactMap { window -> CGRect? in
                guard window[kCGWindowOwnerName as String] as? String == "Siri",
                      let bounds = window[kCGWindowBounds as String] as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.width <= 1000 else { return nil }
                return rect
            }.first
        }
        SpotlightProbe.events.append(String(format: "%.3f Pointer nudged in its corner", Date().timeIntervalSince(SpotlightProbe.start)))
        for step in 0...15 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.02) {
                post(CGPoint(x: primary.minX + 60 + CGFloat(step) * 4, y: primary.height - 60 - CGFloat(step) * 2))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let bar = bar() else {
                SpotlightProbe.events.append("  no bar-sized Siri window to move over")
                return
            }
            SpotlightProbe.events.append(String(format: "%.3f Pointer gliding over the bar", Date().timeIntervalSince(SpotlightProbe.start)))
            for step in 0...15 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.02) {
                    post(CGPoint(x: bar.midX - 60 + 8 * CGFloat(step), y: bar.minY + 40))
                }
            }
        }
    }

    private static func type(_ keys: [Int]) {
        SpotlightProbe.events.append(String(format: "%.3f Typing", Date().timeIntervalSince(SpotlightProbe.start)))
        for (index, key) in keys.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.08) { press(key, []) }
        }
    }

    private static func press(_ key: Int, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    /// Siri's bar windows on screen, by number.
    private static func siriBarWindowIDs() -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard window[kCGWindowOwnerName as String] as? String == "Siri", window[kCGWindowLayer as String] as? Int == 23 else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        }
    }

    /// Siri's bar window, while one shows.
    private static func barWindow() -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.lazy.compactMap { window -> CGRect? in
            guard window[kCGWindowOwnerName as String] as? String == "Siri", window[kCGWindowLayer as String] as? Int == 23,
                  window[kCGWindowAlpha as String] as? Double ?? 1 > 0.5, let bounds = window[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }.first
    }

    /// Esc, and Esc again if the first only cleared a search.
    private static func closeBar() {
        press(kVK_Escape, [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard barWindow() != nil else { return }
            SpotlightProbe.events.append(String(format: "%.3f Escape pressed again", Date().timeIntervalSince(SpotlightProbe.start)))
            press(kVK_Escape, [])
        }
    }

    private static func restorePointer() {
        if let pointer { post(pointer) }
        pointer = nil
    }

    private static func post(_ point: CGPoint) {
        CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved,
                mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
}
