import Foundation

/// The list of apps and browsers every Mac should have, as read from
/// `manifest.yaml`. See the comments in that file for the format.
public struct Manifest: Equatable {
    public static let supportedVersion = 1

    public var version: Int
    public var settings: Settings
    public var apps: [AppEntry]
    public var browsers: [BrowserEntry]
    public var routines: [Routine]

    public struct Settings: Equatable {
        /// How often Tideline re-reads the manifest. Nil leaves it to the Mac.
        public var syncIntervalHours: Double?
        /// Nil leaves the choice to the Mac's own setting.
        public var autoInstall: Bool?

        public init(syncIntervalHours: Double? = nil, autoInstall: Bool? = nil) {
            self.syncIntervalHours = syncIntervalHours
            self.autoInstall = autoInstall
        }
    }

    public init(version: Int = Manifest.supportedVersion, settings: Settings = Settings(),
                apps: [AppEntry] = [], browsers: [BrowserEntry] = [], routines: [Routine] = []) {
        self.version = version
        self.settings = settings
        self.apps = apps
        self.browsers = browsers
        self.routines = routines
    }

    /// Every installable entry: apps first, then browsers.
    public var allEntries: [AppEntry] { apps + browsers.map(\.app) }
}

public struct AppEntry: Identifiable, Equatable {
    public var id: String
    public var name: String
    public var summary: String?
    public var homepage: String?
    /// Any of these counts as installed. The first is the one checked after an
    /// install. Several are allowed because one app can ship under more than one
    /// identifier (DuckDuckGo's App Store and direct builds differ).
    public var bundleIDs: [String]
    /// Extra places to look, for apps that are not registered with Launch Services.
    public var paths: [String]
    /// Apple Developer Team ID the app must be signed with.
    public var teamID: String?
    /// Tried in order until one succeeds.
    public var sources: [InstallSource]
    public var autoInstall: Bool
    public var openAfterInstall: Bool
    public var minVersion: String?
    /// Which `.app` to take when an archive holds several.
    public var appBundleName: String?
    /// Accept an app Gatekeeper would reject. Off unless the manifest says so.
    public var allowUnnotarized: Bool

    public init(id: String, name: String, summary: String? = nil, homepage: String? = nil,
                bundleIDs: [String] = [], paths: [String] = [], teamID: String? = nil,
                sources: [InstallSource] = [], autoInstall: Bool = true,
                openAfterInstall: Bool = false, minVersion: String? = nil,
                appBundleName: String? = nil, allowUnnotarized: Bool = false) {
        self.id = id
        self.name = name
        self.summary = summary
        self.homepage = homepage
        self.bundleIDs = bundleIDs
        self.paths = paths
        self.teamID = teamID
        self.sources = sources
        self.autoInstall = autoInstall
        self.openAfterInstall = openAfterInstall
        self.minVersion = minVersion
        self.appBundleName = appBundleName
        self.allowUnnotarized = allowUnnotarized
    }
}

public struct BrowserEntry: Identifiable, Equatable {
    public var app: AppEntry
    /// A path relative to the manifest, or an https URL, to an .icns or image.
    public var icon: String?
    /// Whether to build a "Set <name> Default" launcher app for it.
    public var launcher: Bool

    public var id: String { app.id }
    public var name: String { app.name }

    public init(app: AppEntry, icon: String? = nil, launcher: Bool = true) {
        self.app = app
        self.icon = icon
        self.launcher = launcher
    }
}

public enum InstallSource: Equatable, CustomStringConvertible {
    /// The newest release of a GitHub repository, or a specific tag.
    case github(repo: String, asset: String?, tag: String?)
    /// A fixed download.
    case url(URL, sha256: String?)
    /// `brew install --cask`.
    case brew(cask: String)
    /// The Mac App Store, by app ID (the number in its apps.apple.com link).
    /// Apple signs and delivers these, so no team pin is needed, but the App
    /// Store only installs on a click in its own window.
    case mas(id: Int)

    public var description: String {
        switch self {
        case let .github(repo, _, tag): return "GitHub \(repo)" + (tag.map { " @ \($0)" } ?? "")
        case let .url(url, _): return "download from \(url.host ?? url.absoluteString)"
        case let .brew(cask): return "Homebrew cask \(cask)"
        case let .mas(id): return "Mac App Store (\(id))"
        }
    }

    public var appStoreID: Int? {
        if case let .mas(id) = self { return id }
        return nil
    }

