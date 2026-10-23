import AppKit

@MainActor
protocol SelectionViewDelegate: AnyObject {
    func selectionView(_ view: SelectionView, didCommit rect: CGRect)
    func selectionViewDidCancel(_ view: SelectionView)
    /// Fired when a drag starts here so sibling screens can clear their crosshairs.
    func selectionViewDidBeginDrag(_ view: SelectionView)
}

/// Draws the frozen screenshot, the dimming, and the rubber-band selection for
/// a single display. All geometry here is in view points (Y-up); conversion to
/// image pixels is delegated to `CapturedDisplay`.
final class SelectionView: NSView {
    weak var delegate: SelectionViewDelegate?

    private let display: CapturedDisplay
    private let backgroundImage: NSImage

    private var anchor: CGPoint?
    private var selection: CGRect = .zero
    private var isDragging = false
    private var cursorPoint: CGPoint?
    /// Set when another display owns the in-progress drag.
    private var isPassive = false

    private let dimAlpha: CGFloat = 0.45
    private let minimumSelection: CGFloat = 3

    // Magnifier geometry
    private let loupeSize: CGFloat = 132
    private let loupeZoom: CGFloat = 8
    private let loupeLabelHeight: CGFloat = 20

    init(display: CapturedDisplay) {
        self.display = display
        self.backgroundImage = NSImage(cgImage: display.image, size: display.frame.size)
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    func makePassive() {
        guard !isDragging else { return }
        isPassive = true
        cursorPoint = nil
        selection = .zero
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        backgroundImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)

        // Dim everything except the selection, in one even-odd fill.
        NSColor.black.withAlphaComponent(dimAlpha).setFill()
        let mask = NSBezierPath(rect: bounds)
        if !selection.isEmpty {
            mask.appendRect(selection)
        }
        mask.windingRule = .evenOdd
        mask.fill()

        if isPassive { return }

        if selection.isEmpty {
            drawCrosshair(in: context)
        } else {
            drawSelectionChrome()
            drawSizeReadout()
        }

        if CapturePreferences.shared.showMagnifier, !selection.isEmpty || !isDragging {
            drawMagnifier()
        }
    }

