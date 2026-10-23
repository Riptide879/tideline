import Foundation

// MARK: - Homebrew

/// What the catalog needs from one Homebrew cask.
public struct CaskInfo: Equatable, Identifiable {
    public let token: String
    public let name: String
    public let summary: String?
    public let homepage: String?
    public let version: String?
    /// The `.app` it installs, e.g. `Rectangle.app`.
    public let appBundleName: String?
    /// Best guesses at the app's bundle identifier, most reliable first:
    /// the ones the cask quits before uninstalling, then the most common in
    /// its cleanup paths.
    public let bundleIDs: [String]
    /// A `github:` source, when the cask downloads from GitHub releases.
    public let github: GitHubSourceGuess?
    public let deprecated: Bool

    public var id: String { token }
}

public struct GitHubSourceGuess: Equatable {
    public let repo: String
    public let asset: String
}

public enum CaskCatalog {
    /// Reads `https://formulae.brew.sh/api/cask.json`, dropping disabled casks.
    public static func parse(_ data: Data) throws -> [CaskInfo] {
        guard let casks = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.coderReadCorrupt)
        }
        return casks.compactMap { cask in
            guard let token = cask["token"] as? String, cask["disabled"] as? Bool != true else { return nil }
            let artifacts = cask["artifacts"] as? [[String: Any]] ?? []
            let version = cask["version"] as? String
            let app = artifacts.lazy.compactMap { ($0["app"] as? [Any])?.first as? String }.first
            return CaskInfo(
                token: token,
                name: (cask["name"] as? [String])?.first ?? token,
                summary: cask["desc"] as? String,
                homepage: cask["homepage"] as? String,
                version: version,
                appBundleName: app,
                bundleIDs: bundleIDs(fromArtifacts: artifacts),
                github: (cask["url"] as? String).flatMap { githubSource(url: $0, version: version) },
                deprecated: cask["deprecated"] as? Bool ?? false
            )
        }
    }

    /// Ranks by how well the name or token matches: exact, then prefix, then
    /// a word starting with the query, then anywhere, then the description.
    public static func search(_ casks: [CaskInfo], for query: String, limit: Int = 30) -> [CaskInfo] {
        let q = normalize(query)
        guard !q.isEmpty else { return [] }
        let scored: [(CaskInfo, Int)] = casks.compactMap { cask in
            let name = normalize(cask.name), token = cask.token
            var score: Int
            if token == q || name == q { score = 100 }
            else if name.hasPrefix(q) || token.hasPrefix(q) { score = 80 }
            else if name.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { score = 65 }
            else if name.contains(q) || token.contains(q) { score = 50 }
            else if let summary = cask.summary, normalize(summary).contains(q) { score = 20 }
            else { return nil }
            if cask.deprecated { score -= 30 }
            return (cask, score)
        }
        return scored
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name.count < $1.0.name.count }
            .prefix(limit).map(\.0)
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }

    /// `https://github.com/o/r/releases/download/2.1.0/Thaw_2.1.0.zip` with
    /// version `2.1.0` gives `o/r` and `Thaw_*.zip`, which keeps matching as
    /// new releases come out.
    public static func githubSource(url: String, version: String?) -> GitHubSourceGuess? {
        guard let parsed = URL(string: url), parsed.host == "github.com" else { return nil }
        let parts = parsed.path.split(separator: "/").map(String.init)
        guard parts.count >= 6, parts[2] == "releases", parts[3] == "download" else { return nil }
        var asset = parts.last!.removingPercentEncoding ?? parts.last!
        // Casks write versions like "1.2.3,456"; each part can appear in the name.
        let pieces = (version ?? "").split(whereSeparator: { ",:".contains($0) }).map(String.init)
            .filter { $0.count >= 2 }.sorted { $0.count > $1.count }
        for piece in pieces { asset = asset.replacingOccurrences(of: piece, with: "*") }
        while asset.contains("**") { asset = asset.replacingOccurrences(of: "**", with: "*") }
        return GitHubSourceGuess(repo: "\(parts[0])/\(parts[1])", asset: asset)
    }

    static func bundleIDs(fromArtifacts artifacts: [[String: Any]]) -> [String] {
        func strings(_ value: Any?) -> [String] {
            if let one = value as? String { return [one] }
            return value as? [String] ?? []
        }
        func stanzas(_ key: String) -> [[String: Any]] {
            artifacts.flatMap { $0[key] as? [[String: Any]] ?? [] }
        }

        // `quit` lists the running apps to stop: bundle identifiers.
        var quit = stanzas("uninstall").flatMap { strings($0["quit"]) }.filter(isBundleID)
        // A helper (com.x.App.Helper) extends the main app's identifier; keep the main one.
        quit = quit.filter { id in !quit.contains { other in other != id && id.hasPrefix(other + ".") } }

        // Cleanup paths are named after the identifier: Preferences/com.x.plist and the like.
        var counts: [String: Int] = [:]
        let folders = ["Preferences", "Caches", "HTTPStorages", "Containers", "Saved Application State", "WebKit", "Application Support"]
        for path in stanzas("zap").flatMap({ strings($0["trash"]) }) {
            for folder in folders {
                guard let range = path.range(of: "/\(folder)/") else { continue }
                var name = String(path[range.upperBound...].split(separator: "/").first ?? "")
                for suffix in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(suffix) {
                    name.removeLast(suffix.count)
                }
                if isBundleID(name) { counts[name, default: 0] += 1 }
            }
        }
        let fromPaths = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var result: [String] = []
        for id in quit + fromPaths where !result.contains(id) { result.append(id) }
        return result
    }

    private static func isBundleID(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3 && !text.hasPrefix("group.") && !text.contains("*")
            && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
    }
}

