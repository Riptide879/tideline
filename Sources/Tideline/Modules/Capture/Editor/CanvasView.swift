import AppKit

@MainActor
protocol CanvasViewDelegate: AnyObject {
    func canvasViewDidChangeDocument(_ view: CanvasView)
    /// Fired after a click-placed tool is used, so the toolbar can drop back to Select.
    func canvasViewDidFinishPlacement(_ view: CanvasView)
    /// Fired when the emoji picker hands over a new stamp.
    func canvasViewDidChooseStamp(_ view: CanvasView)
}

/// The editing surface: shows the flattened image and turns mouse input into
/// annotations.
///
/// The view is flipped so its coordinate system matches image space (top-left
/// origin, Y down); the only difference is scale, handled by `zoom`.
final class CanvasView: NSView {
    weak var delegate: CanvasViewDelegate?

    let document: EditorDocument
    var tool: ToolKind = .select { didSet { updateCursor(); window?.invalidateCursorRects(for: self) } }
    var style = AnnotationStyle() {
        didSet {
            applyStyleToSelection()
            if tool == .emoji { refreshCursor() }
        }
    }
    /// The emoji the Emoji tool puts down with each click, once one has been
    /// picked from the Mac's emoji picker.
    private(set) var stamp: String? {
        didSet { refreshCursor() }
    }
    /// Where the next emoji from the Mac's emoji picker also goes, in image
    /// space, if anywhere, and the screen rectangle the picker points at.
    private var emojiTarget: CGPoint?
    private var emojiAnchor: CGRect = .zero

    private(set) var selectedAnnotationID: UUID?
    /// Annotation being dragged out right now; not yet in the document.
    private var draft: Annotation?
    private var dragOrigin: CGPoint?
    private var movingAnnotation: Annotation?
    private var moveStartPoint: CGPoint?
    private var textEditor: NSTextField?
    private var editingAnnotationID: UUID?

    /// Points per image pixel.
    private(set) var zoom: CGFloat = 1

