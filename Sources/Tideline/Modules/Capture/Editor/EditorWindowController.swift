import AppKit
import SwiftUI

/// Editor window. Handles its own key equivalents because Tideline is an
/// accessory app and therefore has no menu bar to route them.
final class EditorWindow: NSWindow {
    weak var shortcutHandler: EditorWindowController?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcutHandler?.handleKeyEquivalent(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class EditorWindowController: NSWindowController {

    private let editorDocument: EditorDocument
    private let canvas: CanvasView
    private var toolButtons: [ToolKind: NSButton] = [:]
    private var widthSlider: NSSlider!
    private var colorButtons: [NSButton] = []
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var statusLabel: NSTextField!
    private var emojiPopover: NSPopover?

    /// Called when the window closes, so the app can drop its reference.
    var onClose: (() -> Void)?

    private static let palette: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen,
        .systemBlue, .systemPurple, .black, .white,
    ]

    init(image: CGImage) {
        self.editorDocument = EditorDocument(base: image)
        self.canvas = CanvasView(document: editorDocument)

        let window = EditorWindow(
            contentRect: CGRect(origin: .zero, size: CGSize(width: 800, height: 600)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Capture"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.shortcutHandler = self
        window.delegate = self

        canvas.delegate = self
        // Pick up where the last edit left off, before buildInterface() reads
        // the style to position the slider and highlight the swatch.
        canvas.style = CapturePreferences.shared.lastStyle
        buildInterface()
        sizeWindowToImage()
        selectTool(CapturePreferences.shared.lastTool, remember: false)
        updateHistoryButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Interface

    private func buildInterface() {
        guard let window, let contentView = window.contentView else { return }

        let toolbar = makeToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        canvas.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(toolbar)
        contentView.addSubview(canvas)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: contentView.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),

            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    private func makeToolbar() -> NSView {
        let container = NSVisualEffectView()
        container.material = .headerView
        container.blendingMode = .withinWindow
        container.state = .active

        let tools: [ToolKind] = [
            .select, .pen, .line, .arrow, .rectangle, .ellipse,
            .highlight, .text, .counter, .emoji, .blur, .pixelate, .crop,
        ]
        let toolStack = NSStackView(views: tools.map(makeToolButton))
        toolStack.spacing = 2

        let colorStack = NSStackView(views: Self.palette.map(makeColorButton))
        colorStack.spacing = 3
        updateColorSelection()

        widthSlider = NSSlider(
            value: Double(canvas.style.lineWidth), minValue: 1, maxValue: 24,
            target: self, action: #selector(widthChanged)
        )
        widthSlider.widthAnchor.constraint(equalToConstant: 70).isActive = true
        widthSlider.controlSize = .small
        widthSlider.toolTip = "Stroke width"

        undoButton = makeActionButton(symbol: "arrow.uturn.backward", tooltip: "Undo (Cmd-Z)", action: #selector(undo))
        redoButton = makeActionButton(symbol: "arrow.uturn.forward", tooltip: "Redo (Shift-Cmd-Z)", action: #selector(redo))

        let copyButton = NSButton(title: "Copy", target: self, action: #selector(copyImage))
        copyButton.bezelStyle = .rounded
        copyButton.keyEquivalent = ""
        copyButton.toolTip = "Copy to clipboard and close (Cmd-C)"

        let saveButton = NSButton(title: "Save", target: self, action: #selector(saveImage))
        saveButton.bezelStyle = .rounded
        saveButton.toolTip = "Save to a file (Cmd-S)"

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            toolStack, separator(), colorStack, widthSlider, separator(),
            undoButton, redoButton, statusLabel, NSView(), copyButton, saveButton,
        ])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The empty NSView is the flexible spacer that pushes actions right.
        stack.setHuggingPriority(.defaultLow, for: .horizontal)

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return line
    }

    private func makeToolButton(_ tool: ToolKind) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.title)
                ?? NSImage(size: CGSize(width: 16, height: 16)),
            target: self, action: #selector(toolButtonTapped(_:))
        )
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .texturedRounded
        button.toolTip = tool.title
        button.tag = ToolKind.allCases.firstIndex(of: tool) ?? 0
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        if tool == .emoji {
            // Shows the emoji it will place; clicking it again offers others.
            button.image = EmojiPickerView.image(for: canvas.emoji)
            button.toolTip = "Emoji: click to choose, then click the image to place it"
        }
        toolButtons[tool] = button
        return button
    }

    private func makeColorButton(_ color: NSColor) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(colorButtonTapped(_:)))
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = color.cgColor
        button.layer?.cornerRadius = 7
        button.layer?.borderWidth = 1
        button.layer?.borderColor = NSColor.separatorColor.cgColor
        button.tag = Self.palette.firstIndex(of: color) ?? 0
        button.toolTip = color.accessibilityName
        colorButtons.append(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 14),
            button.heightAnchor.constraint(equalToConstant: 14),
        ])
        return button
    }

    private func makeActionButton(symbol: String, tooltip: String, action: Selector) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
                ?? NSImage(size: CGSize(width: 16, height: 16)),
            target: self, action: action
        )
        button.bezelStyle = .texturedRounded
        button.toolTip = tooltip
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func sizeWindowToImage() {
        guard let window, let screen = NSScreen.main else { return }
        let scale = screen.backingScaleFactor
        let pixels = editorDocument.pixelSize
        // Show at 1 image pixel per device pixel where it fits, shrinking only
        // when the capture is larger than the screen.
        var content = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let visible = screen.visibleFrame.insetBy(dx: 40, dy: 40)
        let maxSize = CGSize(width: visible.width, height: visible.height - 44)
        let shrink = min(1, min(maxSize.width / content.width, maxSize.height / content.height))
        content = CGSize(width: content.width * shrink, height: content.height * shrink)
        content.width = max(content.width, 560)  // keep the toolbar usable
        content.height = max(content.height, 160) + 44

        window.setContentSize(content)
        window.center()
    }

    // MARK: - Actions

    @objc private func toolButtonTapped(_ sender: NSButton) {
        let tool = ToolKind.allCases[sender.tag]
        selectTool(tool)
        if tool == .emoji { showEmojiPicker(from: sender) }
    }

    private func showEmojiPicker(from button: NSButton) {
        emojiPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: EmojiPickerView(
            recent: CapturePreferences.shared.recentEmoji
        ) { [weak self] emoji in
            self?.choose(emoji: emoji)
        })
        // Below the button, whichever way its coordinates run.
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: button.isFlipped ? .maxY : .minY)
        emojiPopover = popover
    }

    private func choose(emoji: String) {
        canvas.emoji = emoji
        var recent = CapturePreferences.shared.recentEmoji
        recent.removeAll { $0 == emoji }
        CapturePreferences.shared.recentEmoji = [emoji] + recent
        toolButtons[.emoji]?.image = EmojiPickerView.image(for: emoji)
        emojiPopover?.close()
        emojiPopover = nil
        selectTool(.emoji)
    }

    /// - Parameter remember: false when the editor is restoring state or
    ///   auto-reverting after a click-placed tool. Persisting the auto-revert
    ///   would mean placing text always left Select as the remembered tool,
    ///   which is exactly the behaviour this is meant to avoid.
    private func selectTool(_ tool: ToolKind, remember: Bool = true) {
        if remember { CapturePreferences.shared.lastTool = tool }
        canvas.commitTextEditing()
        canvas.tool = tool
        for (kind, button) in toolButtons {
            button.state = kind == tool ? .on : .off
        }
        window?.makeFirstResponder(canvas)
    }

    @objc private func colorButtonTapped(_ sender: NSButton) {
        canvas.style.color = Self.palette[sender.tag]
        updateColorSelection()
        persistStyle()
    }

    /// Ring the active swatch. This matters more now the colour is restored
    /// rather than always red — otherwise there is no way to tell which is live.
    private func updateColorSelection() {
        for button in colorButtons {
            let isActive = canvas.style.matchesColor(Self.palette[button.tag])
            button.layer?.borderWidth = isActive ? 2.5 : 1
            button.layer?.borderColor = isActive
                ? NSColor.labelColor.cgColor
                : NSColor.separatorColor.cgColor
        }
    }

    private func persistStyle() {
        CapturePreferences.shared.lastStyle = canvas.style
    }

    @objc private func widthChanged(_ sender: NSSlider) {
        var style = canvas.style
        style.lineWidth = CGFloat(sender.doubleValue)
        style.fontSize = 16 + CGFloat(sender.doubleValue) * 2
        // Reuse the same slider for effect strength; it reads naturally as
        // "how strong is this mark".
        style.effectStrength = max(4, CGFloat(sender.doubleValue) * 2.5)
        canvas.style = style
        persistStyle()
    }

    @objc private func undo() {
        canvas.commitTextEditing()
        editorDocument.undo()
    }

    @objc private func redo() {
        canvas.commitTextEditing()
        editorDocument.redo()
    }

    @objc private func copyImage() {
        canvas.commitTextEditing()
        Exporter.copyToPasteboard(editorDocument.composite)
        close()
    }

    @objc private func saveImage() {
        canvas.commitTextEditing()
        do {
            guard let url = try Exporter.runSavePanel(for: editorDocument.composite, in: window) else { return }
            if CapturePreferences.shared.copyToClipboardOnSave {
                Exporter.copyToPasteboard(editorDocument.composite)
            }
            Log.export.info("Saved to \(url.path, privacy: .public)")
            close()
        } catch {
            showError(error)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func updateHistoryButtons() {
        undoButton?.isEnabled = editorDocument.canUndo
        redoButton?.isEnabled = editorDocument.canRedo
        let size = editorDocument.pixelSize
        statusLabel?.stringValue = "\(Int(size.width)) x \(Int(size.height))"
    }

    // MARK: - Key equivalents

    /// Returns true when the event was consumed.
    func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Escape closes without saving, matching the selection overlay.
        if event.keyCode == 53 {
            close()
            return true
        }
        guard flags.contains(.command) else { return false }

        switch key {
        case "c" where !flags.contains(.shift):
            copyImage(); return true
        case "s":
            saveImage(); return true
        case "z" where flags.contains(.shift):
            redo(); return true
        case "z":
            undo(); return true
        case "w":
            close(); return true
        default:
            return false
        }
    }

    var emojiPickerWindow: NSWindow? { emojiPopover?.contentViewController?.view.window }

    /// Diagnostics: places a few emoji the way clicks do, then opens the picker.
    func demonstrateEmoji() {
        let size = editorDocument.pixelSize
        let chosen = canvas.emoji
        for (index, emoji) in ["👍", "🐛", "🚀"].enumerated() {
            canvas.emoji = emoji
            canvas.placeEmoji(at: CGPoint(x: size.width * CGFloat(index + 1) / 4, y: size.height * 0.6))
        }
        canvas.emoji = chosen
        if let button = toolButtons[.emoji] {
            selectTool(.emoji, remember: false)
            showEmojiPicker(from: button)
        }
    }

    func showAndFocus() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }
}

extension EditorWindowController: CanvasViewDelegate {
    func canvasViewDidChangeDocument(_ view: CanvasView) {
        updateHistoryButtons()
    }

    func canvasViewDidFinishPlacement(_ view: CanvasView) {
        selectTool(.select, remember: false)
    }
}

extension EditorWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
