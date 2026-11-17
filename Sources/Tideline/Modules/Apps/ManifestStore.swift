import Foundation
import TidelineCore

final class AppsSettings {
    static let shared = AppsSettings()
    private let defaults = UserDefaults.standard

    /// Where the manifest lives until changed in Settings: a file of this
    /// Mac's own, made from the bundled starter the first time it is read.
    /// A Mac that ran Tideline before this keeps its source (`OptInDefaults`).
    static let defaultSource = PersonalManifest.path
    static let defaultSyncHours = 6.0

    private enum Key {
        static let source = "apps.manifestSource"
        static let autoInstall = "apps.autoInstall"
        static let syncHours = "apps.syncIntervalHours"
        static let hidden = "apps.hiddenRows"
        static let notified = "apps.notifiedRows"
    }

    private init() {
        // Automatic installs are opt-in, like App Manager itself.
        defaults.register(defaults: [Key.source: Self.defaultSource, Key.autoInstall: false])
    }

    var manifestSourceText: String {
        get { defaults.string(forKey: Key.source) ?? Self.defaultSource }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.source) }
    }

    var manifestSource: URL? { ManifestLocation.parse(manifestSourceText) }

    /// This Mac's switch. The manifest's `settings.auto_install` can turn
    /// automatic installs off for every Mac, but not on for one that said no.
    var autoInstall: Bool {
        get { defaults.bool(forKey: Key.autoInstall) }
        set { defaults.set(newValue, forKey: Key.autoInstall) }
    }

    /// Rows hidden from the Apps list on this Mac, by row id
    /// (`app:<id>` or `browser:<id>`).
    var hiddenRows: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.hidden) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.hidden) }
    }

    /// Rows already announced in a notification, so each is announced once
    /// until it is resolved.
    var notifiedRows: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.notified) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.notified) }
    }

    /// Local override; nil defers to the manifest, then to six hours.
    var syncIntervalHours: Double? {
        get { defaults.object(forKey: Key.syncHours) as? Double }
        set { defaults.set(newValue, forKey: Key.syncHours) }
    }
}

/// Fetches, caches and parses the manifest.
///
/// Order of preference: a fresh copy from the configured source, the last copy
/// that parsed (so an offline launch still knows the list), and finally the
/// starter manifest bundled into the app: browsers, and no apps or routines.
@MainActor
final class ManifestStore: ObservableObject {
    enum Origin: Equatable {
        case none
        case bundled
        case cache(fetched: Date)
        case source(fetched: Date)

        var label: String {
            switch self {
            case .none: return "No manifest loaded"
            case .bundled: return "Using the starter manifest bundled with Tideline"
            case let .cache(date): return "Using the cached copy from \(date.formatted(.relative(presentation: .named)))"
            case let .source(date): return "Synced \(date.formatted(.relative(presentation: .named)))"
            }
        }
    }

    @Published private(set) var manifest: Manifest?
    @Published private(set) var issues: [ManifestIssue] = []
    @Published private(set) var origin: Origin = .none
    @Published private(set) var lastError: String?
    @Published private(set) var isSyncing = false

    /// What relative paths in the manifest (browser icons) resolve against.
    private(set) var baseURL: URL?

    private let settings = AppsSettings.shared
    private static let maxSize = 1_000_000

    private struct Metadata: Codable {
        var source: String
        var etag: String?
        var fetched: Date
    }

    /// Loads whatever is on disk, without touching the network.
    func loadLocal() {
        // A file on this Mac is as quick to read as the cache, and never stale.
        if let source = settings.manifestSource, source.isFileURL {
            if PersonalManifest.isPersonal(source) { Self.createPersonalManifest() }
            if let text = try? String(contentsOf: source, encoding: .utf8), apply(text, base: source) {
                origin = .source(fetched: Date())
                return
            }
        }
        if let metadata = readMetadata(), metadata.source == settings.manifestSource?.absoluteString,
           let text = try? String(contentsOf: Paths.cachedManifest, encoding: .utf8),
           apply(text, base: URL(string: metadata.source) ?? settings.manifestSource) {
            origin = .cache(fetched: metadata.fetched)
            return
        }
        loadBundled()
    }

    /// The starter manifest in the app bundle (its browser icons are in icons/).
    nonisolated static var bundledStarter: URL? { Bundle.main.url(forResource: "starter-manifest", withExtension: "yaml") }

