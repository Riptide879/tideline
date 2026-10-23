import AppKit

/// Runs one selection session: freeze every display, put an overlay on each,
/// and hand back the cropped pixels for whichever rectangle the user draws.
@MainActor
final class SelectionController: NSObject {
    private var windows: [OverlayWindow] = []
    private var views: [SelectionView] = []
    private var displaysByView: [ObjectIdentifier: CapturedDisplay] = [:]
    private var completion: ((CGImage?) -> Void)?
    /// Guards against the hotkey firing again mid-session.
    private(set) var isActive = false

    /// Restores focus to whatever the user was actually working in.
    private var previouslyActiveApp: NSRunningApplication?

    func begin(completion: @escaping (CGImage?) -> Void) async throws {
        guard !isActive else { return }
        isActive = true
        self.completion = completion

        do {
            let displays = try await ScreenCapturer.captureAllDisplays()
            previouslyActiveApp = NSWorkspace.shared.frontmostApplication
            present(displays)
        } catch {
            isActive = false
            self.completion = nil
            throw error
        }
    }

    private func present(_ displays: [CapturedDisplay]) {
        for display in displays {
            let window = OverlayWindow(screen: display.screen)
            let view = SelectionView(display: display)
            view.delegate = self
            window.contentView = view
            displaysByView[ObjectIdentifier(view)] = display
            windows.append(window)
            views.append(view)
            window.orderFrontRegardless()
        }

        // The overlay must be key to receive Escape, which means briefly
        // activating Tideline even though it is an accessory app.
        NSApp.activate(ignoringOtherApps: true)
        if let first = windows.first(where: { $0.screen == NSScreen.main }) ?? windows.first {
            first.makeKeyAndOrderFront(nil)
            first.makeFirstResponder(first.contentView)
        }
    }

    private func finish(with image: CGImage?) {
        let completion = self.completion
        self.completion = nil

        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
        views.removeAll()
        displaysByView.removeAll()
        isActive = false

        // Give focus back before the editor opens, so cancelling a capture
        // leaves the user exactly where they were.
        if image == nil, let previouslyActiveApp {
            previouslyActiveApp.activate()
        }
        previouslyActiveApp = nil

        completion?(image)
    }
}

extension SelectionController: SelectionViewDelegate {
    func selectionViewDidBeginDrag(_ view: SelectionView) {
        // Only one display can own a drag; blank the others.
        for other in views where other !== view {
            other.makePassive()
        }
    }

    func selectionView(_ view: SelectionView, didCommit rect: CGRect) {
        guard let display = displaysByView[ObjectIdentifier(view)] else {
            finish(with: nil)
            return
        }
        let cropped = display.crop(viewRect: rect)
        if cropped == nil {
            Log.capture.error("Selection \(NSStringFromRect(rect), privacy: .public) produced no pixels")
        }
        finish(with: cropped)
    }

    func selectionViewDidCancel(_ view: SelectionView) {
        finish(with: nil)
    }
}