    /// Opens the app's page in the App Store app.
    public static func appStoreURL(id: Int) -> URL {
        URL(string: "macappstore://apps.apple.com/app/id\(id)")!
    }
}

extension AppEntry {
    /// Every source is the App Store: Tideline can point at it, not install it.
    public var isAppStoreOnly: Bool {
        !sources.isEmpty && sources.allSatisfy { $0.appStoreID != nil }
    }

    public var appStoreID: Int? { sources.lazy.compactMap(\.appStoreID).first }
}

public struct ManifestIssue: Equatable, CustomStringConvertible {
    public enum Severity: Equatable { case warning, error }

    public let severity: Severity
    /// Where in the file, e.g. `apps[2] (Thaw)`.
    public let path: String
    public let message: String

    public var description: String {
        "\(severity == .error ? "error" : "warning"): \(path): \(message)"
    }
}

public enum ManifestError: Error, Equatable, CustomStringConvertible {
    case yaml(YAMLError)
    case structure(String)
    case unsupportedVersion(Int)

    public var description: String {
        switch self {
        case let .yaml(error): return "manifest is not valid YAML (\(error))"
        case let .structure(message): return message
        case let .unsupportedVersion(version):
            return "manifest version \(version) is newer than this Tideline understands (\(Manifest.supportedVersion)); update Tideline"
        }
    }
}

extension Manifest {
    public struct LoadResult: Equatable {
        public let manifest: Manifest
        /// Warnings are things like an unknown key. Errors mean an entry was left
        /// out; the rest of the manifest still applies.
        public let issues: [ManifestIssue]
        /// The line each entry starts on, keyed `apps/<id>` or `browsers/<id>`,
        /// so an editor can jump to it.
        public var entryLines: [String: Int] = [:]
    }

    /// Reads a manifest. Throws only when the file as a whole cannot be used;
    /// a bad entry is dropped and reported in `issues` so one typo does not
    /// stop every other app from being managed.
    public static func parse(_ text: String) throws -> LoadResult {
        let root: YAMLNode
        do {
            root = try YAML.parse(text)
        } catch let error as YAMLError {
            throw ManifestError.yaml(error)
        }
        if root.isNull { return LoadResult(manifest: Manifest(), issues: []) }
        guard let pairs = root.pairs else {
            throw ManifestError.structure("the manifest should be a set of keys such as 'apps:', but it is \(root.kindName)")
        }

        var issues: [ManifestIssue] = []
        let knownTopLevel: Set<String> = ["version", "settings", "apps", "browsers", "routines"]
        for (key, _) in pairs where !knownTopLevel.contains(key) {
            issues.append(ManifestIssue(severity: .warning, path: key, message: "unknown top-level key, ignored"))
        }

        var manifest = Manifest()
        if let versionNode = root["version"] {
            guard let version = versionNode.int else {
                throw ManifestError.structure("'version' should be a whole number")
            }
            guard version <= supportedVersion else { throw ManifestError.unsupportedVersion(version) }
            manifest.version = version
        }

        if let settingsNode = root["settings"], !settingsNode.isNull {
            var reader = EntryReader(node: settingsNode, path: "settings")
            do {
                try reader.requireMapping()
                if let hours = try reader.double("sync_interval_hours") {
                    guard hours > 0 else { throw EntryError("'sync_interval_hours' must be more than 0") }
                    manifest.settings.syncIntervalHours = hours
                }
                manifest.settings.autoInstall = try reader.bool("auto_install")
                reader.reportUnknownKeys(known: ["sync_interval_hours", "auto_install"])
            } catch let error as EntryError {
                issues.append(ManifestIssue(severity: .error, path: "settings", message: error.message + "; settings ignored"))
            }
            issues += reader.issues
        }

        var lines: [String: Int] = [:]
        manifest.apps = try parseList(root["apps"], section: "apps", isBrowser: false, issues: &issues, lines: &lines)
            .map(\.app)
        manifest.browsers = try parseList(root["browsers"], section: "browsers", isBrowser: true,
                                          issues: &issues, lines: &lines)

        manifest.routines = try parseRoutines(root["routines"], issues: &issues)

        return LoadResult(manifest: manifest, issues: issues, entryLines: lines)
    }

