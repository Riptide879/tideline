import AppKit
import ScreenCaptureKit

/// Diagnostics: a PNG of one of Tideline's windows, for checking a layout
/// without someone looking at it. Uses Tideline's own Screen Recording grant
/// to capture just that window, or without one, draws the window's views.
enum Snapshot {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.gregg.tideline", isDirectory: true)

    @MainActor
    static func capture(_ window: NSWindow, name: String) async throws -> URL {
        // Capture fails while the screen is locked or asleep; drawing still works.
        let captured = ScreenCapturer.hasPermission ? try? await screen(window) : nil
        let png = captured ?? drawn(window)
        guard let png else { throw CaptureError.captureFailed("could not encode the image") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("snapshot-\(name).png")
        try png.write(to: file, options: .atomic)
        return file
    }

    /// The part of the screen around the windows numbered `ids`, drawn with
    /// only them and the desktop picture: other apps' windows stay out of it.
    @MainActor
    static func capture(around ids: [CGWindowID], margin: CGFloat, name: String) async throws -> URL {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targets = content.windows.filter { ids.contains($0.windowID) }
        guard let first = targets.first,
              let display = content.displays.first(where: { $0.frame.intersects(first.frame) }) else {
            throw CaptureError.captureFailed("the windows are not on screen")
        }
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        let wallpaper = content.windows.filter { window in
            let owner = window.owningApplication?.bundleIdentifier ?? ""
            return owner.localizedCaseInsensitiveContains("wallpaper") || owner == "com.apple.dock" && window.windowLayer == desktop
        }
        let area = targets.map(\.frame).reduce(first.frame) { $0.union($1) }
            .insetBy(dx: -margin, dy: -margin).intersection(display.frame)
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
        }
        let scale = screen?.backingScaleFactor ?? 2
        let config = SCStreamConfiguration()
        config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: wallpaper + targets), configuration: config
        )
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CaptureError.captureFailed("could not encode the image")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("snapshot-\(name).png")
        try png.write(to: file, options: .atomic)
        return file
    }

    /// A snapshot saved earlier, such as `settings-routines`, to mark up in
    /// the editor.
    static func saved(_ name: String) -> CGImage? {
        let file = folder.appendingPathComponent("snapshot-\(name).png")
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A stand-in screenshot for the editor: a light window with a few lines.
    static func sampleCapture() -> CGImage? {
        let size = CGSize(width: 1400, height: 800)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(srgbRed: 0.85, green: 0.86, blue: 0.9, alpha: 1))
        for row in 0..<6 {
            context.fill(CGRect(x: 120, y: 620 - CGFloat(row) * 80, width: CGFloat(1100 - row * 120), height: 28))
        }
        return context.makeImage()
    }

    @MainActor
    private static func drawn(_ window: NSWindow) -> Data? {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// Only `window`, rendered on its own: nothing behind it or beside it
    /// ends up in the picture.
    @MainActor
    private static func screen(_ window: NSWindow) async throws -> Data? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CaptureError.captureFailed("the window is not on screen")
        }
        let scale = window.backingScaleFactor
        let config = SCStreamConfiguration()
        config.width = Int(target.frame.width * scale)
        config.height = Int(target.frame.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config
        )
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
