import AppKit
import Carbon.HIToolbox

/// Click, then press a combination. Records the next modified keystroke.
final class HotKeyRecorderView: NSButton {
    var onChange: ((KeyCombo) -> Void)?

    private var monitor: Any?
    private var isRecording = false {
        didSet { refreshTitle() }
    }

    var combo: KeyCombo {
        didSet { refreshTitle() }
    }

    init(combo: KeyCombo) {
        self.combo = combo
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        refreshTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        // Not sufficient on its own: the settings controller is retained for the
        // lifetime of the app, so deinit may never run. See `stopIfNeeded`.
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: - Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            // Pulled out of the view hierarchy while armed.
            stop()
            return
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowResignedKey),
            name: NSWindow.didResignKeyNotification, object: window
        )
    }

    /// Closing or backgrounding the settings window must disarm the recorder.
    /// Otherwise the local monitor keeps swallowing every keyDown in the app,
    /// which silently breaks the editor's own shortcuts.
    @objc private func windowResignedKey() {
        stop()
    }

    // MARK: - Recording

    private func refreshTitle() {
        title = isRecording ? "Press a shortcut..." : combo.displayString
    }

    @objc private func toggleRecording() {
        isRecording ? stop() : start()
    }

    private func start() {
        guard !isRecording else { return }
        isRecording = true
        // A local monitor keeps the keystroke from reaching the rest of the app.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isRecording else { return event }
            guard event.type == .keyDown else { return nil }

            if event.keyCode == 53 { // Escape abandons recording
                self.stop()
                return nil
            }

            let candidate = KeyCombo(keyCode: event.keyCode, modifiers: event.modifierFlags)
            guard candidate.isValid else {
                NSSound.beep() // a bare key would hijack typing everywhere
                return nil
            }
            guard !KeyCombo.reserved.contains(candidate) else {
                // SuperApp's own menu already claims this one, so accepting it
                // would make the shortcut ambiguous.
                NSSound.beep()
                self.stop()
                self.explainReservedCombo(candidate)
                return nil
            }
            self.combo = candidate
            self.stop()
            self.onChange?(candidate)
            return nil
        }
    }

    private func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func explainReservedCombo(_ combo: KeyCombo) {
        let alert = NSAlert()
        alert.messageText = "\(combo.displayString) is already used by SuperApp"
        alert.informativeText = "SuperApp's own menu uses this shortcut. Pick a different combination for capturing."
        alert.alertStyle = .warning
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
