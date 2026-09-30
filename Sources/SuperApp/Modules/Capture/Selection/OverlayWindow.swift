import AppKit

/// Borderless full-screen window that hosts the selection UI for one display.
final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above everything the user might be screenshotting, including the menu
        // bar and full-screen apps.
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isMovable = false
        isReleasedWhenClosed = false
        // Never let a selection end up in a Time Machine / window restore pass.
        isRestorable = false
        setFrame(screen.frame, display: false)
    }

    // Borderless windows refuse key status by default, which would swallow Escape.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
