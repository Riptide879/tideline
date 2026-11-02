import Foundation

/// Every file Tideline keeps lives under
/// `~/Library/Application Support/Tideline`.
enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Tideline", isDirectory: true)
    }()

    /// Last manifest that parsed, so an offline launch still knows the list.
    static var cachedManifest: URL { support.appendingPathComponent("manifest.yaml") }
    static var manifestMetadata: URL { support.appendingPathComponent("manifest-sync.json") }
    /// One JSON object per line: what was installed, from where, and when.
    static var installLog: URL { support.appendingPathComponent("install-log.jsonl") }
    /// Icons dropped onto a browser in Settings, keyed by bundle identifier.
    static var customIcons: URL { support.appendingPathComponent("Icons/Custom", isDirectory: true) }
    /// Icons downloaded from the manifest's repository.
    static var manifestIcons: URL { support.appendingPathComponent("Icons/Manifest", isDirectory: true) }
    /// GitHub account pictures, keyed by login.
    static var avatars: URL { support.appendingPathComponent("Icons/GitHub", isDirectory: true) }
    /// The Claude account not in use: its app files and who Claude Code was
    /// signed in as (its login itself is in the Keychain).
    static var claudeAccounts: URL { support.appendingPathComponent("Claude Accounts", isDirectory: true) }

    /// A fresh scratch folder, removed by the caller.
    static func makeScratchDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tideline-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func ensure(_ directory: URL) -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
