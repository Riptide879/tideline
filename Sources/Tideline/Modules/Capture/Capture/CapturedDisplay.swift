import AppKit

/// A frozen snapshot of one display, plus the coordinate maths for turning a
/// selection drawn on screen into pixels of that snapshot.
///
/// Three coordinate spaces are in play and mixing them up is the classic source
/// of off-by-a-retina-factor bugs, so conversions live only here:
///
///  - **Global AppKit points** — `NSScreen.frame`. Origin is the bottom-left of
///    the *main* display, Y grows upward. Displays can sit at negative offsets.
///  - **Overlay view points** — an overlay window exactly covers one screen, so
///    its view bounds are `(0, 0, frame.width, frame.height)`, still Y-up.
///  - **Image pixels** — the captured `CGImage`. Origin is the *top-left*,
///    Y grows downward, and there are `scale` pixels per point.
struct CapturedDisplay {
    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let image: CGImage
    /// Backing scale: 2.0 on Retina, 1.0 on most external panels.
    let scale: CGFloat

    /// This display's rect in global AppKit points.
    var frame: CGRect { screen.frame }

    /// Convert a rect in overlay-view points (Y-up) to image pixels (Y-down).
    func pixelRect(fromViewRect rect: CGRect) -> CGRect {
        let flippedY = frame.height - rect.maxY
        return CGRect(
            x: rect.minX * scale,
            y: flippedY * scale,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    /// Convert a point in overlay-view points to image pixels.
    func pixelPoint(fromViewPoint point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale, y: (frame.height - point.y) * scale)
    }

    var pixelBounds: CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    /// Crop the frozen image to a selection drawn in overlay-view points.
    /// Returns nil if the selection lands outside the image or is sub-pixel.
    func crop(viewRect: CGRect) -> CGImage? {
        let clamped = pixelRect(fromViewRect: viewRect).integral.intersection(pixelBounds)
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }
        return image.cropping(to: clamped)
    }

    /// sRGB colour of a single pixel, for the magnifier readout.
    func color(atViewPoint point: CGPoint) -> NSColor? {
        let p = pixelPoint(fromViewPoint: point)
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard pixelBounds.contains(CGPoint(x: x, y: y)),
              let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))
        else { return nil }
        return NSBitmapImageRep(cgImage: cropped)
            .colorAt(x: 0, y: 0)?
            .usingColorSpace(.sRGB)
    }
}