    /// Makes this Mac's own manifest from the starter, the first time it is
    /// the source.
    static func createPersonalManifest() {
        guard let starter = bundledStarter else { return }
        do {
            let icons = Bundle.main.resourceURL?.appendingPathComponent("icons", isDirectory: true)
            if try PersonalManifest.createIfMissing(at: PersonalManifest.url, starter: starter, icons: icons) {
                Log.apps.info("Created this Mac's manifest at \(PersonalManifest.url.path, privacy: .public)")
            }
        } catch {
            Log.apps.error("Could not create \(PersonalManifest.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func loadBundled() {
        guard let url = Self.bundledStarter,
              let text = try? String(contentsOf: url, encoding: .utf8),
              apply(text, base: url) else {
            origin = .none
            return
        }
        origin = .bundled
    }

    /// Re-reads the source. Returns true when the manifest changed.
    @discardableResult
    func sync() async -> Bool {
        guard !isSyncing else { return false }
        guard let source = settings.manifestSource else {
            lastError = "The manifest source is not a valid https URL or file path."
            return false
        }
        isSyncing = true
        defer { isSyncing = false }

        do {
            let before = manifest
            if PersonalManifest.isPersonal(source) { Self.createPersonalManifest() }
            if source.isFileURL {
                let text = try String(contentsOf: source, encoding: .utf8)
                guard apply(text, base: source) else { return false }
                origin = .source(fetched: Date())
            } else {
                try await fetchRemote(source)
            }
            lastError = nil
            if let manifest {
                Log.apps.info("Manifest from \(source.absoluteString, privacy: .public): \(manifest.apps.count) apps, \(manifest.browsers.count) browsers, \(self.issues.count) issues")
            }
            return manifest != before
        } catch {
            lastError = describe(error)
            Log.apps.error("Manifest sync failed: \(self.lastError ?? "", privacy: .public)")
            if manifest == nil { loadLocal() }
            return false
        }
    }

    /// How a source is fetched. A file on GitHub goes through the contents
    /// API, which answers with the current version, where the raw host can
    /// serve a five-minute-old copy (or a cached 404) after a change.
    nonisolated static func request(for source: URL) -> URLRequest {
        guard let file = GitHubFile(url: source) else {
            var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
            return request
        }
        var request = URLRequest(url: file.contentsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
        return request
    }

    /// Takes a manifest that was just saved, without waiting for a sync.
    /// Returns false (with `lastError` set) if it does not parse.
    @discardableResult
    func adopt(_ text: String, from source: URL) -> Bool {
        guard apply(text, base: source) else { return false }
        lastError = nil
        let fetched = Date()
        if !source.isFileURL {
            Paths.ensure(Paths.support)
            try? Data(text.utf8).write(to: Paths.cachedManifest, options: .atomic)
            // No ETag: the next sync fetches in full and confirms the save.
            writeMetadata(Metadata(source: source.absoluteString, etag: nil, fetched: fetched))
        }
        origin = .source(fetched: fetched)
        return true
    }

    private func fetchRemote(_ source: URL) async throws {
        var request = Self.request(for: source)
        let metadata = readMetadata()
        // Only ask "has it changed?" when what is loaded came from this source.
        let loadedFromThisSource: Bool = {
            guard let metadata, metadata.source == source.absoluteString, manifest != nil else { return false }
            switch origin {
            case .cache, .source: return true
            case .none, .bundled: return false
            }
        }()
        if loadedFromThisSource, let etag = metadata?.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        // Needed for a private repository; harmless for a public one.
        let auth = await GitHubAuth.authorize(&request)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

        switch http.statusCode {
        case 304:
            let fetched = Date()
            writeMetadata(Metadata(source: source.absoluteString, etag: metadata?.etag, fetched: fetched))
            origin = .source(fetched: fetched)
        case 200:
            guard data.count <= Self.maxSize else { throw SyncError.tooLarge }
            let text = String(decoding: data, as: UTF8.self)
            guard apply(text, base: source) else { throw SyncError.invalid(lastError ?? "invalid manifest") }
            Paths.ensure(Paths.support)
            try data.write(to: Paths.cachedManifest, options: .atomic)
            let fetched = Date()
            writeMetadata(Metadata(source: source.absoluteString,
                                   etag: http.value(forHTTPHeaderField: "ETag"), fetched: fetched))
            origin = .source(fetched: fetched)
        case 404:
            // GitHub answers 404, not 401, for a private file fetched without
            // a token, so the two cases need different advice.
            throw SyncError.notFound(source, authenticated: auth != nil)
        case 401, 403, 429:
            if http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" { throw SyncError.rateLimited }
            throw SyncError.refused(http.statusCode, auth)
        default:
            throw SyncError.http(http.statusCode)
        }
    }

    /// Parses and, if it is usable, adopts `text`. A manifest that fails to
    /// parse never replaces one that worked.
    private func apply(_ text: String, base: URL?) -> Bool {
        do {
            let result = try Manifest.parse(text)
            manifest = result.manifest
            issues = result.issues
            baseURL = base
            return true
        } catch {
            lastError = describe(error)
            return false
        }
    }

    enum SyncError: LocalizedError {
        case tooLarge
        case invalid(String)
        case notFound(URL, authenticated: Bool)
        case refused(Int, GitHubAuth.Origin?)
        case rateLimited
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "The manifest is over 1 MB, which is not a manifest."
            case let .invalid(message): return message
            case let .notFound(url, authenticated) where authenticated:
                return "Nothing at \(url.absoluteString) (404), even signed in to GitHub. Check the path and branch, and that the token can read that repository."
            case let .notFound(url, _):
                let signIn = GitHubAuth.allowedHosts.contains(url.host ?? "")
                    ? " If the repository is private, run `gh auth login` or save a token in Settings > Apps."
                    : ""
                return "Nothing at \(url.absoluteString) (404). Push manifest.yaml there, or pick another source." + signIn
            case .rateLimited:
                return "GitHub's API limit for signed-out requests (60 an hour) was reached. Sign in with `gh auth login`, or wait for it to reset."
            case let .refused(code, origin):
                return "GitHub refused \(origin.map { $0.label } ?? "the request") (HTTP \(code)). The token may have expired or lack read access."
            case let .http(code): return "The manifest source answered HTTP \(code)."
            }
        }
    }

    private func describe(_ error: Error) -> String {
        if let error = error as? ManifestError { return error.description }
        return error.localizedDescription
    }

    private func readMetadata() -> Metadata? {
        guard let data = try? Data(contentsOf: Paths.manifestMetadata) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Metadata.self, from: data)
    }

    private func writeMetadata(_ metadata: Metadata) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(metadata) else { return }
        Paths.ensure(Paths.support)
        try? data.write(to: Paths.manifestMetadata, options: .atomic)
    }
}
