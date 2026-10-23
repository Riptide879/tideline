import AppKit
import ScreenCaptureKit

/// Diagnostics: a PNG of one of Tideline's windows as it looks on screen,
/// blur and all, for checking a layout without someone looking at it. Uses
/// Tideline's own Screen Recording grant, or without one, the window's views
/// drawn by themselves (no blur behind them).
enum Snapshot {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.gregg.tideline", isDirectory: true)

    @MainActor
    static func capture(_ window: NSWindow, name: String) async throws -> URL {
        let png = ScreenCapturer.hasPermission ? try await screen(window) : drawn(window)
        guard let png else { throw CaptureError.captureFailed("could not encode the image") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("snapshot-\(name).png")
        try png.write(to: file, options: .atomic)
        return file
    }

    @MainActor
    private static func drawn(_ window: NSWindow) -> Data? {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    @MainActor
    private static func screen(_ window: NSWindow) async throws -> Data? {
        guard let screen = window.screen, let displayID = screen.displayID else { throw CaptureError.noDisplays }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw CaptureError.noDisplays }

        // The window plus a margin for its shadow, in the display's points
        // with the origin at the top left.
        let frame = window.frame.insetBy(dx: -24, dy: -24)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                                   width: frame.width, height: frame.height)
        config.width = Int(frame.width * screen.backingScaleFactor)
        config.height = Int(frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config
        )
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
