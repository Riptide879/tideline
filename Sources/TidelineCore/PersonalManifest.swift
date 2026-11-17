import Foundation

/// The manifest a Mac starts with: a file of its own, made from the starter
/// manifest bundled into the app, so a new install lists nobody else's apps
/// and its routine and app edits are saved somewhere that is its own. Point
/// App Manager at a file on GitHub instead to share one list between Macs.
public enum PersonalManifest {
    /// As shown in the manifest source field, and stored until changed.
    public static let path = "~/.config/tideline/manifest.yaml"

    public static var url: URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    /// Whether `source` is this Mac's own manifest.
    public static func isPersonal(_ source: URL) -> Bool {
        source.isFileURL && source.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// Copies `starter` to `destination`, with the `icons` folder its browsers
    /// refer to beside it, unless a manifest is already there. Returns whether
    /// it made one.
    @discardableResult
    public static func createIfMissing(at destination: URL, starter: URL, icons: URL?) throws -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { return false }
        let folder = destination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let icons, fm.fileExists(atPath: icons.path) {
            let target = folder.appendingPathComponent("icons", isDirectory: true)
            if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: icons, to: target) }
        }
        try fm.copyItem(at: starter, to: destination)
        return true
    }
}

/// App Manager and its automatic installs are opt-in: a new install has both
/// off and reads its own manifest. A Mac that ran Tideline before they were
/// keeps what it had then, so an update changes nothing on it.
public enum OptInDefaults {
    /// Where every Mac read its manifest from before each had its own.
    public static let earlierManifestSource = "https://raw.githubusercontent.com/Riptide879/tideline/main/manifest.yaml"

    public static let appManagerKey = "modules.apps.enabled"
    public static let autoInstallKey = "apps.autoInstall"
    public static let manifestSourceKey = "apps.manifestSource"
    static let doneKey = "migration.optIn.done"

    /// Once per Mac, before any setting is read. `domain` is the defaults
    /// domain `defaults` saves to: registered defaults do not count as set.
    public static func settle(_ defaults: UserDefaults, domain: String, ranBefore: Bool) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard ranBefore else { return }

        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        let earlier: [String: Any] = [
            appManagerKey: true,
            autoInstallKey: true,
            manifestSourceKey: earlierManifestSource,
        ]
        for (key, value) in earlier where saved[key] == nil {
            defaults.set(value, forKey: key)
        }
    }
}
