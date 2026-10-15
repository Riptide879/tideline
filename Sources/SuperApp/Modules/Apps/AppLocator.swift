import AppKit
import SuperAppCore

/// Finds the installed copy of a manifest entry.
enum AppLocator {
    static let applicationFolders: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
    ]

    /// Launch Services first, then a direct look through the Applications
    /// folders: an app copied in a moment ago may not be registered yet, and
    /// Launch Services can remember an app on a disk image long after it was
    /// ejected.
    static func find(_ entry: AppEntry, folderIndex: [String: URL]? = nil) -> InstalledApp? {
        for bundleID in entry.bundleIDs {
            let candidates = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
                .filter { !Inventory.isEphemeralLocation($0.path) && FileManager.default.fileExists(atPath: $0.path) }
                .sorted { rank($0) < rank($1) }
            if let url = candidates.first { return describe(url, bundleID: bundleID) }
        }

        let index = folderIndex ?? indexApplicationFolders()
        for bundleID in entry.bundleIDs {
            if let url = index[bundleID.lowercased()] { return describe(url, bundleID: bundleID) }
        }

        for path in entry.paths {
            let expanded = (path as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                let url = URL(fileURLWithPath: expanded)
                return describe(url, bundleID: bundleIdentifier(of: url))
            }
        }
        return nil
    }

    /// Bundle identifier → app, for the top level of the Applications folders
    /// (and one level of subfolder, where suites such as Utilities live).
    static func indexApplicationFolders() -> [String: URL] {
        var index: [String: URL] = [:]
        let fm = FileManager.default
        func visit(_ folder: URL, depth: Int) {
            // Not `.skipsHiddenFiles`: /Applications/Safari.app is a symlink
            // into the Safari cryptex that carries the hidden flag.
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
            for item in items where !item.lastPathComponent.hasPrefix(".") {
                if item.pathExtension == "app" {
                    if let id = bundleIdentifier(of: item)?.lowercased(), index[id] == nil { index[id] = item }
                } else if depth == 0, (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    visit(item, depth: 1)
                }
            }
        }
        applicationFolders.forEach { visit($0, depth: 0) }
        return index
    }

    /// Straight from Info.plist. `Bundle(url:)` caches each path for the
    /// life of the process, so an app updated in place would keep reporting
    /// the version it had when SuperApp first looked.
    static func info(of url: URL) -> [String: Any]? {
        NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    static func bundleIdentifier(of url: URL) -> String? {
        info(of: url)?["CFBundleIdentifier"] as? String
    }

    static func version(of url: URL) -> String? {
        let info = info(of: url)
        return info?["CFBundleShortVersionString"] as? String ?? info?["CFBundleVersion"] as? String
    }

    private static func describe(_ url: URL, bundleID: String?) -> InstalledApp {
        InstalledApp(path: url.path, bundleID: bundleID, version: version(of: url))
    }

    /// /Applications first, then ~/Applications, then anywhere else.
    private static func rank(_ url: URL) -> Int {
        if url.path.hasPrefix("/Applications/") { return 0 }
        if url.path.hasPrefix(applicationFolders[1].path + "/") { return 1 }
        return 2
    }
}