// MARK: - Mac App Store

/// One result from Apple's public search API (`itunes.apple.com/search`).
public struct AppStoreApp: Decodable, Equatable, Identifiable {
    public let trackId: Int
    public let trackName: String
    public let bundleId: String?
    public let sellerName: String?
    public let description: String?
    public let version: String?
    public let formattedPrice: String?
    public let price: Double?
    public let artworkUrl100: URL?
    public let artworkUrl512: URL?
    public let trackViewUrl: URL?
    public let genres: [String]?

    public var id: Int { trackId }
    public var isFree: Bool { (price ?? 0) == 0 }

    /// The App Store page without Apple's tracking parameters.
    public var pageURL: URL? {
        guard let trackViewUrl, var components = URLComponents(url: trackViewUrl, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        return components.url
    }
}

public enum AppStoreSearch {
    public struct Response: Decodable {
        public let results: [AppStoreApp]
    }

    /// Mac apps only. `country` is a two-letter store code.
    public static func searchURL(term: String, country: String, limit: Int = 25) -> URL {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "macSoftware"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        return components.url!
    }

    public static func lookupURL(id: Int, country: String) -> URL {
        URL(string: "https://itunes.apple.com/lookup?id=\(id)&entity=macSoftware&country=\(country)")!
    }
}

// MARK: - Drafts

extension EntryDraft {
    /// An App Store app as an entry: detected by its bundle identifier,
    /// installed through the App Store.
    public init(appStore app: AppStoreApp) {
        self.init(
            name: app.trackName,
            summary: Self.shortSummary(app.description),
            homepage: app.pageURL?.absoluteString,
            bundleIDs: app.bundleId.map { [$0] } ?? [],
            sources: [.mas(id: app.trackId)],
            // Only the opening sentence: a long description mentions "web
            // browser" in passing far too often (Unread's does).
            isBrowser: Self.looksLikeBrowser(name: app.trackName, summary: Self.shortSummary(app.description))
        )
    }

    /// A cask as an entry: its GitHub releases first when it has them (so
    /// Tideline's own checks run), Homebrew second. `installed` supplies the
    /// real identifier and team when this Mac already has the app.
    public init(cask: CaskInfo, installedBundleID: String? = nil, installedTeamID: String? = nil) {
        var sources: [InstallSource] = []
        if let github = cask.github { sources.append(.github(repo: github.repo, asset: github.asset, tag: nil)) }
        sources.append(.brew(cask: cask.token))
        let bundleIDs = installedBundleID.map { [$0] } ?? Array(cask.bundleIDs.prefix(1))
        self.init(
            name: cask.name,
            summary: cask.summary,
            homepage: cask.homepage,
            bundleIDs: bundleIDs,
            // With no identifier to go on, look for the app by name.
            paths: bundleIDs.isEmpty ? cask.appBundleName.map { ["/Applications/\($0)"] } ?? [] : [],
            teamID: installedTeamID,
            sources: sources,
            isBrowser: Self.looksLikeBrowser(name: cask.name, summary: cask.summary)
        )
    }

    /// The first sentence, kept short enough for one line in the Apps list.
    static func shortSummary(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        var sentence = firstLine
        if let end = firstLine.range(of: ". ") { sentence = String(firstLine[..<end.lowerBound]) }
        if sentence.count > 90 {
            // Cut at a word, not through one.
            var cut = String(sentence.prefix(88))
            if let space = cut.lastIndex(of: " ") { cut = String(cut[..<space]) }
            sentence = cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-")) + "…"
        }
        return sentence
    }

    static func looksLikeBrowser(name: String, summary: String?) -> Bool {
        let text = "\(name) \(summary ?? "")".lowercased()
        return text.contains("web browser") || name.lowercased().hasSuffix(" browser")
            || (summary ?? "").lowercased().hasPrefix("browser")
    }
}

// MARK: - Homebrew itself

extension EntryDraft {
    /// Homebrew, from the signed package it publishes with each release. It
    /// is a command-line tool, not an app, so it is found by path. The package
    /// needs an administrator password, so it waits for a click on Install.
    public static let homebrew = EntryDraft(
        name: "Homebrew",
        summary: "Package manager; the brew sources in this file need it",
        homepage: "https://brew.sh",
        paths: AppEntry.homebrewPaths,
        teamID: "927JGANW46",
        sources: [.github(repo: "Homebrew/brew", asset: "Homebrew*.pkg", tag: nil)]
    )
}

extension AppEntry {
    /// Where `brew` lives: Apple silicon, then Intel.
    public static let homebrewPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    /// This entry is Homebrew itself.
    public var providesHomebrew: Bool { paths.contains { Self.homebrewPaths.contains($0) } }

    /// Some source installs through Homebrew.
    public var usesHomebrew: Bool { sources.contains { if case .brew = $0 { return true }; return false } }
}

extension Manifest {
    /// Entries install with `brew:` but nothing in the manifest installs
    /// Homebrew, so a new Mac would have no way to get it.
    public var lacksHomebrew: Bool {
        allEntries.contains(where: \.usesHomebrew) && !allEntries.contains(where: \.providesHomebrew)
    }
}
