import AppKit
import ApplicationServices

/// Notices macOS's Search or Ask bar (⌘Space) opening, moving and closing,
/// so the switches can sit right above it.
///
/// On macOS 27 the bar belongs to Siri's process (`com.apple.campo`): a
/// system dialog window holding a search field. Its accessibility
/// notifications say when that window is created, resized and destroyed, so
/// nothing polls. Needs Tideline's Accessibility permission.
@MainActor
final class SearchBarWatcher {
    static let siriBundleID = "com.apple.campo"

    /// The bar's frame in AppKit screen coordinates, on opening and whenever it moves.
    var onShow: (CGRect) -> Void = { _ in }
    var onHide: () -> Void = {}

    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var bar: AXUIElement?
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
        for name in [kAXWindowCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                     kAXApplicationHiddenNotification] {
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
        case kAXWindowCreatedNotification:
            guard let frame = Self.barFrame(in: element) else { return }
            bar = element
            // Closing is watched on this window alone: results appearing
            // and disappearing as you type destroy elements too.
            if let observer { AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString, nil) }
            onShow(frame)
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let bar, CFEqual(bar, element), let frame = Self.barFrame(in: element) else { return }
            onShow(frame)
        case kAXUIElementDestroyedNotification, kAXApplicationHiddenNotification:
            guard bar != nil else { return }
            bar = nil
            onHide()
        default:
            break
        }
    }

    // MARK: Reading the window

    /// The bar's frame, or nil when the window is some other Siri UI. The bar
    /// is the outermost container of the "Search or Ask" field that is still
    /// bar-sized, so it is found whether the window is just the bar or a
    /// full-screen overlay holding it.
    private static func barFrame(in window: AXUIElement) -> CGRect? {
        func searchField(in element: AXUIElement, depth: Int) -> AXUIElement? {
            if (attribute(element, kAXSubroleAttribute) as? String) == "AXSearchField" { return element }
            guard depth < 6 else { return nil }
            for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                if let found = searchField(in: child, depth: depth + 1) { return found }
            }
            return nil
        }
        guard let field = searchField(in: window, depth: 0) else { return nil }
        var best = frame(of: field)
        var element = field
        while !CFEqual(element, window), let parent = attribute(element, kAXParentAttribute) {
            element = parent as! AXUIElement
            guard let candidate = frame(of: element), candidate.width <= 1000 else { break }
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
}
