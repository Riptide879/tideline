import AppKit

/// Screen Capture, formerly Glimpse: hotkey, region selection, editor.
///
/// This is Glimpse's app delegate minus the app: the capture code under
/// `Capture/`, `Selection/`, `Editor/` and `Export/` is unchanged apart from
/// naming, so the Glimpse README's notes on coordinate spaces and the single
/// render path still apply.
@MainActor
final class CaptureModule {
    private let hotKeyManager = HotKeyManager()
    private let selectionController = SelectionController()
    /// Editors are retained here; each removes itself on close.
    private var editors: [EditorWindowController] = []
    private(set) var isRunning = false
    /// Whether the current shortcut was actually claimed. Another app holding
    /// the same combination (standalone Glimpse, say) makes this false.
    private(set) var hotKeyRegistered = false

    /// Called after a capture went straight to disk, so the menu-bar icon can flash.
    var onAutoSaved: (() -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registerHotKey()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        hotKeyManager.unregister()
        hotKeyRegistered = false
    }

    func registerHotKey() {
        guard isRunning else { return }
        let combo = CapturePreferences.shared.captureHotKey
        hotKeyRegistered = hotKeyManager.register(combo) { [weak self] in self?.beginCapture() }
        if !hotKeyRegistered {
            Log.hotkey.error("Could not claim \(combo.displayString, privacy: .public)")
        }
    }

    var shortcutDisplay: String { CapturePreferences.shared.captureHotKey.displayString }

    func beginCapture() {
        guard !selectionController.isActive else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await selectionController.begin { [weak self] image in
                    self?.handleCapture(image)
                }
            } catch CaptureError.permissionDenied {
                presentPermissionPrompt()
            } catch {
                NSApp.activate(ignoringOtherApps: true)
                NSAlert(error: error).runModal()
            }
        }
    }

    private func handleCapture(_ image: CGImage?) {
        guard let image else { return } // cancelled

        if CapturePreferences.shared.autoSaveEveryCapture {
            do {
                try Exporter.autoSave(image)
                onAutoSaved?()
            } catch {
                Log.export.error("Auto-save failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        openEditor(image)
    }

    @discardableResult
    func openEditor(_ image: CGImage) -> EditorWindowController {
        let editor = EditorWindowController(image: image)
        editor.onClose = { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.editors.removeAll { $0 === editor }
        }
        editors.append(editor)
        editor.showAndFocus()
        return editor
    }

    func presentPermissionPrompt() {
        let alert = NSAlert()
        alert.messageText = "Screen Capture needs Screen Recording permission"
        alert.informativeText = """
            Enable Tideline under Privacy & Security > Screen & System Audio Recording, \
            then quit and reopen Tideline. macOS only applies a new grant to a fresh process.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            Permission.screenRecording.request()
        }
    }
}