    init(document: EditorDocument) {
        self.document = document
        super.init(frame: CGRect(origin: .zero, size: document.pixelSize))
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        document.onChange = { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            self.delegate?.canvasViewDidChangeDocument(self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Geometry

    /// Where the image sits inside the view, in view points.
    var imageRect: CGRect {
        let size = document.pixelSize
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let effective = min(scale, maximumZoom)
        let drawn = CGSize(width: size.width * effective, height: size.height * effective)
        return CGRect(
            x: ((bounds.width - drawn.width) / 2).rounded(),
            y: ((bounds.height - drawn.height) / 2).rounded(),
            width: drawn.width, height: drawn.height
        )
    }

    /// Never magnify past 1 image pixel per device pixel — a screenshot blown up
    /// past its own resolution just looks broken.
    private var maximumZoom: CGFloat {
        1 / (window?.backingScaleFactor ?? 2)
    }

    private func imagePoint(from viewPoint: CGPoint) -> CGPoint {
        let rect = imageRect
        let scale = rect.width / document.pixelSize.width
        guard scale > 0 else { return .zero }
        return CGPoint(x: (viewPoint.x - rect.minX) / scale, y: (viewPoint.y - rect.minY) / scale)
    }

    private func viewRect(from imageRectangle: CGRect) -> CGRect {
        let rect = imageRect
        let scale = rect.width / document.pixelSize.width
        return CGRect(
            x: rect.minX + imageRectangle.minX * scale,
            y: rect.minY + imageRectangle.minY * scale,
            width: imageRectangle.width * scale,
            height: imageRectangle.height * scale
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let rect = imageRect
        NSImage(cgImage: document.composite, size: document.pixelSize).draw(
            in: rect, from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true, hints: nil
        )

        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = rect.width / document.pixelSize.width
        zoom = scale

        if let draft {
            context.saveGState()
            NSGraphicsContext.saveGraphicsState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: scale, y: scale)
            if draft.kind.isPixelEffect {
                drawEffectPlaceholder(draft)
            } else if draft.kind == .crop {
                drawCropPreview(draft)
            } else {
                AnnotationRenderer.draw(draft, in: context, imageSize: document.pixelSize)
            }
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }

        if let id = selectedAnnotationID,
           let annotation = document.annotations.first(where: { $0.id == id }) {
            drawSelectionChrome(around: viewRect(from: annotation.boundingBox))
        }
    }

    /// Blur/pixelate can't be previewed cheaply mid-drag, so show the footprint.
    private func drawEffectPlaceholder(_ annotation: Annotation) {
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(rect: annotation.rect).fill()
        let border = NSBezierPath(rect: annotation.rect)
        border.lineWidth = max(1, 2 / max(zoom, 0.0001))
        NSColor.white.setStroke()
        border.setLineDash([6, 4], count: 2, phase: 0)
        border.stroke()
    }

    private func drawCropPreview(_ annotation: Annotation) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        let mask = NSBezierPath(rect: CGRect(origin: .zero, size: document.pixelSize))
        mask.appendRect(annotation.rect)
        mask.windingRule = .evenOdd
        mask.fill()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: annotation.rect)
        border.lineWidth = max(1, 1 / max(zoom, 0.0001))
        border.stroke()
    }

    private func drawSelectionChrome(around rect: CGRect) {
        let path = NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2))
        path.lineWidth = 1
        NSColor.controlAccentColor.setStroke()
        path.setLineDash([4, 3], count: 2, phase: 0)
        path.stroke()
    }

    // MARK: - Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursorForTool())
    }

    private func cursorForTool() -> NSCursor {
        switch tool {
        case .select: return .arrow
        case .text: return .iBeam
        case .emoji: return stampCursor ?? .crosshair
        default: return .crosshair
        }
    }

    private func updateCursor() {
        cursorForTool().set()
    }

    /// For a change that is not the tool's: the cursor changes now only if
    /// the pointer is over the canvas.
    private func refreshCursor() {
        window?.invalidateCursorRects(for: self)
        guard let window, window.isKeyWindow,
              bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        updateCursor()
    }

    /// The stamp itself, at the size it lands (within reason), centred on
    /// the pointer as it will be on the image.
    private var stampCursor: NSCursor? {
        guard let stamp else { return nil }
        let scale = imageRect.width / document.pixelSize.width
        let size = Annotation(kind: .emoji, text: stamp, style: style).emojiSize * scale
        let image = AnnotationRenderer.emojiImage(stamp, size: min(max(size, 16), 96))
        return NSCursor(image: image, hotSpot: CGPoint(x: image.size.width / 2, y: image.size.height / 2))
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        commitTextEditing()
        let point = imagePoint(from: convert(event.locationInWindow, from: nil))

        switch tool {
        case .select:
            if let hit = document.annotation(at: point) {
                selectedAnnotationID = hit.id
                movingAnnotation = hit
                moveStartPoint = point
            } else {
                selectedAnnotationID = nil
            }
            needsDisplay = true

        case .text:
            var annotation = Annotation(kind: .text, rect: CGRect(origin: point, size: .zero), style: style)
            annotation.rect.size = AnnotationRenderer.measuredSize(for: annotation)
            document.add(annotation)
            selectedAnnotationID = annotation.id
            beginTextEditing(for: annotation)

        case .counter:
            let annotation = Annotation(
                kind: .counter, rect: CGRect(origin: point, size: .zero),
                style: style, counterValue: document.nextCounterValue
            )
            document.add(annotation)
            delegate?.canvasViewDidFinishPlacement(self)

        case .emoji:
            if let stamp {
                // Held, the stamp can be dragged into place before letting go.
                movingAnnotation = placeEmoji(stamp, at: point)
                moveStartPoint = point
            } else {
                chooseEmoji(at: point)
            }

        default:
            dragOrigin = point
            draft = makeDraft(kind: tool, from: point, to: point, constrained: false)
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = imagePoint(from: convert(event.locationInWindow, from: nil))

        if tool == .select || tool == .emoji, let original = movingAnnotation, let start = moveStartPoint {
            let moved = original.movedBy(dx: point.x - start.x, dy: point.y - start.y)
            // One checkpoint for the whole drag, not one per frame.
            document.replace(moved, checkpointing: false)
            return
        }

        guard let origin = dragOrigin else { return }
        if tool == .pen {
            draft?.points.append(point)
        } else {
            draft = makeDraft(
                kind: tool, from: origin, to: point,
                constrained: event.modifierFlags.contains(.shift)
            )
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = imagePoint(from: convert(event.locationInWindow, from: nil))

        if tool == .select {
            if let original = movingAnnotation, let start = moveStartPoint,
               point != start {
                // Re-apply through the undoable path now the drag has landed.
                let moved = original.movedBy(dx: point.x - start.x, dy: point.y - start.y)
                document.replace(original, checkpointing: false)
                document.replace(moved, checkpointing: true)
            }
            movingAnnotation = nil
            moveStartPoint = nil
            return
        }

        if tool == .emoji {
            // Undoing a stamp takes it away, wherever it was dragged.
            movingAnnotation = nil
            moveStartPoint = nil
            return
        }

        defer {
            draft = nil
            dragOrigin = nil
            needsDisplay = true
        }
        guard let draft else { return }

        if draft.kind == .crop {
            document.crop(to: draft.rect)
            delegate?.canvasViewDidFinishPlacement(self)
            return
        }
        guard isDraftSubstantial(draft) else { return }
        document.add(draft)
    }

    /// Opens the Mac's emoji picker (the one ⌃⌘Space or the Globe key
    /// brings up, with search) pointing at `anchor` on screen, or at `point`.
    /// What is picked becomes the stamp, and also lands at `point` if given.
    func chooseEmoji(at point: CGPoint? = nil, anchor: CGRect? = nil) {
        commitTextEditing()
        emojiTarget = point
        if let anchor {
            emojiAnchor = anchor
        } else {
            let size = document.pixelSize
            let spot = viewRect(from: CGRect(origin: point ?? CGPoint(x: size.width / 2, y: size.height / 2), size: .zero))
            emojiAnchor = window?.convertToScreen(convert(spot.insetBy(dx: -1, dy: -1), to: nil)) ?? .zero
        }
        window?.makeFirstResponder(self)
        NSApp.orderFrontCharacterPalette(nil)
    }

    /// Puts `emoji` centred on `point`, in image space.
    @discardableResult
    func placeEmoji(_ emoji: String, at point: CGPoint) -> Annotation {
        var annotation = Annotation(kind: .emoji, text: emoji, style: style)
        annotation.rect = AnnotationRenderer.emojiRect(for: annotation, centeredAt: point)
        document.add(annotation)
        return annotation
    }

    private func isDraftSubstantial(_ annotation: Annotation) -> Bool {
        if annotation.kind == .pen { return annotation.points.count > 1 }
        if annotation.kind.isRectangular {
            return annotation.rect.width >= 2 && annotation.rect.height >= 2
        }
        guard let first = annotation.points.first, let last = annotation.points.last else { return false }
        return hypot(last.x - first.x, last.y - first.y) >= 3
    }

    private func makeDraft(
        kind: ToolKind, from start: CGPoint, to end: CGPoint, constrained: Bool
    ) -> Annotation {
        var adjusted = end
        if constrained {
            if kind.isRectangular {
                let side = min(abs(end.x - start.x), abs(end.y - start.y))
                adjusted = CGPoint(
                    x: start.x + side * (end.x < start.x ? -1 : 1),
                    y: start.y + side * (end.y < start.y ? -1 : 1)
                )
            } else {
                // Snap lines and arrows to 45-degree increments.
                let dx = end.x - start.x, dy = end.y - start.y
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                let length = hypot(dx, dy)
                adjusted = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            }
        }

        var annotation = Annotation(kind: kind, style: style)
        if kind.isRectangular || kind == .crop {
            annotation.rect = CGRect(
                x: min(start.x, adjusted.x), y: min(start.y, adjusted.y),
                width: abs(adjusted.x - start.x), height: abs(adjusted.y - start.y)
            )
        } else if kind == .pen {
            annotation.points = [start]
        } else {
            annotation.points = [start, adjusted]
        }
        return annotation
    }

    // MARK: - Text editing

    private func beginTextEditing(for annotation: Annotation) {
        let field = NSTextField(frame: .zero)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.25)
        field.textColor = annotation.style.color
        field.font = NSFont.systemFont(ofSize: max(8, annotation.style.fontSize * zoom), weight: .semibold)
        field.stringValue = annotation.text
        field.focusRingType = .none
        field.target = self
        field.action = #selector(textFieldCommitted)

        let origin = viewRect(from: annotation.rect)
        field.frame = CGRect(
            x: origin.minX, y: origin.minY,
            width: max(120, origin.width + 120), height: max(origin.height, field.intrinsicContentSize.height)
        )
        addSubview(field)
        window?.makeFirstResponder(field)
        textEditor = field
        editingAnnotationID = annotation.id
    }

    @objc private func textFieldCommitted() {
        commitTextEditing()
        delegate?.canvasViewDidFinishPlacement(self)
    }

    /// Persist the inline editor's contents, or discard an empty annotation.
    func commitTextEditing() {
        guard let field = textEditor, let id = editingAnnotationID else { return }
        let value = field.stringValue
        textEditor = nil
        editingAnnotationID = nil
        field.removeFromSuperview()

        guard var annotation = document.annotations.first(where: { $0.id == id }) else { return }
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document.remove(id: id)
            selectedAnnotationID = nil
            return
        }
        annotation.text = value
        annotation.rect.size = AnnotationRenderer.measuredSize(for: annotation)
        document.replace(annotation)
    }

    // MARK: - Style and selection

    private func applyStyleToSelection() {
        guard let id = selectedAnnotationID,
              var annotation = document.annotations.first(where: { $0.id == id })
        else { return }
        annotation.style = style
        if annotation.kind == .text {
            annotation.rect.size = AnnotationRenderer.measuredSize(for: annotation)
        } else if annotation.kind == .emoji {
            annotation.rect = AnnotationRenderer.emojiRect(
                for: annotation, centeredAt: CGPoint(x: annotation.rect.midX, y: annotation.rect.midY)
            )
        }
        document.replace(annotation)
    }

    func deleteSelection() {
        guard let id = selectedAnnotationID else { return }
        document.remove(id: id)
        selectedAnnotationID = nil
        needsDisplay = true
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 51, 117: // Delete, Forward Delete
            deleteSelection()
        case 53: // Escape
            if selectedAnnotationID != nil {
                selectedAnnotationID = nil
                needsDisplay = true
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: - Emoji picker

/// Just enough of a text client for the Mac's emoji picker to hand its pick
/// over: there is no text here, only a place for the emoji to go.
extension CanvasView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        stamp = text
        if let emojiTarget { placeEmoji(text, at: emojiTarget) }
        emojiTarget = nil
        delegate?.canvasViewDidChooseStamp(self)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {}
    func unmarkText() {}
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { false }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if emojiAnchor != .zero { return emojiAnchor }
        let rect = viewRect(from: CGRect(x: document.pixelSize.width / 2, y: document.pixelSize.height / 2, width: 0, height: 0))
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}
