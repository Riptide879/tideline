import AppKit
import UniformTypeIdentifiers

enum ExportError: LocalizedError {
    case encodingFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "Could not encode the image."
        case .writeFailed(let reason): return "Could not save the image: \(reason)"
        }
    }
}

enum Exporter {

    // MARK: - Encoding

    static func data(from image: CGImage, format: ImageFormat, quality: Double) throws -> Data {
        let rep = NSBitmapImageRep(cgImage: image)
        // Without this the rep reports the CGImage's point size, and JPEG/PNG
        // metadata ends up describing a smaller image than the pixels provided.
        rep.size = CGSize(width: image.width, height: image.height)

        let properties: [NSBitmapImageRep.PropertyKey: Any] =
            format == .jpeg ? [.compressionFactor: quality] : [:]
        guard let data = rep.representation(
            using: format == .png ? .png : .jpeg, properties: properties
        ) else {
            throw ExportError.encodingFailed
        }
        return data
    }

    // MARK: - Clipboard

    /// Puts the image on the general pasteboard as both PNG and TIFF, so it
    /// pastes cleanly into apps that only understand one of them.
    static func copyToPasteboard(_ image: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var items: [NSPasteboard.PasteboardType: Data] = [:]
        if let png = try? data(from: image, format: .png, quality: 1) {
            items[.png] = png
        }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: image.width, height: image.height)
        if let tiff = rep.tiffRepresentation {
            items[.tiff] = tiff
        }
        guard !items.isEmpty else { return }
        pasteboard.declareTypes(Array(items.keys), owner: nil)
        for (type, payload) in items {
            pasteboard.setData(payload, forType: type)
        }
    }

    // MARK: - Files

    static func defaultFilename(format: ImageFormat, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Colons are path separators in Finder, so use dots for the time.
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(formatter.string(from: date)).\(format.fileExtension)"
    }

    @discardableResult
    static func write(
        _ image: CGImage, to url: URL, format: ImageFormat, quality: Double
    ) throws -> URL {
        let payload = try data(from: image, format: format, quality: quality)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try payload.write(to: url, options: .atomic)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        Log.export.info("Wrote \(url.lastPathComponent, privacy: .public)")
        return url
    }

    /// Write into the configured folder without prompting.
    @discardableResult
    static func autoSave(_ image: CGImage) throws -> URL {
        let prefs = CapturePreferences.shared
        let url = prefs.saveDirectory.appendingPathComponent(
            defaultFilename(format: prefs.imageFormat)
        )
        return try write(image, to: url, format: prefs.imageFormat, quality: prefs.jpegQuality)
    }

    /// Ask the user where to put it. Returns nil if they cancel.
    @MainActor
    static func runSavePanel(for image: CGImage, in window: NSWindow?) throws -> URL? {
        let prefs = CapturePreferences.shared
        let panel = NSSavePanel()
        panel.allowedContentTypes = [prefs.imageFormat == .png ? UTType.png : UTType.jpeg]
        panel.nameFieldStringValue = defaultFilename(format: prefs.imageFormat)
        panel.directoryURL = prefs.saveDirectory
        panel.canCreateDirectories = true

        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return nil }

        // Remember where they chose, so the next capture defaults there.
        prefs.saveDirectory = url.deletingLastPathComponent()
        let format: ImageFormat = url.pathExtension.lowercased() == "jpg"
            || url.pathExtension.lowercased() == "jpeg" ? .jpeg : .png
        return try write(image, to: url, format: format, quality: prefs.jpegQuality)
    }
}
