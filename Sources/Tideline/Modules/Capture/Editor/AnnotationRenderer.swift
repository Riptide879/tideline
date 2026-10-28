import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Blur / pixelate, applied to a rectangle of already-rendered pixels.
enum PixelEffect {
    // One shared GPU context; creating these per call is expensive.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// - Parameter rect: region in image space (top-left origin, Y-down, pixels).
    static func apply(
        _ kind: ToolKind, to image: CGImage, in rect: CGRect, strength: CGFloat
    ) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // CoreImage is Y-up, the annotation model is Y-down.
        let flipped = CGRect(
            x: rect.minX, y: CGFloat(image.height) - rect.maxY,
            width: rect.width, height: rect.height
        ).integral.intersection(bounds)
        guard flipped.width >= 1, flipped.height >= 1 else { return nil }

        let source = CIImage(cgImage: image).cropped(to: flipped)
        // Clamping first stops the blur from sampling transparent black outside
        // the crop, which otherwise darkens the edges of the blurred patch.
        let clamped = source.clampedToExtent()

        let effected: CIImage
        switch kind {
        case .blur:
            effected = clamped.applyingFilter(
                "CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, strength)]
            )
        case .pixelate:
            effected = clamped.applyingFilter(
                "CIPixellate",
                parameters: [
                    kCIInputCenterKey: CIVector(x: flipped.midX, y: flipped.midY),
                    kCIInputScaleKey: max(2, strength),
                ]
            )
        default:
            return nil
        }

        return ciContext.createCGImage(effected.cropped(to: flipped), from: flipped)
    }
}

/// Draws annotations into the current `NSGraphicsContext`.
///
/// Callers must have the context set up in **image space**: flipped so the
/// origin is top-left with Y growing down, units in image pixels. Both the live
/// canvas and the exporter satisfy that, which is why a saved file matches the
/// preview exactly.
enum AnnotationRenderer {

    static func draw(_ annotation: Annotation, in cgContext: CGContext, imageSize: CGSize) {
        switch annotation.kind {
        case .blur, .pixelate:
            drawPixelEffect(annotation, in: cgContext, imageSize: imageSize)
        case .pen:
            drawPen(annotation)
        case .line:
            drawLine(annotation)
        case .arrow:
            drawArrow(annotation)
        case .rectangle:
            drawRectangle(annotation)
        case .ellipse:
            drawEllipse(annotation)
        case .highlight:
            drawHighlight(annotation)
        case .text:
            drawText(annotation)
        case .counter:
            drawCounter(annotation)
        case .emoji:
            drawEmoji(annotation)
        case .select, .crop:
            break // not persisted as marks
        }
    }

    // MARK: - Pixel effects

    private static func drawPixelEffect(
        _ annotation: Annotation, in cgContext: CGContext, imageSize: CGSize
    ) {
        // Snapshot what has been composited so far, so a blur placed on top of
        // an arrow blurs the arrow too.
        guard let snapshot = cgContext.makeImage(),
              let effected = PixelEffect.apply(
                  annotation.kind, to: snapshot,
                  in: annotation.rect.integral, strength: annotation.style.effectStrength
              )
        else { return }
        NSImage(cgImage: effected, size: annotation.rect.integral.size).draw(
            in: annotation.rect.integral, from: .zero,
            operation: .copy, fraction: 1, respectFlipped: true, hints: nil
        )
    }

    // MARK: - Strokes

