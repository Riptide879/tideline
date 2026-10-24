import AppKit
import ApplicationServices

/// Notices macOS's Search or Ask bar (⌘Space) opening, moving and closing,
/// so the switches can sit right above it.
///
/// On macOS 27 the bar belongs to Siri's process (`com.apple.campo`): a
/// system dialog window holding a search field. Its accessibility
/// notifications say when that field takes the keyboard (the earliest sign
/// of opening), and when the window moves, resizes and goes away, so nothing
/// polls. Needs Tideline's Accessibility permission.
///
/// The window fills the screen while the bar animates in, shrinks to the bar
/// (520 points wide) once it has arrived, and fills the screen again the
/// moment it starts to close, about a tenth of a second after Esc; Siri only
/// reports it destroyed some 0.7 seconds after that. So filling the screen
/// again, after having been bar-sized, is when it closes. Typing never does
/// that: results only make the bar taller.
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
                // Filling the screen again: the bar has started to close.
                return closed()
            }
            if let frame = Self.barFrame(field: bar.field, window: bar.window) { onMove(frame) }
        case kAXUIElementDestroyedNotification:
            guard let bar, CFEqual(bar.window, element) else { return }
            closed()
        case kAXApplicationHiddenNotification:
            closed()
        default:
            break
        }
    }

    private static let barSizedWidth: CGFloat = 1000

    private func closed() {
        guard bar != nil else { return }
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
        var point = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(element, kAXPositionAttribute), let extent = attribute(element, kAXSizeAttribute),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(extent as! AXValue, .cgSize, &size),
              let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: point.x, y: primary.frame.maxY - point.y - size.height, width: size.width, height: size.height)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }
}