    private func drawCrosshair(in context: CGContext) {
        guard let point = cursorPoint else { return }
        context.saveGState()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        context.setLineWidth(1)
        context.setShouldAntialias(false)
        context.move(to: CGPoint(x: bounds.minX, y: point.y.rounded() + 0.5))
        context.addLine(to: CGPoint(x: bounds.maxX, y: point.y.rounded() + 0.5))
        context.move(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.minY))
        context.addLine(to: CGPoint(x: point.x.rounded() + 0.5, y: bounds.maxY))
        context.strokePath()
        context.restoreGState()
    }

    private func drawSelectionChrome() {
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()

        // Corner + edge handles, like a crop box.
        let handle: CGFloat = 6
        NSColor.white.setFill()
        for point in handlePoints(of: selection) {
            let r = CGRect(
                x: point.x - handle / 2, y: point.y - handle / 2,
                width: handle, height: handle
            )
            let path = NSBezierPath(ovalIn: r)
            NSColor.black.withAlphaComponent(0.35).setStroke()
            path.fill()
            path.lineWidth = 1
            path.stroke()
            NSColor.white.setFill()
        }
    }

    private func handlePoints(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.midY),
            CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }

    private func drawSizeReadout() {
        // Report pixels, not points — that is what ends up in the file.
        let pixels = display.pixelRect(fromViewRect: selection).integral
        let text = "\(Int(pixels.width)) x \(Int(pixels.height))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding: CGFloat = 6
        let boxSize = CGSize(width: size.width + padding * 2, height: size.height + padding)

        // Prefer just above the selection; flip inside when near the top edge.
        var origin = CGPoint(x: selection.minX, y: selection.maxY + 6)
        if origin.y + boxSize.height > bounds.maxY {
            origin.y = selection.maxY - boxSize.height - 6
        }
        origin.x = min(max(bounds.minX + 4, origin.x), bounds.maxX - boxSize.width - 4)

        let box = CGRect(origin: origin, size: boxSize)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(
            at: CGPoint(x: box.minX + padding, y: box.minY + padding / 2),
            withAttributes: attributes
        )
    }

    private func drawMagnifier() {
        guard let point = cursorPoint,
              let context = NSGraphicsContext.current?.cgContext
        else { return }

        let totalHeight = loupeSize + loupeLabelHeight
        var origin = CGPoint(x: point.x + 18, y: point.y - totalHeight - 18)
        // Keep the loupe on screen, flipping sides near the edges.
        if origin.x + loupeSize > bounds.maxX { origin.x = point.x - loupeSize - 18 }
        if origin.y < bounds.minY { origin.y = point.y + 18 }
        origin.x = min(max(bounds.minX + 4, origin.x), bounds.maxX - loupeSize - 4)
        origin.y = min(max(bounds.minY + 4, origin.y), bounds.maxY - totalHeight - 4)

        let frame = CGRect(x: origin.x, y: origin.y, width: loupeSize, height: totalHeight)
        let imageArea = CGRect(x: origin.x, y: origin.y + loupeLabelHeight, width: loupeSize, height: loupeSize)

        context.saveGState()
        let clip = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.85).setFill()
        clip.fill()
        clip.addClip()

        // Crop a small pixel window around the cursor and blow it up with
        // nearest-neighbour so individual pixels stay crisp.
        let pixelsAcross = (loupeSize / loupeZoom * display.scale).rounded()
        let centre = display.pixelPoint(fromViewPoint: point)
        let source = CGRect(
            x: (centre.x - pixelsAcross / 2).rounded(.down),
            y: (centre.y - pixelsAcross / 2).rounded(.down),
            width: pixelsAcross, height: pixelsAcross
        ).intersection(display.pixelBounds)

        if source.width >= 1, source.height >= 1,
           let cropped = display.image.cropping(to: source) {
            context.saveGState()
            context.interpolationQuality = .none
            // The context is Y-up but CGImage rows run top-down; draw flipped so
            // the loupe matches what is actually under the cursor.
            context.translateBy(x: imageArea.minX, y: imageArea.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(cropped, in: CGRect(origin: .zero, size: imageArea.size))
            context.restoreGState()
        }

        // Centre reticle over the exact pixel being sampled.
        context.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(1)
        let pixelBox = CGRect(
            x: imageArea.midX - loupeZoom / 2, y: imageArea.midY - loupeZoom / 2,
            width: loupeZoom, height: loupeZoom
        )
        context.stroke(pixelBox)
        context.restoreGState()

        NSColor.white.withAlphaComponent(0.25).setStroke()
        let outline = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        outline.lineWidth = 1
        outline.stroke()

        let colour = display.color(atViewPoint: point)
        let hex = colour.map {
            String(
                format: "#%02X%02X%02X",
                Int(($0.redComponent * 255).rounded()),
                Int(($0.greenComponent * 255).rounded()),
                Int(($0.blueComponent * 255).rounded())
            )
        } ?? "--"
        let label = hex
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        let labelSize = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(
            at: CGPoint(x: frame.midX - labelSize.width / 2, y: frame.minY + 4),
            withAttributes: attributes
        )
    }

    // MARK: - Tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // .activeAlways matters: the overlay is a non-activating utility window,
        // so .activeInKeyWindow would drop moves on secondary displays.
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    // MARK: - Mouse

    override func mouseMoved(with event: NSEvent) {
        cursorPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        isPassive = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPassive = false
        isDragging = true
        anchor = convert(event.locationInWindow, from: nil)
        selection = .zero
        delegate?.selectionViewDidBeginDrag(self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let current = convert(event.locationInWindow, from: nil)
        cursorPoint = current
        selection = Self.rect(from: anchor, to: current, square: event.modifierFlags.contains(.shift))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
        defer { anchor = nil }
        guard !selection.isEmpty,
              selection.width >= minimumSelection,
              selection.height >= minimumSelection
        else {
            // A stray click, not a selection.
            selection = .zero
            needsDisplay = true
            delegate?.selectionViewDidCancel(self)
            return
        }
        delegate?.selectionView(self, didCommit: selection)
    }

    override func rightMouseDown(with event: NSEvent) {
        delegate?.selectionViewDidCancel(self)
    }

    private static func rect(from a: CGPoint, to b: CGPoint, square: Bool) -> CGRect {
        var width = b.x - a.x
        var height = b.y - a.y
        if square {
            let side = min(abs(width), abs(height))
            width = side * (width < 0 ? -1 : 1)
            height = side * (height < 0 ? -1 : 1)
        }
        return CGRect(x: a.x, y: a.y, width: width, height: height).standardized
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // Escape
            delegate?.selectionViewDidCancel(self)
        case 36, 76: // Return, Enter
            if !selection.isEmpty { delegate?.selectionView(self, didCommit: selection) }
        case 0: // A — select the whole display
            if event.modifierFlags.contains(.command) {
                selection = bounds
                needsDisplay = true
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        delegate?.selectionViewDidCancel(self)
    }
}
