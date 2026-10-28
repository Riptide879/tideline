import AppKit
import ApplicationServices

/// Notices macOS's Search or Ask bar (⌘Space) opening, moving and closing,
/// so the switches can sit right above it.
///
/// On macOS 27 the bar belongs to Siri's process (`com.apple.campo`): a
/// system dialog window holding a search field. Its accessibility
/// notifications say when that field takes the keyboard (the earliest sign
/// of opening), and when the window moves, resizes and goes away. Needs
/// Tideline's Accessibility permission.
///
/// The window fills the screen while the bar animates in, shrinks to the bar
/// (520 points wide) once it has arrived, and fills the screen again the
/// moment it starts to close, about a tenth of a second after Esc; Siri only
/// reports it destroyed some 0.7 seconds after that. But it also fills the
/// screen, after arriving, to animate in its categories (Applications,
/// Files, Actions, Clipboard) when the pointer first moves, for most of a
/// second, and for as long as search results show, since their row of
/// filters runs wider than the bar. Closing fades the window out at once and
/// the others leave it opaque, so while it fills the screen after arriving
/// its opacity is read, every 50 ms, until it fades or shrinks to the bar.
@MainActor
final class SearchBarWatcher {
    static let siriBundleID = "com.apple.campo"

    /// The bar's frame in AppKit screen coordinates: on opening, and after it
    /// moves. While it is still arriving this can be just its inner search area.
    var onShow: (CGRect) -> Void = { _ in }
    var onMove: (CGRect) -> Void = { _ in }
    var onHide: () -> Void = {}

    private var observer: AXObserver?
    private var observedPID: pid_t?
    /// The open bar's window and search field.
    private var bar: (window: AXUIElement, field: AXUIElement)?
    /// The bar's window has shrunk to the bar, so it has finished arriving.
    private var arrived = false
    /// When the bar last closed: focus notifications trailing a close must
    /// not open it again.
    private var closedAt = Date.distantPast
    /// Reads the window's opacity while it fills the screen again.
    private var fillCheck: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    var isWatching: Bool { observer != nil }

