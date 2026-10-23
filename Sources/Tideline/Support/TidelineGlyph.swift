import AppKit

/// The app icon's sun and wave, drawn for small places: the menu bar and the
/// quick switcher. A template image, so macOS colours it for light and dark
/// menu bars, highlighting and the accent, like a system symbol.
enum TidelineGlyph {
    static func image(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.black.set()
            // The icon's coordinates (its 1024-point canvas), fitted to the
            // glyph's own bounds: x 220...804 including the wave's round ends,
            // y 380...672 from the top of the sun to the bottom of the wave.
            let scale = rect.width / 584
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                // Icon Composer's y runs downward; AppKit's upward.
                CGPoint(x: (x - 220) * scale, y: rect.midY - (y - 526) * scale)
            }

            let sun = NSBezierPath()
            let centre = point(512, 540)
            sun.move(to: point(352, 540))
            sun.appendArc(withCenter: centre, radius: 160 * scale, startAngle: 180, endAngle: 0, clockwise: true)
            sun.close()
            sun.fill()

            let wave = NSBezierPath()
            for i in 0...60 {
                let t = CGFloat(i) / 60
                let p = point(252 + t * 520, 618 - 22 * sin(t * 4 * .pi))
                if i == 0 { wave.move(to: p) } else { wave.line(to: p) }
            }
            wave.lineWidth = 64 * scale
            wave.lineCapStyle = .round
            wave.lineJoinStyle = .round
            wave.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tideline"
        return image
    }
}