    private static func parseList(_ node: YAMLNode?, section: String, isBrowser: Bool,
                                  issues: inout [ManifestIssue], lines: inout [String: Int]) throws -> [BrowserEntry] {
        guard let node, !node.isNull else { return [] }
        guard let items = node.array else {
            throw ManifestError.structure("'\(section)' should be a list of entries starting with '-', but it is \(node.kindName)")
        }

        var entries: [BrowserEntry] = []
        var seenIDs: [String: String] = [:]
        for (index, item) in items.enumerated() {
            let label = item["name"]?.string ?? item["id"]?.string
            let path = "\(section)[\(index)]" + (label.map { " (\($0))" } ?? "") + " line \(item.line)"
            var reader = EntryReader(node: item, path: path)
            do {
                let entry = try parseEntry(&reader, isBrowser: isBrowser)
                if let previous = seenIDs[entry.id] {
                    throw EntryError("id '\(entry.id)' is already used by \(previous); give one of them an explicit 'id:'")
                }
                seenIDs[entry.id] = path
                lines["\(section)/\(entry.id)"] = item.line
                entries.append(entry)
            } catch let error as EntryError {
                issues.append(ManifestIssue(severity: .error, path: path, message: error.message + "; entry skipped"))
            }
            issues += reader.issues
        }
        return entries
    }

    private static let appKeys: Set<String> = [
        "id", "name", "description", "homepage", "bundle_id", "bundle_ids", "path", "paths",
        "team_id", "sources", "github", "asset", "tag", "url", "sha256", "brew", "mas",
        "auto_install", "open_after_install", "min_version", "app", "allow_unnotarized",
    ]
    private static let browserKeys: Set<String> = appKeys.union(["icon", "launcher"])

    private static func parseEntry(_ reader: inout EntryReader, isBrowser: Bool) throws -> BrowserEntry {
        try reader.requireMapping()

        guard let name = try reader.string("name") ?? reader.string("id") else {
            throw EntryError("needs a 'name'")
        }
        let id = try reader.string("id") ?? slug(name)
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else {
            throw EntryError("'id' may only contain letters, digits, '-', '_' and '.'")
        }

        var bundleIDs = try reader.stringList("bundle_id") + reader.stringList("bundle_ids")
        bundleIDs = bundleIDs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        for bundleID in bundleIDs where !isPlausibleBundleID(bundleID) {
            throw EntryError("'\(bundleID)' does not look like a bundle identifier (e.g. com.example.App)")
        }
        let paths = try reader.stringList("path") + reader.stringList("paths")
        for path in paths where !(path.hasPrefix("/") || path.hasPrefix("~/")) {
            throw EntryError("path '\(path)' must be absolute or start with '~/'")
        }
        guard !bundleIDs.isEmpty || !paths.isEmpty else {
            throw EntryError("needs a 'bundle_id' (or 'path') so Tideline can tell whether it is installed")
        }

        let teamID = try reader.string("team_id")
        if let teamID, !(teamID.count == 10 && teamID.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
            throw EntryError("'team_id' should be 10 capital letters and digits, like the TeamIdentifier from `codesign -dv`")
        }

        let sources = try parseSources(&reader)

        var entry = AppEntry(
            id: id, name: name,
            summary: try reader.string("description"),
            homepage: try reader.string("homepage"),
            bundleIDs: bundleIDs, paths: paths, teamID: teamID, sources: sources,
            // Browsers are listed so they can be switched to, not necessarily
            // so every Mac gets every browser.
            autoInstall: try reader.bool("auto_install") ?? !isBrowser,
            openAfterInstall: try reader.bool("open_after_install") ?? false,
            minVersion: try reader.string("min_version"),
            appBundleName: try reader.string("app"),
            allowUnnotarized: try reader.bool("allow_unnotarized") ?? false
        )
        if let bundleName = entry.appBundleName, !bundleName.hasSuffix(".app") {
            entry.appBundleName = bundleName + ".app"
        }
        if entry.autoInstall && sources.isEmpty {
            reader.warn("'auto_install' is on but there is no install source, so it can only be reported as missing")
        }

        let icon = isBrowser ? try reader.string("icon") : nil
        let launcher = isBrowser ? try reader.bool("launcher") ?? true : false
        reader.reportUnknownKeys(known: isBrowser ? browserKeys : appKeys)
        return BrowserEntry(app: entry, icon: icon, launcher: launcher)
    }

