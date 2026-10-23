import AppKit

/// Stand-in for the system volume/brightness overlay, used only by the direct
/// backend. The media-key backend gets the real macOS HUD for free.
final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var iconView: NSImageView?
    private var segments: [NSView] = []
    private var hideTimer: Timer?

    private let segmentCount = 16
    private let side: CGFloat = 200

    private init() {}

    func show(action: SlideAction, level: Float) {
        let panel = panel ?? makePanel()
        iconView?.image = NSImage(systemSymbolName: action.symbolName,
                                  accessibilityDescription: action.title)
        let filled = Int((level * Float(segmentCount)).rounded())
        for (index, segment) in segments.enumerated() {
            segment.layer?.backgroundColor = index < filled
                ? NSColor.white.withAlphaComponent(0.95).cgColor
                : NSColor.white.withAlphaComponent(0.2).cgColor
        }
        position(panel)
        panel.orderFrontRegardless()

        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
    }

    private func dismiss() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        } completionHandler: { [weak panel] in
            panel?.orderOut(nil)
            panel?.alphaValue = 1
        }
    }

    /// Sits where the system HUD does: horizontally centred, low on the screen
    /// the pointer is currently on.
    private func position(_ panel: NSPanel) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        guard let frame = screen?.frame else { return }
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - side / 2,
            y: frame.minY + frame.height * 0.13))
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: side, height: side),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.masksToBounds = true
        panel.contentView = effect

        let configuration = NSImage.SymbolConfiguration(pointSize: 72, weight: .regular)
        let icon = NSImageView(frame: NSRect(x: 40, y: 62, width: 120, height: 100))
        icon.symbolConfiguration = configuration
        icon.contentTintColor = .white
        icon.imageScaling = .scaleProportionallyUpOrDown
        effect.addSubview(icon)
        iconView = icon

        // A row of blocks, matching the look of the system overlay.
        let trackWidth = side - 2 * 22
        let gap: CGFloat = 2
        let blockWidth = (trackWidth - gap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount)
        for index in 0..<segmentCount {
            let block = NSView(frame: NSRect(
                x: 22 + CGFloat(index) * (blockWidth + gap), y: 34,
                width: blockWidth, height: 8))
            block.wantsLayer = true
            block.layer?.cornerRadius = 1.5
            effect.addSubview(block)
            segments.append(block)
        }

        self.panel = panel
        return panel
    }
}
