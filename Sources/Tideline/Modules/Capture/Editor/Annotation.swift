import AppKit

enum ToolKind: String, CaseIterable {
    case select, pen, line, arrow, rectangle, ellipse, highlight, text, counter, emoji, blur, pixelate, crop

    var symbolName: String {
        switch self {
        case .select: return "arrow.up.left"
        case .pen: return "pencil.tip"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .highlight: return "highlighter"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .emoji: return "face.smiling"
        case .blur: return "drop.halffull"
        case .pixelate: return "square.grid.3x3.fill"
        case .crop: return "crop"
        }
    }

    var title: String {
        switch self {
        case .select: return "Select"
        case .pen: return "Draw"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .highlight: return "Highlight"
        case .text: return "Text"
        case .counter: return "Counter"
        case .emoji: return "Emoji"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .crop: return "Crop"
        }
    }

    /// Tools that are defined by dragging out a rectangle.
    var isRectangular: Bool {
        switch self {
        case .rectangle, .ellipse, .highlight, .blur, .pixelate, .crop: return true
        default: return false
        }
    }

    /// Tools placed with a single click rather than a drag.
    var isClickPlaced: Bool {
        self == .text || self == .counter || self == .emoji
    }

    /// Tools whose appearance comes from the underlying pixels, so they need a
    /// placeholder while being dragged instead of a live preview.
    var isPixelEffect: Bool {
        self == .blur || self == .pixelate
    }
}

struct AnnotationStyle: Equatable {
    var color: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var isFilled: Bool = false
    var fontSize: CGFloat = 28
    /// Blur radius / pixelate cell size, in image pixels.
    var effectStrength: CGFloat = 12
}

/// Persisted so a new capture opens with whatever the user last drew with.
///
/// `NSColor` is not `Codable`, and it cannot be asked for its components until
/// it has been converted to a concrete colour space — the system colours used by
/// the palette are dynamic and would trap on `redComponent`.
extension AnnotationStyle: Codable {
    private enum CodingKeys: String, CodingKey {
        case red, green, blue, alpha, lineWidth, isFilled, fontSize, effectStrength
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        color = NSColor(
            srgbRed: try values.decode(CGFloat.self, forKey: .red),
            green: try values.decode(CGFloat.self, forKey: .green),
            blue: try values.decode(CGFloat.self, forKey: .blue),
            alpha: try values.decode(CGFloat.self, forKey: .alpha)
        )
        lineWidth = try values.decode(CGFloat.self, forKey: .lineWidth)
        isFilled = try values.decode(Bool.self, forKey: .isFilled)
        fontSize = try values.decode(CGFloat.self, forKey: .fontSize)
        effectStrength = try values.decode(CGFloat.self, forKey: .effectStrength)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        let srgb = color.usingColorSpace(.sRGB)
            ?? NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        try values.encode(srgb.redComponent, forKey: .red)
        try values.encode(srgb.greenComponent, forKey: .green)
        try values.encode(srgb.blueComponent, forKey: .blue)
        try values.encode(srgb.alphaComponent, forKey: .alpha)
        try values.encode(lineWidth, forKey: .lineWidth)
        try values.encode(isFilled, forKey: .isFilled)
        try values.encode(fontSize, forKey: .fontSize)
        try values.encode(effectStrength, forKey: .effectStrength)
    }

    /// Compare by appearance, for matching a style back to a palette swatch.
    func matchesColor(_ other: NSColor) -> Bool {
        guard let a = color.usingColorSpace(.sRGB),
              let b = other.usingColorSpace(.sRGB) else { return false }
        let tolerance: CGFloat = 0.01
        return abs(a.redComponent - b.redComponent) < tolerance
            && abs(a.greenComponent - b.greenComponent) < tolerance
            && abs(a.blueComponent - b.blueComponent) < tolerance
    }
}

/// One editable mark on the screenshot.
///
/// All geometry is in **image space**: pixels of the base image, origin
/// top-left, Y growing downward. The canvas converts from view points on the
/// way in, so everything downstream — hit testing, rendering, export — shares
/// one space and stays correct at any zoom level.
struct Annotation: Identifiable, Equatable {
    let id: UUID
    var kind: ToolKind
    var rect: CGRect
    /// Freehand path points; also the two endpoints for line/arrow.
    var points: [CGPoint]
    var text: String
    var style: AnnotationStyle
    var counterValue: Int

    init(
        id: UUID = UUID(),
        kind: ToolKind,
        rect: CGRect = .zero,
        points: [CGPoint] = [],
        text: String = "",
        style: AnnotationStyle = AnnotationStyle(),
        counterValue: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.points = points
        self.text = text
        self.style = style
        self.counterValue = counterValue
    }

    /// Bounding box used for hit testing and selection handles.
    var boundingBox: CGRect {
        switch kind {
        case .pen, .line, .arrow:
            guard let first = points.first else { return rect }
            var box = CGRect(origin: first, size: .zero)
            for point in points.dropFirst() {
                box = box.union(CGRect(origin: point, size: .zero))
            }
            return box.insetBy(dx: -style.lineWidth, dy: -style.lineWidth)
        case .text:
            return rect
        case .counter:
            let d = counterDiameter
            return CGRect(x: rect.minX - d / 2, y: rect.minY - d / 2, width: d, height: d)
        default:
            return rect
        }
    }

    var counterDiameter: CGFloat { max(24, style.fontSize * 1.6) }

    /// Emoji read as stamps, so they are drawn larger than text of the same weight.
    var emojiSize: CGFloat { max(24, style.fontSize * 2) }

    func contains(_ point: CGPoint) -> Bool {
        boundingBox.insetBy(dx: -4, dy: -4).contains(point)
    }

    func movedBy(dx: CGFloat, dy: CGFloat) -> Annotation {
        var copy = self
        copy.rect = rect.offsetBy(dx: dx, dy: dy)
        copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.id == rhs.id && lhs.rect == rhs.rect && lhs.points == rhs.points
            && lhs.text == rhs.text && lhs.style == rhs.style
            && lhs.counterValue == rhs.counterValue && lhs.kind == rhs.kind
    }
}
