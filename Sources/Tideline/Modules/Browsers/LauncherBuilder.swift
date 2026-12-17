import AppKit

/// Builds the "Set <Browser> Default.app" launchers, so a browser switch can
/// be started from Spotlight, Raycast, the Dock or a Shortcut.
///
/// These replace the applets `build-browser-applets.sh` compiled from
/// `set-default-browser.applescript`. The old ones did the switch themselves,
/// so each needed its own Accessibility grant, re-granted after every rebuild.
/// The new ones only open `tideline://browser/<bundle id>` and Tideline does
/// the work, so a launcher needs no permission at all and can be rebuilt freely.
enum LauncherBuilder {
    enum LauncherError: LocalizedError {
        case occupied(URL, String?)
        case invalidBundleID(String)

        var errorDescription: String? {
            switch self {
            case let .occupied(url, id):
                return "\(url.lastPathComponent) already exists and was not made by Tideline"
                    + (id.map { " (\($0))" } ?? "") + ", so it was left alone."
            case let .invalidBundleID(id):
                return "'\(id)' is not a bundle identifier Tideline can put in a launcher."
            }
        }
    }

    static let bundlePrefix = "com.tideline.app.launcher."

    /// Launcher apps whose bundle identifier starts with `prefix`, in the
    /// given folders plus both Applications folders.
    static func launchers(withPrefix prefix: String, folders: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for folder in folders + AppLocator.applicationFolders where seen.insert(folder.standardizedFileURL.path).inserted {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" {
                if AppLocator.bundleIdentifier(of: item)?.hasPrefix(prefix) == true { result.append(item) }
            }
        }
        return result
    }

    static func launcherName(for browserName: String) -> String {
        "Set \(safeName(browserName)) Default.app"
    }

    /// Browser names end up in a file name and an AppleScript comment.
    private static func safeName(_ name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: "/:\n\r\"")).joined(separator: "-")
    }

    static func existingLauncher(for browserName: String, in folder: URL) -> URL? {
        let url = folder.appendingPathComponent(launcherName(for: browserName))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Writes the launcher into `folder`, replacing an earlier Tideline launcher
    /// of the same name but nothing else.
    @discardableResult
    static func build(browserName: String, bundleID: String, icon: URL?, in folder: URL) async throws -> URL {
        guard !bundleID.isEmpty, bundleID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }) else {
            throw LauncherError.invalidBundleID(bundleID)
        }
        let destination = folder.appendingPathComponent(launcherName(for: browserName))
        if FileManager.default.fileExists(atPath: destination.path) {
            let existingID = AppLocator.bundleIdentifier(of: destination)
            guard let existingID, existingID.hasPrefix(bundlePrefix) else {
                throw LauncherError.occupied(destination, existingID)
            }
        }

        let scratch = try Paths.makeScratchDirectory("launcher")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let staged = scratch.appendingPathComponent(destination.lastPathComponent)

        let target = "tideline://browser/\(bundleID)"
        try await ProcessRunner.run("/usr/bin/osacompile", [
            "-o", staged.path,
            "-e", "-- Built by Tideline. Asks Tideline to make \(safeName(browserName)) the default browser.",
            "-e", "open location \"\(target)\"",
        ])

        let plist = staged.appendingPathComponent("Contents/Info.plist").path
        let id = bundlePrefix + bundleID.lowercased().replacingOccurrences(of: "[^a-z0-9.-]", with: "-", options: .regularExpression)
        try await plutil(["-replace", "CFBundleIdentifier", "-string", id, plist])
        // Opening a URL and quitting takes a moment; no need for a Dock icon.
        try await plutil(["-replace", "LSUIElement", "-bool", "YES", plist])

        if let icon {
            let resources = staged.appendingPathComponent("Contents/Resources")
            let appletIcon = resources.appendingPathComponent("applet.icns")
            try? FileManager.default.removeItem(at: appletIcon)
            try FileManager.default.copyItem(at: icon, to: appletIcon)
            // Assets.car wins over applet.icns while CFBundleIconName is set.
            try? FileManager.default.removeItem(at: resources.appendingPathComponent("Assets.car"))
            _ = try? await ProcessRunner.run("/usr/bin/plutil", ["-remove", "CFBundleIconName", plist], check: false)
        }

        try await ProcessRunner.run("/usr/bin/codesign", ["--force", "--sign", "-", staged.path])

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: destination)
        }
        // Nudge Finder and the Dock into picking up the new icon.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
        NSWorkspace.shared.noteFileSystemChanged(destination.path)

        Log.browsers.info("Built launcher \(destination.path, privacy: .public)")
        return destination
    }

    private static func plutil(_ arguments: [String]) async throws {
        try await ProcessRunner.run("/usr/bin/plutil", arguments)
    }
}