    func start() {
        guard workspaceObservers.isEmpty else { return attach() }
        // Siri's process can be relaunched; follow it.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.siriBundleID else { return }
                MainActor.assumeIsolated { self?.attach() }
            })
        }
        attach()
    }

    func stop() {
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        detach()
    }

    private func attach() {
        guard AXIsProcessTrusted() else {
            detach()
            // Accessibility can be granted at any moment; look again shortly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.workspaceObservers.isEmpty else { return }
                self.attach()
            }
            return
        }
        let siri = NSRunningApplication.runningApplications(withBundleIdentifier: Self.siriBundleID).first
        guard let siri else { return detach() }
        guard siri.processIdentifier != observedPID else { return }
        detach()

        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, name, context in
            guard let context else { return }
            let watcher = Unmanaged<SearchBarWatcher>.fromOpaque(context).takeUnretainedValue()
            let name = name as String
            MainActor.assumeIsolated { watcher.handle(name, element) }
        }
        guard AXObserverCreate(siri.processIdentifier, callback, &created) == .success, let created else { return }
        let app = AXUIElementCreateApplication(siri.processIdentifier)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXFocusedUIElementChangedNotification, kAXWindowCreatedNotification, kAXWindowMovedNotification,
                     kAXWindowResizedNotification, kAXApplicationHiddenNotification] {
            AXObserverAddNotification(created, app, name as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedPID = siri.processIdentifier
        Log.app.info("Watching Search or Ask in pid \(siri.processIdentifier)")
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = nil
        endFillCheck()
        if bar != nil { onHide() }
        bar = nil
    }

    private func handle(_ name: String, _ element: AXUIElement) {
        switch name {
        case kAXFocusedUIElementChangedNotification:
            // The search field taking the keyboard: the bar is appearing.
            guard bar == nil, Date().timeIntervalSince(closedAt) > 0.3,
                  Self.string(element, kAXSubroleAttribute) == "AXSearchField",
                  let window = Self.attribute(element, kAXWindowAttribute) else { return }
            opened(window: window as! AXUIElement, field: element)
        case kAXWindowCreatedNotification:
            guard bar == nil, let field = Self.searchField(in: element, depth: 0) else { return }
            opened(window: element, field: field)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let bar, CFEqual(bar.window, element) else { return }
            let window = Self.frame(of: element)
            if let window, window.width <= Self.barSizedWidth {
                arrived = true
            } else if arrived {
                // Filling the screen again: closing, or making room.
                return checkFill(of: element)
            }
            if let frame = Self.barFrame(field: bar.field, window: bar.window) { onMove(frame) }
        case kAXUIElementDestroyedNotification:
            guard let bar, CFEqual(bar.window, element) else { return }
            closed("its window was destroyed")
        case kAXApplicationHiddenNotification:
            closed("Siri was hidden")
        default:
            break
        }
    }

    private static let barSizedWidth: CGFloat = 1000

    /// Closing if the window fades, or is gone from the screen for longer
    /// than a reading can lag a resize; otherwise checked again until it
    /// shrinks back to the bar.
    private func checkFill(of window: AXUIElement) {
        guard fillCheck == nil else { return }
        var lastSeen = Date()
        let check = { [weak self] in
            guard let self, let bar = self.bar, CFEqual(bar.window, window),
                  let frame = Self.frame(of: window), frame.width > Self.barSizedWidth else {
                self?.endFillCheck()
                return
            }
            let now = Date()
            if let opacity = self.opacity(of: window) {
                lastSeen = now
                if opacity < 0.9 { return self.closed("its window filled the screen and faded") }
            } else if now.timeIntervalSince(lastSeen) > 0.2 {
                return self.closed("its window filled the screen and left it")
            }
        }
        fillCheck = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { check() }
        }
        check()
    }

    private func endFillCheck() {
        fillCheck?.invalidate()
        fillCheck = nil
    }

    private func closed(_ reason: String) {
        endFillCheck()
        guard bar != nil else { return }
        Log.app.info("Search or Ask closed: \(reason, privacy: .public)")
        bar = nil
        arrived = false
        closedAt = Date()
        onHide()
    }

    private func opened(window: AXUIElement, field: AXUIElement) {
        guard let frame = Self.barFrame(field: field, window: window) else { return }
        bar = (window, field)
        arrived = (Self.frame(of: window)?.width ?? .infinity) <= Self.barSizedWidth
        // Closing is watched on this window alone: results appearing and
        // disappearing as you type destroy elements too.
        if let observer {
            AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
        }
        onShow(frame)
    }

    // MARK: Reading the bar

    private static func searchField(in element: AXUIElement, depth: Int) -> AXUIElement? {
        if string(element, kAXSubroleAttribute) == "AXSearchField" { return element }
        guard depth < 6 else { return nil }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let found = searchField(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// The bar is the outermost container of the search field that is still
    /// bar-sized, so it is found whether the window is just the bar or a
    /// full-screen overlay holding it.
    private static func barFrame(field: AXUIElement, window: AXUIElement) -> CGRect? {
        var best = frame(of: field)
        var element = field
        while !CFEqual(element, window), let parent = attribute(element, kAXParentAttribute) {
            element = parent as! AXUIElement
            guard let candidate = frame(of: element), candidate.width <= barSizedWidth else { break }
            best = candidate
        }
        return best
    }

    /// Accessibility frames are top-left based across all screens; AppKit's
    /// are bottom-left based on the primary screen.
    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let frame = topLeftFrame(of: element), let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func topLeftFrame(of element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(element, kAXPositionAttribute), let extent = attribute(element, kAXSizeAttribute),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    /// The window's opacity as the window server has it, found by owner and
    /// frame (both top-left based); nil while it is not on screen there.
    private func opacity(of window: AXUIElement) -> Double? {
        guard let observedPID, let frame = Self.topLeftFrame(of: window) else { return nil }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in windows where (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == observedPID {
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  abs(rect.minX - frame.minX) < 1, abs(rect.minY - frame.minY) < 1,
                  abs(rect.width - frame.width) < 1, abs(rect.height - frame.height) < 1 else { continue }
            return info[kCGWindowAlpha as String] as? Double ?? 1
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }
}
