import AppKit
import SuperAppCore

/// Browser icons: the ones dropped onto a browser in Settings, and the ones the
/// manifest points at in its repository.
///
/// Everything is stored as `.icns`, because that is what a launcher app's
/// bundle needs. Other image types are converted on the way in.
enum IconStore {
    enum IconError: LocalizedError {
        case unreadable(String)
        case conversionFailed(String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(name): return "\(name) is not an image SuperApp can read."
            case let .conversionFailed(detail): return "Could not convert the icon: \(detail)"
            }
        }
    }

    static let acceptedExtensions = ["icns", "png", "jpg", "jpeg", "tiff", "heic", "gif", "app"]

    // MARK: Custom icons

    static func customIconURL(for bundleID: String) -> URL? {
        let url = customPath(for: bundleID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Stores `source` as the icon for `bundleID`. An `.app` contributes its own
    /// icon, which is handy for giving a launcher the real browser's icon.
    @discardableResult
    static func importIcon(from source: URL, for bundleID: String) throws -> URL {
        let destination = customPath(for: bundleID)
        Paths.ensure(Paths.customIcons)
        try writeICNS(from: source, to: destination)
        Log.browsers.info("Custom icon for \(bundleID, privacy: .public) from \(source.lastPathComponent, privacy: .public)")
        return destination
    }

    static func removeCustomIcon(for bundleID: String) {
        try? FileManager.default.removeItem(at: customPath(for: bundleID))
    }

    private static func customPath(for bundleID: String) -> URL {
        Paths.customIcons.appendingPathComponent("\(bundleID.lowercased()).icns")
    }

    // MARK: Manifest icons

    /// The cached copy of an icon the manifest references, if already fetched.
    static func cachedManifestIcon(for reference: URL) -> URL? {
        let url = manifestPath(for: reference)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Fetches (or, for a local manifest, reads) an icon the manifest points at
    /// and caches it as `.icns`.
    /// Fetches the icon if it changed since it was cached, and reports whether
    /// it did. The cached copy's ETag rides along, so an unchanged icon costs
    /// a 304, and an icon replaced in the repository under the same name is
    /// picked up on the next sync. Icons on GitHub are read through the same
    /// API as the manifest, which, unlike the raw host, is never minutes stale.
    @discardableResult
    static func fetchManifestIcon(_ reference: URL) async throws -> Bool {
        let destination = manifestPath(for: reference)
        let tagFile = destination.appendingPathExtension("etag")
        Paths.ensure(Paths.manifestIcons)
        let scratch = try Paths.makeScratchDirectory("icon")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let local: URL
        var etag: String?
        if reference.isFileURL {
            // A local manifest's icons are re-read every time, so an edit shows up.
            local = reference
        } else {
            var request = ManifestStore.request(for: reference)
            if FileManager.default.fileExists(atPath: destination.path),
               let cachedTag = try? String(contentsOf: tagFile, encoding: .utf8) {
                request.setValue(cachedTag, forHTTPHeaderField: "If-None-Match")
            }
            // Icons sit next to the manifest, so a private repo needs the same credential.
            await GitHubAuth.authorize(&request)
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            if http?.statusCode == 304 { return false }
            guard http?.statusCode == 200 else {
                throw URLError(.badServerResponse, userInfo: [NSURLErrorFailingURLErrorKey: reference])
            }
            etag = http?.value(forHTTPHeaderField: "ETag")
            local = scratch.appendingPathComponent(reference.lastPathComponent)
            try data.write(to: local)
        }
        let before = try? Data(contentsOf: destination)
        try writeICNS(from: local, to: destination)
        if let etag { try? etag.write(to: tagFile, atomically: true, encoding: .utf8) }
        return before != (try? Data(contentsOf: destination))
    }

    /// Stable file name per URL, keeping the original name readable.
    private static func manifestPath(for reference: URL) -> URL {
        let base = reference.deletingPathExtension().lastPathComponent
        var hash = UInt64(14695981039346656037)
        for byte in reference.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return Paths.manifestIcons.appendingPathComponent("\(base)-\(String(hash, radix: 36)).icns")
    }

    // MARK: Conversion

    static func writeICNS(from source: URL, to destination: URL) throws {
        let ext = source.pathExtension.lowercased()
        if ext == "icns" {
            guard NSImage(contentsOf: source) != nil else { throw IconError.unreadable(source.lastPathComponent) }
            try replace(destination, with: source, copy: true)
            return
        }

        let image: NSImage
        if ext == "app" {
            // The app's own .icns is the original artwork at full size.
            if let icns = bundledICNS(of: source) {
                try replace(destination, with: icns, copy: true)
                return
            }
            // Icon Services hands back a dashed placeholder when asked off the
            // main thread, so ask on it.
            image = Thread.isMainThread
                ? NSWorkspace.shared.icon(forFile: source.path)
                : DispatchQueue.main.sync { NSWorkspace.shared.icon(forFile: source.path) }
        } else {
            guard let loaded = NSImage(contentsOf: source) else { throw IconError.unreadable(source.lastPathComponent) }
            image = loaded
        }

        let scratch = try Paths.makeScratchDirectory("iconset")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let iconset = scratch.appendingPathComponent("icon.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                guard let png = pngData(image, pixels: points * scale) else {
                    throw IconError.conversionFailed("could not render \(points * scale)px")
                }
                try png.write(to: iconset.appendingPathComponent(name))
            }
        }

        let output = scratch.appendingPathComponent("icon.icns")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
        let errors = Pipe()
        task.standardError = errors
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw IconError.conversionFailed(detail.isEmpty ? "iconutil exited \(task.terminationStatus)" : detail)
        }
        try replace(destination, with: output, copy: false)
    }

    /// The `.icns` an app names in `CFBundleIconFile`, if it ships one. Apps
    /// whose icon exists only in an asset catalog return nil.
    private static func bundledICNS(of app: URL) -> URL? {
        guard var name = AppLocator.info(of: app)?["CFBundleIconFile"] as? String else { return nil }
        if (name as NSString).pathExtension.isEmpty { name += ".icns" }
        let url = app.appendingPathComponent("Contents/Resources").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Draws the image into a square canvas, keeping its aspect ratio, so a
    /// non-square logo is centred rather than stretched.
    private static func pngData(_ image: NSImage, pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: pixels, height: pixels)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let size = image.size
        let scale = min(CGFloat(pixels) / max(size.width, 1), CGFloat(pixels) / max(size.height, 1))
        let drawn = NSSize(width: size.width * scale, height: size.height * scale)
        let rect = NSRect(
            x: (CGFloat(pixels) - drawn.width) / 2, y: (CGFloat(pixels) - drawn.height) / 2,
            width: drawn.width, height: drawn.height
        )
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        context.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }

    private static func replace(_ destination: URL, with source: URL, copy: Bool) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        if copy {
            try fm.copyItem(at: source, to: destination)
        } else {
            try fm.moveItem(at: source, to: destination)
        }
    }
}
