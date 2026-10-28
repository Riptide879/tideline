import AppKit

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
        toolButtons[tool] = button
        if tool == .emoji { updateEmojiButton() }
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
        // Coming back to Emoji with a stamp picked, it is ready to use;
        // otherwise, and once it is in use, the button opens the picker.
        let picking = tool == .emoji && (canvas.tool == .emoji || canvas.stamp == nil)
        // Emoji is not a tool to come back to next capture: its stamp is not kept.
        selectTool(tool, remember: tool != .emoji)
        if picking { openEmojiPicker(under: sender) }
    }

    /// The Mac's own emoji picker, pointing at the button; the pick becomes
    /// the stamp, put down wherever the image is clicked.
    private func openEmojiPicker(under button: NSButton) {
        guard let window else { return }
        canvas.chooseEmoji(anchor: window.convertToScreen(button.convert(button.bounds, to: nil)))
    }

    /// Shows the stamp, once one is picked, in place of the smiley.
    private func updateEmojiButton() {
        guard let button = toolButtons[.emoji] else { return }
        if let stamp = canvas.stamp {
            button.image = AnnotationRenderer.emojiImage(stamp, size: 14)
            button.toolTip = "Emoji (⌃⌘Space): click the image to stamp \(stamp), and hold to drag it into place; click here again for another"
        } else {
            button.image = NSImage(systemSymbolName: ToolKind.emoji.symbolName, accessibilityDescription: ToolKind.emoji.title)
            button.toolTip = "Emoji (⌃⌘Space): pick one, then click the image to stamp it, as many times as you like"
        }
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

        // ⌃⌘Space, the Mac's emoji shortcut, which an app with no Edit menu
        // does not get on its own.
        if event.keyCode == 49, flags.contains(.control), let button = toolButtons[.emoji] {
            selectTool(.emoji, remember: false)
            openEmojiPicker(under: button)
            return true
        }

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

    /// Diagnostics, and the README's picture: marks the capture up with a
    /// box, an arrow, a label and numbered steps, hands an emoji to the canvas
    /// the way the Mac's emoji picker does, and clicks it onto the image twice
    /// more (the second held and dragged). Placed for the Routines page
    /// (`diagnose/snapshot/editor/settings-routines`).
    func demonstrate() {
        let size = editorDocument.pixelSize
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: size.width * x, y: size.height * y) }
        var style = AnnotationStyle()
        style.lineWidth = 6
        style.fontSize = 34
        editorDocument.add(Annotation(kind: .rectangle, rect: CGRect(origin: at(0.672, 0.345), size: CGSize(width: size.width * 0.305, height: size.height * 0.068)), style: style))
        editorDocument.add(Annotation(kind: .arrow, points: [at(0.445, 0.49), at(0.665, 0.40)], style: style))
        var label = Annotation(kind: .text, rect: CGRect(origin: at(0.262, 0.465), size: .zero), text: "From Shortcuts", style: style)
        label.rect.size = AnnotationRenderer.measuredSize(for: label)
        editorDocument.add(label)
        for (index, y) in [0.30, 0.343, 0.386].enumerated() {
            editorDocument.add(Annotation(kind: .counter, rect: CGRect(origin: at(0.415, y), size: .zero), style: style, counterValue: index + 1))
        }
        canvas.chooseEmoji(at: at(0.715, 0.576))
        canvas.insertText("✅", replacementRange: NSRange(location: NSNotFound, length: 0))
        window?.layoutIfNeeded()
        let image = canvas.imageRect
        func send(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) {
            let point = CGPoint(x: image.minX + image.width * x, y: image.minY + image.height * y)
            guard let window, let event = NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        send(.leftMouseDown, x: 0.715, y: 0.638)
        send(.leftMouseUp, x: 0.715, y: 0.638)
        send(.leftMouseDown, x: 0.69, y: 0.68)
        send(.leftMouseDragged, x: 0.715, y: 0.70)
        send(.leftMouseUp, x: 0.715, y: 0.70)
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

    func canvasViewDidChooseStamp(_ view: CanvasView) {
        updateEmojiButton()
        if canvas.tool != .emoji { selectTool(.emoji, remember: false) }
    }
}

extension EditorWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
