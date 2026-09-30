import AppKit

// Generates SuperApp's icon. Copied from Glimpse's generator, which also draws
// the Glimpse and EdgeSlide icons: SuperApp contains both, so its icon is the
// third member of that family rather than a new design.
//
// The squircle, its corner curvature, the margins, the glyph stroke weight and
// the gradient geometry are shared constants; only the hue and the glyph
// differ. See glimpse/tools/IconGen/ADDING-AN-ICON.md for the rules.
//
//   swift tools/IconGen/main.swift <superapp.icns> [contact-sheet.png]
//
// The contact sheet shows all three icons, large and at 128/64/32/16, which is
// the quickest way to check a change still reads at menu-bar size.

// MARK: - Shared geometry

enum Design {
    /// Fraction of the canvas the rounded body occupies. Apple's macOS grid puts
    /// the art in 824 of 1024 points.
    static let bodyScale: CGFloat = 0.805
    /// Superellipse exponent. 5 is very close to Apple's continuous corner.
    static let squircleExponent: CGFloat = 5
    /// Glyph stroke weight as a fraction of the canvas.
    static let strokeScale: CGFloat = 0.052
    /// The body is nudged up slightly to leave room for the drop shadow.
    static let bodyCenterY: CGFloat = 0.515
}

struct IconSpec {
    let name: String
    let topColor: NSColor
    let bottomColor: NSColor
    let drawGlyph: (CGContext, CGRect, CGFloat) -> Void
}

func rgb(_ hex: UInt32) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1
    )
}

// MARK: - Squircle

/// Apple-style continuous rounded square, as a superellipse.
/// A plain rounded rect has visible curvature breaks at the corners; this does not.
func squirclePath(in rect: CGRect, exponent: CGFloat = Design.squircleExponent) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    let cx = rect.midX, cy = rect.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / exponent)
        let y = cy + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / exponent)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

// MARK: - Glyphs
// Both glyphs are white line art at the same stroke weight, centred in the same
// box, so the two icons feel like one set.

/// Glimpse: selection-marquee corner brackets around a centre reticle —
/// "drag a region", which is the app's whole job.
func drawGlimpseGlyph(_ ctx: CGContext, _ box: CGRect, _ stroke: CGFloat) {
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(stroke)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let arm = box.width * 0.30
    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: box.minX, y: box.minY + arm), CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.minX + arm, y: box.minY)),
        (CGPoint(x: box.maxX - arm, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.minY + arm)),
        (CGPoint(x: box.maxX, y: box.maxY - arm), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.maxX - arm, y: box.maxY)),
        (CGPoint(x: box.minX + arm, y: box.maxY), CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY - arm)),
    ]
    for (start, corner, end) in corners {
        ctx.move(to: start)
        ctx.addLine(to: corner)
        ctx.addLine(to: end)
        ctx.strokePath()
    }

    // Centre dot: reads as a reticle at large sizes, and as weight at 16px.
    let r = stroke * 0.95
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: box.midX - r, y: box.midY - r, width: r * 2, height: r * 2))
}