    private static func drawPen(_ annotation: Annotation) {
        guard annotation.points.count > 1 else {
            // A single tap with the pen still deserves a dot.
            if let point = annotation.points.first {
                annotation.style.color.setFill()
                let r = annotation.style.lineWidth / 2
                NSBezierPath(
                    ovalIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2)
                ).fill()
            }
            return
        }
        let path = NSBezierPath()
        path.lineWidth = annotation.style.lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: annotation.points[0])
        // Quadratic smoothing through midpoints keeps fast strokes from looking
        // like polylines.
        for i in 1..<annotation.points.count - 1 {
            let current = annotation.points[i]
            let next = annotation.points[i + 1]
            let mid = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.curve(to: mid, controlPoint1: current, controlPoint2: current)
        }
        path.line(to: annotation.points[annotation.points.count - 1])
        annotation.style.color.setStroke()
        path.stroke()
    }

    private static func drawLine(_ annotation: Annotation) {
        guard annotation.points.count >= 2 else { return }
        let path = NSBezierPath()
        path.lineWidth = annotation.style.lineWidth
        path.lineCapStyle = .round
        path.move(to: annotation.points[0])
        path.line(to: annotation.points[annotation.points.count - 1])
        annotation.style.color.setStroke()
        path.stroke()
    }

    private static func drawArrow(_ annotation: Annotation) {
        guard annotation.points.count >= 2 else { return }
        let start = annotation.points[0]
        let end = annotation.points[annotation.points.count - 1]
        let width = annotation.style.lineWidth
        let dx = end.x - start.x, dy = end.y - start.y
        let length = sqrt(dx * dx + dy * dy)
        guard length > 0.5 else { return }

        let headLength = min(max(width * 3.5, 12), length)
        let headWidth = headLength * 0.62
        let ux = dx / length, uy = dy / length
        // Stop the shaft inside the head so the tip stays sharp.
        let shaftEnd = CGPoint(x: end.x - ux * headLength * 0.85, y: end.y - uy * headLength * 0.85)

        annotation.style.color.setStroke()
        let shaft = NSBezierPath()
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        shaft.move(to: start)
        shaft.line(to: shaftEnd)
        shaft.stroke()

        let base = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)
        let normal = CGPoint(x: -uy, y: ux)
        let head = NSBezierPath()
        head.move(to: end)
        head.line(to: CGPoint(x: base.x + normal.x * headWidth / 2, y: base.y + normal.y * headWidth / 2))
        head.line(to: CGPoint(x: base.x - normal.x * headWidth / 2, y: base.y - normal.y * headWidth / 2))
        head.close()
        annotation.style.color.setFill()
        head.fill()
    }

    // MARK: - Shapes

    private static func drawRectangle(_ annotation: Annotation) {
        let path = NSBezierPath(rect: annotation.rect)
        paint(path, with: annotation.style)
    }

    private static func drawEllipse(_ annotation: Annotation) {
        let path = NSBezierPath(ovalIn: annotation.rect)
        paint(path, with: annotation.style)
    }

    private static func drawHighlight(_ annotation: Annotation) {
        // Deliberately alpha compositing rather than multiply: multiply reads as
        // a highlighter on light documents but collapses to a black redaction bar
        // over a dark-mode screenshot. A translucent wash keeps text legible on
        // both.
        annotation.style.color.withAlphaComponent(0.35).setFill()
        NSBezierPath(rect: annotation.rect).fill()
    }

    private static func paint(_ path: NSBezierPath, with style: AnnotationStyle) {
        if style.isFilled {
            style.color.withAlphaComponent(0.35).setFill()
            path.fill()
        }
        path.lineWidth = style.lineWidth
        style.color.setStroke()
        path.stroke()
    }

    // MARK: - Text and counters

    static func textAttributes(for style: AnnotationStyle) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: style.fontSize, weight: .semibold),
            .foregroundColor: style.color,
        ]
    }

    /// Size a text annotation's box to its content.
    static func measuredSize(for annotation: Annotation) -> CGSize {
        let text = annotation.text.isEmpty ? " " : annotation.text
        let size = (text as NSString).size(withAttributes: textAttributes(for: annotation.style))
        return CGSize(width: ceil(size.width) + 4, height: ceil(size.height) + 2)
    }

    private static func drawText(_ annotation: Annotation) {
        guard !annotation.text.isEmpty else { return }
        (annotation.text as NSString).draw(
            at: annotation.rect.origin, withAttributes: textAttributes(for: annotation.style)
        )
    }

    // MARK: - Emoji

    static func emojiAttributes(size: CGFloat) -> [NSAttributedString.Key: Any] {
        // Apple Color Emoji first; the text system falls back for anything
        // it lacks, such as a symbol typed into the picker.
        [.font: NSFont(name: "Apple Color Emoji", size: size) ?? NSFont.systemFont(ofSize: size)]
    }

    /// `emoji` alone, as for a cursor or a button.
    static func emojiImage(_ emoji: String, size: CGFloat) -> NSImage {
        let attributes = emojiAttributes(size: size)
        let extent = (emoji as NSString).size(withAttributes: attributes)
        return NSImage(size: CGSize(width: ceil(extent.width), height: ceil(extent.height)), flipped: false) { _ in
            (emoji as NSString).draw(at: .zero, withAttributes: attributes)
            return true
        }
    }

    /// The box an emoji occupies when centred on `center`, in image space.
    static func emojiRect(for annotation: Annotation, centeredAt center: CGPoint) -> CGRect {
        let size = (annotation.text as NSString).size(withAttributes: emojiAttributes(size: annotation.emojiSize))
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: ceil(size.width), height: ceil(size.height))
    }

    private static func drawEmoji(_ annotation: Annotation) {
        guard !annotation.text.isEmpty else { return }
        (annotation.text as NSString).draw(
            at: annotation.rect.origin, withAttributes: emojiAttributes(size: annotation.emojiSize)
        )
    }

    private static func drawCounter(_ annotation: Annotation) {
        let diameter = annotation.counterDiameter
        let box = CGRect(
            x: annotation.rect.minX - diameter / 2, y: annotation.rect.minY - diameter / 2,
            width: diameter, height: diameter
        )
        annotation.style.color.setFill()
        NSBezierPath(ovalIn: box).fill()

        let label = "\(annotation.counterValue)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: diameter * 0.55, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(
            at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
            withAttributes: attributes
        )
    }
}
