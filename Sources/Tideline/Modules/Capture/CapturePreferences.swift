import AppKit

enum ImageFormat: String, CaseIterable, Codable {
    case png, jpeg

    var fileExtension: String { self == .png ? "png" : "jpg" }
    var displayName: String { self == .png ? "PNG" : "JPEG" }
}

/// Thin, typed wrapper over `UserDefaults`.
final class CapturePreferences {
    static let shared = CapturePreferences()

    /// Prefixed so the capture keys cannot collide with other modules in the
    /// shared Tideline defaults domain. `LegacyImport` maps Glimpse's
    /// unprefixed keys onto these.
    enum Key {
        static let hotKey = "capture.hotKey"
        static let saveDirectory = "capture.saveDirectory"
        static let imageFormat = "capture.imageFormat"
        static let jpegQuality = "capture.jpegQuality"
        static let autoSave = "capture.autoSaveEveryCapture"
        static let copyOnSave = "capture.copyToClipboardOnSave"
        static let showMagnifier = "capture.showMagnifier"
        static let lastTool = "capture.lastTool"
        static let lastStyle = "capture.lastStyle"
        static let recentEmoji = "capture.recentEmoji"
    }

    private let defaults = UserDefaults.standard

    private init() {
        defaults.register(defaults: [
            Key.imageFormat: ImageFormat.png.rawValue,
            Key.jpegQuality: 0.9,
            Key.autoSave: false,
            Key.copyOnSave: true,
            Key.showMagnifier: true,
        ])
    }

    var captureHotKey: KeyCombo {
        get {
            guard let data = defaults.data(forKey: Key.hotKey),
                  let combo = try? JSONDecoder().decode(KeyCombo.self, from: data),
                  combo.isValid, !KeyCombo.reserved.contains(combo)
            else { return .defaultCapture }
            return combo
        }
        set {
            guard newValue.isValid, !KeyCombo.reserved.contains(newValue),
                  let data = try? JSONEncoder().encode(newValue)
            else { return }
            defaults.set(data, forKey: Key.hotKey)
        }
    }

    var saveDirectory: URL {
        get {
            if let path = defaults.string(forKey: Key.saveDirectory) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return FileManager.default
                .urls(for: .picturesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Screenshots", isDirectory: true)
                ?? FileManager.default.homeDirectoryForCurrentUser
        }
        set { defaults.set(newValue.path, forKey: Key.saveDirectory) }
    }

    var imageFormat: ImageFormat {
        get { ImageFormat(rawValue: defaults.string(forKey: Key.imageFormat) ?? "") ?? .png }
        set { defaults.set(newValue.rawValue, forKey: Key.imageFormat) }
    }

    var jpegQuality: Double {
        get { defaults.double(forKey: Key.jpegQuality) }
        set { defaults.set(newValue, forKey: Key.jpegQuality) }
    }

    var autoSaveEveryCapture: Bool {
        get { defaults.bool(forKey: Key.autoSave) }
        set { defaults.set(newValue, forKey: Key.autoSave) }
    }

    var copyToClipboardOnSave: Bool {
        get { defaults.bool(forKey: Key.copyOnSave) }
        set { defaults.set(newValue, forKey: Key.copyOnSave) }
    }

    var showMagnifier: Bool {
        get { defaults.bool(forKey: Key.showMagnifier) }
        set { defaults.set(newValue, forKey: Key.showMagnifier) }
    }

    /// The tool the user last picked, so the next capture opens on it rather
    /// than resetting to Select every time.
    var lastTool: ToolKind {
        get { ToolKind(rawValue: defaults.string(forKey: Key.lastTool) ?? "") ?? .select }
        set { defaults.set(newValue.rawValue, forKey: Key.lastTool) }
    }

    /// Emoji placed most recently first; the first is what the Emoji tool
    /// places until another is picked.
    var recentEmoji: [String] {
        get { defaults.stringArray(forKey: Key.recentEmoji) ?? [] }
        set { defaults.set(Array(newValue.prefix(8)), forKey: Key.recentEmoji) }
    }

    /// Colour, stroke weight and the rest, carried over between captures.
    var lastStyle: AnnotationStyle {
        get {
            guard let data = defaults.data(forKey: Key.lastStyle),
                  let style = try? JSONDecoder().decode(AnnotationStyle.self, from: data)
            else { return AnnotationStyle() }
            return style
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.lastStyle)
        }
    }
}