    /// Sources come either as a `sources:` list, or as `github:` / `url:` /
    /// `brew:` keys directly on the entry, tried in the order they are written.
    private static func parseSources(_ reader: inout EntryReader) throws -> [InstallSource] {
        let shorthandKeys = reader.orderedKeys.filter { sourceKinds.contains($0) }

        if let list = reader.take("sources") {
            guard shorthandKeys.isEmpty else {
                throw EntryError("use either a 'sources:' list or '\(shorthandKeys[0]):' on the entry, not both")
            }
            for key in ["asset", "tag", "sha256"] where reader.has(key) {
                throw EntryError("'\(key)' belongs inside the source it applies to, under 'sources:'")
            }
            if list.isNull { return [] }
            guard let items = list.array else { throw EntryError("'sources' should be a list") }
            return try items.enumerated().map { index, item in
                var sourceReader = EntryReader(node: item, path: "\(reader.path) sources[\(index)]")
                defer { reader.issues += sourceReader.issues }
                try sourceReader.requireMapping()
                let kinds = sourceReader.orderedKeys.filter { sourceKinds.contains($0) }
                guard kinds.count == 1 else {
                    throw EntryError("each source needs exactly one of 'github', 'url', 'brew' or 'mas'")
                }
                try checkSourceOptions(kind: kinds[0], sourceReader)
                let source = try parseSource(kind: kinds[0], &sourceReader)
                sourceReader.reportUnknownKeys(known: sourceKinds.union(["asset", "tag", "sha256"]))
                return source
            }
        }

        if !shorthandKeys.contains("github") { try checkSourceOptions(kind: "url", reader, only: ["asset", "tag"]) }
        if !shorthandKeys.contains("url") { try checkSourceOptions(kind: "github", reader, only: ["sha256"]) }
        return try shorthandKeys.map { try parseSource(kind: $0, &reader) }
    }

    /// `asset` and `tag` only mean something to a GitHub source, `sha256` only
    /// to a URL. Silently ignoring a misplaced one would hide a pin the author
    /// thought was in force.
    private static func checkSourceOptions(kind: String, _ reader: EntryReader,
                                           only keys: Set<String> = ["asset", "tag", "sha256"]) throws {
        let allowed: Set<String> = kind == "github" ? ["asset", "tag"] : kind == "url" ? ["sha256"] : []
        for key in ["asset", "tag", "sha256"] where keys.contains(key) && !allowed.contains(key) && reader.has(key) {
            let owner = key == "sha256" ? "a 'url'" : "a 'github'"
            throw EntryError("'\(key)' only applies to \(owner) source")
        }
    }

    private static let sourceKinds: Set<String> = ["github", "url", "brew", "mas"]

    private static func parseSource(kind: String, _ reader: inout EntryReader) throws -> InstallSource {
        switch kind {
        case "mas":
            guard let text = try reader.string("mas"), let id = appStoreID(from: text) else {
                throw EntryError("'mas' should be the App Store ID, e.g. 1451685025 (the number after 'id' in its apps.apple.com link)")
            }
            return .mas(id: id)

        case "github":
            guard let repo = try reader.string("github") else { throw EntryError("'github' needs owner/repo") }
            let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(isRepoCharacter) }) else {
                throw EntryError("'github' should be owner/repo, e.g. thaw-app/Thaw")
            }
            return .github(repo: repo, asset: try reader.string("asset"), tag: try reader.string("tag"))

        case "url":
            guard let text = try reader.string("url"), let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(), url.host != nil else {
                throw EntryError("'url' is not a valid URL")
            }
            guard scheme == "https" else {
                throw EntryError("downloads must use https, so a network attacker cannot swap the file")
            }
            let sha = try reader.string("sha256")?.lowercased()
            if let sha, !(sha.count == 64 && sha.allSatisfy(\.isHexDigit)) {
                throw EntryError("'sha256' should be 64 hex characters")
            }
            return .url(url, sha256: sha)

        default:
            guard let cask = try reader.string("brew"), !cask.isEmpty,
                  cask.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || "-_.@+/".contains($0)) })
            else { throw EntryError("'brew' should be a cask name such as itsycal") }
            return .brew(cask: cask)
        }
    }

    /// `1451685025`, `id1451685025`, or an apps.apple.com link.
    public static func appStoreID(from text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let id = Int(text), id > 0 { return id }
        guard let range = text.range(of: #"id(\d{6,12})"#, options: .regularExpression) else { return nil }
        return Int(text[range].dropFirst(2))
    }

    public static func slug(_ name: String) -> String {
        var out = ""
        for char in name.lowercased() {
            if char.isASCII && (char.isLetter || char.isNumber) {
                out.append(char)
            } else if !out.isEmpty, out.last != "-" {
                out.append("-")
            }
        }
        while out.last == "-" { out.removeLast() }
        return out
    }

    private static func isPlausibleBundleID(_ id: String) -> Bool {
        id.contains(".") && !id.hasPrefix(".") && !id.hasSuffix(".")
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) }
    }

    private static func isRepoCharacter(_ char: Character) -> Bool {
        char.isASCII && (char.isLetter || char.isNumber || "-_.".contains(char))
    }
}

