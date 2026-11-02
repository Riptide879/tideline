import Foundation

/// Moves one Claude account's share of the Claude app's data folder out of
/// the way and another's in, so the app opens signed in as the other.
///
/// The app keeps its sign-in, chats, Code sessions and settings in
/// `~/Library/Application Support/Claude`, and signed builds ignore any other
/// folder, so a second account means a second set of those files. The
/// folder's biggest parts are the same for every account (the VM images and
/// Claude Code's program files, about 10 GB), so they stay put; everything
/// else, including anything a later version adds, belongs to the account.
/// The account's files wait in `store/<account>/App` while it is not in use.
/// Moving within one volume is a rename, so a switch takes no time.
public struct ClaudeDataSwap {
    /// Parts of the folder every account shares: VM images, Claude Code's
    /// program files, compiled-code, shader and crash caches.
    public static let shared: Set<String> = [
        "vm_bundles", "claude-code", "claude-code-vm", "Code Cache", "Crashpad", "GPUCache", "GPUPersistentCache",
        "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache", "ShaderCache", ".DS_Store",
    ]

    /// The app's own data folder.
    public let live: URL
    /// Where accounts not in use keep their files.
    public let store: URL

    public init(live: URL, store: URL) {
        self.live = live
        self.store = store
    }

    /// Where `account`'s app files wait while another account is in use.
    public func stored(_ account: String) -> URL {
        store.appendingPathComponent(account, isDirectory: true).appendingPathComponent("App", isDirectory: true)
    }

    /// Whether `account` has app files put away, from having been used before.
    public func hasStoredData(_ account: String) -> Bool {
        !((try? FileManager.default.contentsOfDirectory(atPath: stored(account).path)) ?? []).isEmpty
    }

    /// Whether the live folder holds an account's files, beyond the shared ones.
    public var liveHasAccountData: Bool { !((try? movable()) ?? []).isEmpty }

    /// Puts `outgoing`'s files away and brings `incoming`'s in. On a failure,
    /// moves back what it had moved, then throws, leaving things as they were.
    public func swap(from outgoing: String, to incoming: String, date: Date = Date()) throws {
        let files = FileManager.default
        let outFolder = stored(outgoing), inFolder = stored(incoming)
        try files.createDirectory(at: live, withIntermediateDirectories: true)

        // Files already put away for the outgoing account would mix with its
        // live ones; keep them beside it instead.
        if let leftover = try? files.contentsOfDirectory(atPath: outFolder.path), !leftover.isEmpty {
            let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
            try files.moveItem(at: outFolder, to: outFolder.deletingLastPathComponent()
                .appendingPathComponent("App left over \(stamp)", isDirectory: true))
        }
        try files.createDirectory(at: outFolder, withIntermediateDirectories: true)

        var moved: [(from: URL, to: URL)] = []
        do {
            for name in try movable() {
                let source = live.appendingPathComponent(name), target = outFolder.appendingPathComponent(name)
                try files.moveItem(at: source, to: target)
                moved.append((source, target))
            }
            for name in (try? files.contentsOfDirectory(atPath: inFolder.path)) ?? [] {
                let source = inFolder.appendingPathComponent(name), target = live.appendingPathComponent(name)
                // A shared part, put away by an older list: the live one stays.
                guard !Self.shared.contains(name), !files.fileExists(atPath: target.path) else { continue }
                try files.moveItem(at: source, to: target)
                moved.append((source, target))
            }
        } catch {
            for step in moved.reversed() { try? files.moveItem(at: step.to, to: step.from) }
            throw error
        }
        if ((try? files.contentsOfDirectory(atPath: inFolder.path)) ?? []).isEmpty {
            try? files.removeItem(at: inFolder)
        }
    }

    /// Renames the two accounts' put-away files, for when they were named
    /// the wrong way round.
    public func exchangeNames(_ first: String, _ second: String) throws {
        let files = FileManager.default
        let a = store.appendingPathComponent(first, isDirectory: true)
        let b = store.appendingPathComponent(second, isDirectory: true)
        let swapping = store.appendingPathComponent(".exchanging-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: store, withIntermediateDirectories: true)
        let hasA = files.fileExists(atPath: a.path), hasB = files.fileExists(atPath: b.path)
        if hasA { try files.moveItem(at: a, to: swapping) }
        if hasB { try files.moveItem(at: b, to: a) }
        if hasA { try files.moveItem(at: swapping, to: b) }
    }

    private func movable() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: live.path).filter { !Self.shared.contains($0) }.sorted()
    }
}

/// Who Claude Code says it is signed in as: the `oauthAccount` object in its
/// settings file, `~/.claude.json`. The login itself is in the Keychain.
public enum ClaudeCodeConfig {
    public struct Summary: Equatable {
        public let email: String?
        public let organization: String?
        /// `claude_team`, `claude_enterprise`, `claude_pro` and the like.
        public let organizationType: String?

        /// A team or enterprise organisation, which is a work account.
        public var looksLikeWork: Bool {
            guard let type = organizationType?.lowercased() else { return false }
            return type.contains("team") || type.contains("enterprise")
        }
    }

    struct NotAnObject: LocalizedError {
        var errorDescription: String? { "~/.claude.json is not the JSON object Claude Code writes." }
    }

    /// The `oauthAccount` object as JSON, or nil when Claude Code is signed out.
    public static func account(in config: Data) throws -> Data? {
        guard let object = try JSONSerialization.jsonObject(with: config) as? [String: Any] else { throw NotAnObject() }
        guard let account = object["oauthAccount"], !(account is NSNull) else { return nil }
        return try JSONSerialization.data(withJSONObject: account, options: [.sortedKeys])
    }

    /// `config` with `account` as its `oauthAccount`, or without one when nil.
    /// Every other setting is kept.
    public static func replacingAccount(in config: Data, with account: Data?) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: config) as? [String: Any] else { throw NotAnObject() }
        if let account {
            object["oauthAccount"] = try JSONSerialization.jsonObject(with: account)
        } else {
            object.removeValue(forKey: "oauthAccount")
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes])
    }

    public static func summary(of account: Data) -> Summary? {
        guard let object = try? JSONSerialization.jsonObject(with: account) as? [String: Any] else { return nil }
        return Summary(
            email: object["emailAddress"] as? String,
            organization: object["organizationName"] as? String,
            organizationType: object["organizationType"] as? String
        )
    }
}