/// EdgeSlide: two faders pinned to the left and right edges of the glyph box.
///
/// This deliberately mirrors Glimpse: that icon puts marks at the four corners,
/// this one puts them on the two side edges, at the same stroke weight. The
/// trackpad outline that used to frame this was dropped — at icon sizes it
/// closed into a blob and swallowed the control, and the frame was carrying no
/// meaning the two tracks do not already carry.
func drawEdgeSlideGlyph(_ ctx: CGContext, _ box: CGRect, _ stroke: CGFloat) {
    let trackW = stroke * 0.66
    let knobW = box.width * 0.36
    let knobH = stroke * 1.55
    let inset = box.width * 0.15
    let trackTop = box.maxY - box.height * 0.04
    let trackBottom = box.minY + box.height * 0.04

    ctx.setFillColor(NSColor.white.cgColor)

    // Left fader low, right fader high: asymmetry reads as "these move", where
    // two knobs at the same height would look like a static frame.
    for (x, knobCentreFraction) in [
        (box.minX + inset, CGFloat(0.34)),
        (box.maxX - inset, CGFloat(0.66)),
    ] {
        let track = CGRect(
            x: x - trackW / 2, y: trackBottom,
            width: trackW, height: trackTop - trackBottom
        )
        ctx.addPath(CGPath(
            roundedRect: track, cornerWidth: trackW / 2, cornerHeight: trackW / 2, transform: nil
        ))
        ctx.fillPath()

        let knobY = trackBottom + (trackTop - trackBottom) * knobCentreFraction - knobH / 2
        ctx.addPath(CGPath(
            roundedRect: CGRect(x: x - knobW / 2, y: knobY, width: knobW, height: knobH),
            cornerWidth: knobH / 2, cornerHeight: knobH / 2, transform: nil
        ))
        ctx.fillPath()
    }
}

/// SuperApp: a 2×2 grid of tiles, one of them lifted out of line, for the apps
/// it gathers into one place and the one it is installing.
///
/// Continues the family's positional logic: Glimpse claims the four corners,
/// EdgeSlide the two side edges; SuperApp fills the whole box, because it
/// holds the others. The tiles are positive shapes with real gaps between
/// them, which is what survives at 16px.
func drawSuperAppGlyph(_ ctx: CGContext, _ box: CGRect, _ stroke: CGFloat) {
    ctx.setFillColor(NSColor.white.cgColor)
    // Solid tiles carry more white than the other glyphs' strokes; a small
    // inset brings the visual weight back in line with the family.
    let box = box.insetBy(dx: box.width * 0.05, dy: box.height * 0.05)
    let gap = stroke * 1.15
    let side = (box.width - gap) / 2
    let lift = stroke * 0.55
    for row in 0..<2 {
        for column in 0..<2 {
            var tile = CGRect(
                x: box.minX + CGFloat(column) * (side + gap),
                y: box.minY + CGFloat(row) * (side + gap),
                width: side, height: side
            )
            // Top right: the one arriving. Smaller and nudged outward, so it
            // reads as separate from the other three at every size.
            if row == 1 && column == 1 {
                tile = tile.insetBy(dx: side * 0.09, dy: side * 0.09).offsetBy(dx: lift, dy: lift)
            }
            ctx.addPath(CGPath(
                roundedRect: tile, cornerWidth: tile.width * 0.26, cornerHeight: tile.width * 0.26,
                transform: nil
            ))
            ctx.fillPath()
        }
    }
}

// MARK: - Rendering

func renderIcon(_ spec: IconSpec, size: CGFloat) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
        bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
    )!

    let bodySide = size * Design.bodyScale
    let body = CGRect(
        x: (size - bodySide) / 2,
        y: size * Design.bodyCenterY - bodySide / 2,
        width: bodySide, height: bodySide
    )
    let path = squirclePath(in: body)

    // Soft drop shadow, as macOS icons carry.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.018),
        blur: size * 0.045,
        color: NSColor.black.withAlphaComponent(0.30).cgColor
    )
    ctx.addPath(path)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Body gradient.
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(
        colorsSpace: cs,
        colors: [spec.topColor.cgColor, spec.bottomColor.cgColor] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: body.midX, y: body.maxY),
        end: CGPoint(x: body.midX, y: body.minY),
        options: []
    )

    // Gentle top sheen, so the face is not flat.
    let sheen = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor.white.withAlphaComponent(0.22).cgColor,
            NSColor.white.withAlphaComponent(0).cgColor,
        ] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        sheen,
        start: CGPoint(x: body.midX, y: body.maxY),
        end: CGPoint(x: body.midX, y: body.midY + body.height * 0.05),
        options: []
    )
    ctx.restoreGState()

    // Hairline edge to keep the silhouette crisp on light backgrounds.
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.12).cgColor)
    ctx.setLineWidth(max(1, size * 0.004))
    ctx.strokePath()
    ctx.restoreGState()

    // Glyph.
    let glyphInset = bodySide * 0.25
    let glyphBox = body.insetBy(dx: glyphInset, dy: glyphInset)
    ctx.saveGState()
    drawGlyph(spec, ctx, glyphBox, size * Design.strokeScale)
    ctx.restoreGState()

    return ctx.makeImage()!
}

