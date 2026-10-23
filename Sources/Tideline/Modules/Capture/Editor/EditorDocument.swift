import AppKit

/// Flattens a base image plus its annotations into a single bitmap.
enum CompositeRenderer {
    static func render(base: CGImage, annotations: [Annotation]) -> CGImage? {
        let width = base.width, height = base.height
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgContext = CGContext(
                  data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                      | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }

        // Flip into image space (top-left origin, Y down) and tell AppKit about
        // it, so NSImage/NSString/NSBezierPath all draw the right way up.
        cgContext.translateBy(x: 0, y: CGFloat(height))
        cgContext.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: true)

        let size = CGSize(width: width, height: height)
        // `draw(in:from:operation:fraction:)` ignores the context's flipped flag,
        // which would render the screenshot upside-down. `respectFlipped:` is the
        // variant that honours it.
        NSImage(cgImage: base, size: size).draw(
            in: CGRect(origin: .zero, size: size), from: .zero,
            operation: .copy, fraction: 1, respectFlipped: true, hints: nil
        )
        for annotation in annotations {
            AnnotationRenderer.draw(annotation, in: cgContext, imageSize: size)
        }
        return cgContext.makeImage()
    }
}

/// The image being edited, its marks, and undo history.
///
/// Undo stores whole snapshots rather than inverse operations. Annotations are
/// small value types and `CGImage` is reference-counted, so a snapshot costs a
/// pointer plus a short array — cheap enough that correctness wins over
/// cleverness here.
final class EditorDocument {
    private struct Snapshot {
        var base: CGImage
        var annotations: [Annotation]
    }

    private(set) var base: CGImage
    private(set) var annotations: [Annotation] = []

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private let maximumHistory = 60

    private var cachedComposite: CGImage?

    /// Called whenever the rendered result changes.
    var onChange: (() -> Void)?

    init(base: CGImage) {
        self.base = base
    }

    var pixelSize: CGSize { CGSize(width: base.width, height: base.height) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Next number for the counter tool.
    var nextCounterValue: Int {
        (annotations.filter { $0.kind == .counter }.map(\.counterValue).max() ?? 0) + 1
    }

    /// The flattened image, rendered lazily and cached until something changes.
    var composite: CGImage {
        if let cachedComposite { return cachedComposite }
        let rendered = CompositeRenderer.render(base: base, annotations: annotations) ?? base
        cachedComposite = rendered
        return rendered
    }

    // MARK: - Mutation

    /// Snapshot current state so the next mutation can be undone.
    private func checkpoint() {
        undoStack.append(Snapshot(base: base, annotations: annotations))
        if undoStack.count > maximumHistory { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func invalidate() {
        cachedComposite = nil
        onChange?()
    }

    func add(_ annotation: Annotation) {
        checkpoint()
        annotations.append(annotation)
        invalidate()
    }

    func replace(_ annotation: Annotation, checkpointing: Bool = true) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        if checkpointing { checkpoint() }
        annotations[index] = annotation
        invalidate()
    }

    func remove(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
        invalidate()
    }

    func removeAll() {
        guard !annotations.isEmpty else { return }
        checkpoint()
        annotations.removeAll()
        invalidate()
    }

    /// Crop destructively: bake current annotations into the new base so marks
    /// outside the crop disappear along with the pixels they were on.
    func crop(to rect: CGRect) {
        let bounds = CGRect(origin: .zero, size: pixelSize)
        let target = rect.integral.intersection(bounds)
        guard target.width >= 1, target.height >= 1, target != bounds else { return }
        guard let flattened = CompositeRenderer.render(base: base, annotations: annotations),
              let cropped = flattened.cropping(to: target)
        else { return }

        checkpoint()
        base = cropped
        annotations.removeAll()
        invalidate()
    }

    /// Topmost annotation under a point, for the select tool.
    func annotation(at point: CGPoint) -> Annotation? {
        annotations.last { $0.contains(point) }
    }

    // MARK: - History

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(Snapshot(base: base, annotations: annotations))
        base = snapshot.base
        annotations = snapshot.annotations
        invalidate()
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(Snapshot(base: base, annotations: annotations))
        base = snapshot.base
        annotations = snapshot.annotations
        invalidate()
    }
}
