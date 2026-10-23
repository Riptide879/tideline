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

public enum AutoInstallBlocker: Equatable, CustomStringConvertible {
    /// This Mac, or the manifest, switched automatic installs off.
    case turnedOff
    /// The entry says `auto_install: false`.
    case optedOut
    case noSource
    case noTeamPin
    /// Only the App Store can install it.
    case appStore(id: Int)

    public var description: String {
        switch self {
        case .turnedOff: return "automatic installs are turned off"
        case .optedOut: return "auto_install is off for this entry"
        case .noSource: return "the manifest gives no install source"
        case .noTeamPin: return "no team_id is pinned, so it needs a manual install"
        case .appStore: return "get it from the App Store"
        }
    }

    /// A deliberate choice is not a problem to flag; the rest are.
    public var needsAttention: Bool {
        switch self {
        case .turnedOff, .optedOut: return false
        case .noSource, .noTeamPin, .appStore: return true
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
    /// different developer's code on the Mac without anyone looking. App Store
    /// apps are the exception, since Apple signs and delivers them, but the App
    /// Store only installs on a click in its own window.
    public static func autoInstallBlocker(for entry: AppEntry, autoInstallEnabled: Bool) -> AutoInstallBlocker? {
        if !autoInstallEnabled { return .turnedOff }
        if !entry.autoInstall { return .optedOut }
        if entry.sources.isEmpty { return .noSource }
        if entry.isAppStoreOnly, let id = entry.appStoreID { return .appStore(id: id) }
        if entry.teamID == nil { return .noTeamPin }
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
