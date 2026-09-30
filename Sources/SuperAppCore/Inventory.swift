import Foundation

/// An app found on disk that matches a manifest entry.
public struct InstalledApp: Equatable {
    public var path: String
    public var bundleID: String?
    public var version: String?

    public init(path: String, bundleID: String?, version: String?) {
        self.path = path
        self.bundleID = bundleID
        self.version = version
    }
}

public enum InventoryStatus: Equatable {
    case installed(InstalledApp)
    /// Present, but older than the manifest's `min_version`.
    case outdated(InstalledApp, required: String)
    case missing

    public var installedApp: InstalledApp? {
        switch self {
        case let .installed(app), let .outdated(app, _): return app
        case .missing: return nil
        }
    }
}

public enum Inventory {
    public static func status(of entry: AppEntry, installed: InstalledApp?) -> InventoryStatus {
        guard let installed else { return .missing }
        if let minimum = entry.minVersion, let version = installed.version,
           !Versions.isAtLeast(version, minimum) {
            return .outdated(installed, required: minimum)
        }
        return .installed(installed)
    }

    /// Why a missing app will not be installed without a click, or nil when it
    /// will be.
    ///
    /// An unattended install has to be pinned to a signing team: that is what
    /// stops a changed download URL, or a compromised release, from putting a
    /// different developer's code on the Mac without anyone looking.
    public static func autoInstallBlocker(for entry: AppEntry, autoInstallEnabled: Bool) -> String? {
        if !autoInstallEnabled { return "automatic installs are turned off" }
        if !entry.autoInstall { return "auto_install is off for this entry" }
        if entry.sources.isEmpty { return "the manifest gives no install source" }
        if entry.teamID == nil { return "no team_id is pinned, so it needs a manual install" }
        return nil
    }

    /// Where Launch Services' answer should not count as "installed": a mounted
    /// disk image mid-install, the Trash, a temporary or build folder.
    ///
    /// Only paths *starting* with /Volumes are disk images: Safari lives under
    /// /System/Volumes/Preboot/Cryptexes, and that is its real home.
    public static func isEphemeralLocation(_ path: String) -> Bool {
        let prefixes = ["/Volumes/", "/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/"]
        let markers = ["/.Trash/", "/DerivedData/", "/.build/"]
        return prefixes.contains { path.hasPrefix($0) } || markers.contains { path.contains($0) }
    }
}