func drawGlyph(_ spec: IconSpec, _ ctx: CGContext, _ box: CGRect, _ stroke: CGFloat) {
    spec.drawGlyph(ctx, box, stroke)
}

func writePNG(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = CGSize(width: image.width, height: image.height)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

/// Build a .iconset directory and run iconutil over it.
func writeICNS(_ spec: IconSpec, to output: URL) {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("\(spec.name).iconset")
    try? FileManager.default.removeItem(at: tmp)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

    let variants: [(Int, Int)] = [ // (point size, scale)
        (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2),
        (256, 1), (256, 2), (512, 1), (512, 2),
    ]
    for (points, scale) in variants {
        let pixels = points * scale
        let name = scale == 1
            ? "icon_\(points)x\(points).png"
            : "icon_\(points)x\(points)@2x.png"
        writePNG(renderIcon(spec, size: CGFloat(pixels)), to: tmp.appendingPathComponent(name))
    }

    try? FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    task.arguments = ["-c", "icns", tmp.path, "-o", output.path]
    try! task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        FileHandle.standardError.write("iconutil failed for \(spec.name)\n".data(using: .utf8)!)
        exit(1)
    }
    try? FileManager.default.removeItem(at: tmp)
    print("wrote \(output.path)")
}

// MARK: - Specs

let glimpse = IconSpec(
    name: "Glimpse",
    topColor: rgb(0x9D7BFF),   // violet
    bottomColor: rgb(0x4634C9), // indigo
    drawGlyph: drawGlimpseGlyph
)

let edgeslide = IconSpec(
    name: "EdgeSlide",
    topColor: rgb(0x3DD9C0),   // teal
    bottomColor: rgb(0x0B6FC4), // blue
    drawGlyph: drawEdgeSlideGlyph
)

/// ~330°, magenta → berry: roughly 65° from Glimpse's violet and 60° from the
/// amber the guide reserves for a menu-bar utility, so all stay separable.
let superapp = IconSpec(
    name: "SuperApp",
    topColor: rgb(0xFF72B6),    // pink
    bottomColor: rgb(0xB0226E), // berry
    drawGlyph: drawSuperAppGlyph
)

// MARK: - Entry

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: main.swift <superapp.icns> [contact-sheet.png]")
    exit(2)
}
writeICNS(superapp, to: URL(fileURLWithPath: args[1]))

// Optional contact sheet, to eyeball the family at large and menu-bar sizes.
if args.count >= 3 {
    let family = [glimpse, edgeslide, superapp]
    let sheetW = 500 * family.count + 40, sheetH = 620
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
    )!
    ctx.setFillColor(rgb(0xF2F2F4).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
    // Dark strip, to check both Dock appearances.
    ctx.setFillColor(rgb(0x1C1C1E).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: 250))

    for (index, spec) in family.enumerated() {
        let x = 60 + index * 500
        ctx.draw(renderIcon(spec, size: 360), in: CGRect(x: x, y: 250, width: 360, height: 360))
        // Small sizes on the dark strip.
        var sx = x + 10
        for size in [128, 64, 32, 16] {
            ctx.draw(
                renderIcon(spec, size: CGFloat(size * 2)),
                in: CGRect(x: sx, y: 80, width: size, height: size)
            )
            sx += size + 28
        }
    }
    writePNG(ctx.makeImage()!, to: URL(fileURLWithPath: args[2]))
    print("wrote \(args[2])")
}