// MARK: - Changes

extension Manifest {
    /// What changed between `old` and this manifest, in words, for confirming
    /// an edit before it is saved: "adds Brave", "removes Opera",
    /// "changes Thaw", "changes settings".
    public func changes(from old: Manifest) -> [String] {
        var lines: [String] = []
        func compare(_ new: [AppEntry], _ old: [AppEntry], noun: String) {
            let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let newIDs = Set(new.map(\.id))
            for entry in new {
                if let before = oldByID[entry.id] {
                    if before != entry { lines.append("changes \(noun)\(entry.name)") }
                } else {
                    lines.append("adds \(noun)\(entry.name)")
                }
            }
            for entry in old where !newIDs.contains(entry.id) { lines.append("removes \(noun)\(entry.name)") }
        }
        compare(apps, old.apps, noun: "")
        // Browser entries also differ by icon and launcher, which live outside AppEntry.
        let oldBrowsers = Dictionary(old.browsers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        compare(browsers.map(\.app), old.browsers.map(\.app), noun: "browser ")
        for browser in browsers {
            if let before = oldBrowsers[browser.id], before.app == browser.app, before != browser {
                lines.append("changes browser \(browser.name)")
            }
        }
        if settings != old.settings { lines.append("changes settings") }
        let oldRoutines = Dictionary(old.routines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for routine in routines {
            if let before = oldRoutines[routine.id] {
                if before != routine { lines.append("changes routine \(routine.name)") }
            } else {
                lines.append("adds routine \(routine.name)")
            }
        }
        for routine in old.routines where !routines.contains(where: { $0.id == routine.id }) {
            lines.append("removes routine \(routine.name)")
        }
        return lines
    }
}

// MARK: - Reading entries

private struct EntryError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Reads keys off one mapping, remembering which were used so the rest can be
/// reported as unknown (usually a typo such as `bundel_id`).
private struct EntryReader {
    let node: YAMLNode
    let path: String
    var issues: [ManifestIssue] = []
    private var used: Set<String> = []

    init(node: YAMLNode, path: String) {
        self.node = node
        self.path = path
    }

    var orderedKeys: [String] { node.pairs?.map(\.key) ?? [] }

    func requireMapping() throws {
        guard node.pairs != nil else {
            throw EntryError("should be a set of keys such as 'name:', but it is \(node.kindName)")
        }
    }

    func has(_ key: String) -> Bool { node[key] != nil }

    mutating func take(_ key: String) -> YAMLNode? {
        used.insert(key)
        return node[key]
    }

    mutating func string(_ key: String) throws -> String? {
        guard let value = take(key), !value.isNull else { return nil }
        guard let text = value.string else { throw EntryError("'\(key)' should be a single value, but it is \(value.kindName)") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    mutating func bool(_ key: String) throws -> Bool? {
        guard let value = take(key), !value.isNull else { return nil }
        guard let flag = value.bool else { throw EntryError("'\(key)' should be true or false") }
        return flag
    }

    mutating func double(_ key: String) throws -> Double? {
        guard let value = take(key), !value.isNull else { return nil }
        guard let number = value.double else { throw EntryError("'\(key)' should be a number") }
        return number
    }

    /// Accepts either one value or a list of them.
    mutating func stringList(_ key: String) throws -> [String] {
        guard let value = take(key), !value.isNull else { return [] }
        if let items = value.array {
            return try items.map { item in
                guard let text = item.string else { throw EntryError("every item in '\(key)' should be a single value") }
                return text.trimmingCharacters(in: .whitespaces)
            }
        }
        guard let text = value.string else { throw EntryError("'\(key)' should be a value or a list of values") }
        return [text.trimmingCharacters(in: .whitespaces)]
    }

    mutating func warn(_ message: String) {
        issues.append(ManifestIssue(severity: .warning, path: path, message: message))
    }

    mutating func reportUnknownKeys(known: Set<String>) {
        for key in orderedKeys where !known.contains(key) {
            warn("unknown key '\(key)', ignored")
        }
    }
}

// Readable wherever an error is shown through `localizedDescription`.
extension ManifestError: LocalizedError {
    public var errorDescription: String? { description }
}
