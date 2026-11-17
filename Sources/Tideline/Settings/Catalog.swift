import AppKit
import TidelineCore
import SwiftUI

// MARK: - Model

/// Search the Mac App Store and Homebrew, and add what you find to the
/// manifest without touching YAML.
@MainActor
final class CatalogModel: ObservableObject {
    enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case appStore = "App Store"
        case homebrew = "Homebrew"
        var id: String { rawValue }
    }

    enum IndexState: Equatable {
        case idle
        case loading
        case ready(count: Int, updated: Date)
        case failed(String)
    }

    enum Status: Equatable {
        case none
        case installed
        case inManifest(String)
    }

    /// One pending "Add…": the entry as it will be written, plus what the
    /// sheet tells you about it.
    struct AddRequest: Identifiable {
        let id = UUID()
        var draft: EntryDraft
        let origin: String
        let detection: String
        let team: String
    }

    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    @Published var scope: Scope = .all {
        didSet { if scope != oldValue { scheduleSearch(immediately: true) } }
    }
    @Published private(set) var storeResults: [AppStoreApp] = []
    @Published private(set) var caskResults: [CaskInfo] = []
    @Published private(set) var isSearchingStore = false
    @Published private(set) var storeError: String?
    @Published private(set) var indexState: IndexState = .idle
    @Published var request: AddRequest?
    @Published private(set) var isAdding = false
    @Published var addError: String?
    @Published var notice: String?

    let apps: AppsModule
    private var casks: [CaskInfo] = []
    private var installed: [String: URL] = [:]
    private var searchTask: Task<Void, Never>?

    /// The store to search: this Mac's region, falling back to the US.
    private let country = (Locale.current.region?.identifier ?? "US").lowercased()

    init(apps: AppsModule) {
        self.apps = apps
    }

    func appeared() {
        installed = AppLocator.indexApplicationFolders()
        if case .idle = indexState { Task { await loadIndex() } }
    }

    // MARK: Homebrew index

    private static var indexFile: URL { Paths.support.appendingPathComponent("Catalog/cask.json") }
    private static var indexMeta: URL { Paths.support.appendingPathComponent("Catalog/cask-meta.json") }
    private static let indexURL = URL(string: "https://formulae.brew.sh/api/cask.json")!
    private static let indexMaxAge: TimeInterval = 24 * 3600

    private struct IndexMeta: Codable {
        var etag: String?
        var fetched: Date
    }

    /// Uses the cached copy of Homebrew's cask list, refreshing it when it is
    /// a day old (or on request). The download is about 2 MB compressed.
    func loadIndex(force: Bool = false) async {
        indexState = .loading
        let meta = (try? Data(contentsOf: Self.indexMeta)).flatMap { try? JSONDecoder().decode(IndexMeta.self, from: $0) }
        let hasCache = FileManager.default.fileExists(atPath: Self.indexFile.path)

        if hasCache, let meta, !force, Date().timeIntervalSince(meta.fetched) < Self.indexMaxAge {
            await parseIndex(fetched: meta.fetched)
            return
        }
        do {
            var request = URLRequest(url: Self.indexURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
            if hasCache, let etag = meta?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let now = Date()
            if status == 200 {
                Paths.ensure(Self.indexFile.deletingLastPathComponent())
                try data.write(to: Self.indexFile, options: .atomic)
            } else if !(status == 304 && hasCache) {
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "Homebrew's catalog answered HTTP \(status)."])
            }
            let etag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag") ?? meta?.etag
            if let encoded = try? JSONEncoder().encode(IndexMeta(etag: etag, fetched: now)) {
                try? encoded.write(to: Self.indexMeta, options: .atomic)
            }
            await parseIndex(fetched: now)
        } catch {
            // An old catalog beats none.
            if hasCache {
                await parseIndex(fetched: meta?.fetched ?? .distantPast)
            } else {
                indexState = .failed(error.localizedDescription)
            }
        }
    }

    private func parseIndex(fetched: Date) async {
        let file = Self.indexFile
        let parsed = await Task.detached(priority: .userInitiated) { () -> [CaskInfo]? in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? CaskCatalog.parse(data)
        }.value
        guard let parsed else {
            indexState = .failed("Homebrew's catalog could not be read.")
            return
        }
        casks = parsed
        indexState = .ready(count: parsed.count, updated: fetched)
        scheduleSearch(immediately: true)
    }

    // MARK: Searching

    func scheduleSearch(immediately: Bool = false) {
        searchTask?.cancel()
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else {
            storeResults = []
            caskResults = []
            storeError = nil
            isSearchingStore = false
            return
        }
        caskResults = scope == .appStore ? [] : CaskCatalog.search(casks, for: term)
        guard scope != .homebrew else {
            storeResults = []
            return
        }
        searchTask = Task { [weak self] in
            // Apple's search API is rate-limited; wait for a pause in typing.
            if !immediately { try? await Task.sleep(nanoseconds: 450_000_000) }
            guard !Task.isCancelled else { return }
            await self?.searchStore(term)
        }
    }

    private func searchStore(_ term: String) async {
        isSearchingStore = true
        storeError = nil
        defer { if !Task.isCancelled { isSearchingStore = false } }
        do {
            var request = URLRequest(url: AppStoreSearch.searchURL(term: term, country: country), timeoutInterval: 20)
            request.setValue("Tideline", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                storeError = "The App Store search answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0); try again in a minute."
                return
            }
            // Apps with no bundle identifier cannot be detected, so cannot be managed.
            storeResults = try JSONDecoder().decode(AppStoreSearch.Response.self, from: data).results.filter { $0.bundleId != nil }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            storeError = error.localizedDescription
        }
    }

    // MARK: Status

    private var manifestEntries: [AppEntry] { apps.store.manifest?.allEntries ?? [] }

    func status(of app: AppStoreApp) -> Status {
        if let entry = manifestEntries.first(where: { entry in
            entry.sources.contains(.mas(id: app.trackId))
                || app.bundleId.map { id in entry.bundleIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame } } == true
        }) { return .inManifest(entry.name) }
        return installedURL(bundleID: app.bundleId) != nil ? .installed : .none
    }

    func status(of cask: CaskInfo) -> Status {
        if let entry = manifestEntries.first(where: { entry in
            entry.sources.contains(.brew(cask: cask.token))
                || entry.bundleIDs.contains { id in cask.bundleIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame } }
        }) { return .inManifest(entry.name) }
        return installedURL(for: cask) != nil ? .installed : .none
    }

    func installedURL(bundleID: String?) -> URL? {
        guard let bundleID else { return nil }
        if let url = installed[bundleID.lowercased()] { return url }
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
            .first { !Inventory.isEphemeralLocation($0.path) }
    }

    func installedURL(for cask: CaskInfo) -> URL? {
        for id in cask.bundleIDs { if let url = installedURL(bundleID: id) { return url } }
        guard let name = cask.appBundleName else { return nil }
        let url = URL(fileURLWithPath: "/Applications/\(name)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Adding

    func beginAdding(_ app: AppStoreApp) {
        addError = nil
        request = AddRequest(
            draft: EntryDraft(appStore: app),
            origin: "Mac App Store · \(app.sellerName ?? "unknown developer") · \(app.formattedPrice ?? "")",
            detection: "Bundle ID \(app.bundleId ?? "?"), from the App Store.",
            team: "No team pin needed: Apple signs and delivers App Store apps. Tideline opens the App Store page when it is missing."
        )
    }

    /// For an app this Mac already has, the real bundle ID and signing team
    /// replace Homebrew's guesses, so the entry can install unattended.
    func beginAdding(_ cask: CaskInfo) {
        addError = nil
        Task {
            var bundleID: String?, team: CodeSignature.Info?
            if let url = installedURL(for: cask) {
                bundleID = AppLocator.bundleIdentifier(of: url)
                team = await CodeSignature.info(of: url)
            }
            let draft = EntryDraft(cask: cask, installedBundleID: bundleID, installedTeamID: team?.teamID)
            let detection: String
            if let bundleID {
                detection = "Bundle ID \(bundleID), read from the copy installed on this Mac."
            } else if let guess = draft.bundleIDs.first {
                detection = "Bundle ID \(guess), from Homebrew's uninstall rules. If it is wrong, installs stop at the bundle ID check."
            } else {
                detection = "By path, \(draft.paths.first ?? "unknown"): Homebrew does not say what its bundle ID is."
            }
            let teamNote: String
            if let teamID = team?.teamID {
                teamNote = "Pinned to team \(teamID) (\(team?.authority ?? "read from the installed copy")), so it can install unattended."
            } else {
                teamNote = "Not pinned yet, so installing it takes a click. Once it is installed, Pin Team in the Apps list allows unattended installs."
            }
            request = AddRequest(
                draft: draft,
                origin: "Homebrew cask \(cask.token)" + (cask.version.map { " · \($0)" } ?? ""),
                detection: detection,
                team: teamNote
            )
        }
    }

    func add(_ draft: EntryDraft) async -> Bool {
        isAdding = true
        addError = nil
        defer { isAdding = false }
        do {
            try await apps.editManifest("Add \(draft.name) to the manifest") {
                try ManifestWriter.adding(draft, to: $0).text
            }
            notice = "Added \(draft.name). Every Mac picks it up on its next sync."
            request = nil
            return true
        } catch {
            addError = error.localizedDescription
            return false
        }
    }
}

// MARK: - Window

@MainActor
final class CatalogWindowController: NSWindowController {
    let model: CatalogModel

    init(apps: AppsModule) {
        model = CatalogModel(apps: apps)
        let host = NSHostingController(rootView: CatalogView(model: model).environmentObject(apps))
        let window = NSWindow(contentViewController: host)
        window.title = "Add Apps"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 780, height: 640))
        window.contentMinSize = NSSize(width: 600, height: 420)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TidelineCatalog")
        super.init(window: window)
        if !window.setFrameUsingName("TidelineCatalog") { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(query: String? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        model.appeared()
        if let query { model.query = query }
    }
}

// MARK: - Views

struct CatalogView: View {
    @ObservedObject var model: CatalogModel
    @EnvironmentObject private var apps: AppsModule

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                emptyState
            } else {
                results
            }
            Divider()
            footer
        }
        .sheet(item: $model.request) { request in
            AddEntrySheet(model: model, request: request)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search the App Store and Homebrew", text: $model.query)
                .textFieldStyle(.plain)
                .font(.title3)
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            Picker("", selection: $model.scope) {
                ForEach(CatalogModel.Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(12)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.2x2").font(.system(size: 40)).foregroundStyle(.tertiary)
            Text("Find an app to add to your manifest").font(.title3)
            Text("Mac App Store apps are found through Apple's search; everything else through Homebrew's catalog. Adding one commits it to the manifest, and every Mac picks it up on its next sync.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack {
                ForEach(["Raycast", "Windows App", "Unread", "Brave"], id: \.self) { suggestion in
                    Button(suggestion) { model.query = suggestion }.controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var results: some View {
        List {
            if model.scope != .homebrew {
                Section("Mac App Store") {
                    if model.isSearchingStore && model.storeResults.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Searching the App Store…").foregroundStyle(.secondary) }
                    } else if let error = model.storeError {
                        Text(error).font(.callout).foregroundStyle(.orange)
                    } else if model.storeResults.isEmpty {
                        Text("No App Store apps match.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.storeResults) { app in
                        CatalogRow(
                            icon: .remote(app.artworkUrl100), name: app.trackName,
                            subtitle: [app.sellerName, app.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · "),
                            summary: app.description, badges: [("App Store", .blue), (app.formattedPrice ?? (app.isFree ? "Free" : "Paid"), .gray)],
                            status: model.status(of: app), link: app.pageURL,
                            add: { model.beginAdding(app) }
                        )
                    }
                }
            }
            if model.scope != .appStore {
                Section("Homebrew") {
                    switch model.indexState {
                    case .loading where model.caskResults.isEmpty:
                        HStack { ProgressView().controlSize(.small); Text("Loading Homebrew's catalog…").foregroundStyle(.secondary) }
                    case let .failed(message):
                        Text(message).font(.callout).foregroundStyle(.orange)
                    default:
                        if model.caskResults.isEmpty {
                            Text("No Homebrew apps match.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.caskResults) { cask in
                        let installedURL = model.installedURL(for: cask)
                        CatalogRow(
                            icon: installedURL.map { .local($0) } ?? .symbol("shippingbox"), name: cask.name,
                            subtitle: ["brew: \(cask.token)", cask.version].compactMap { $0 }.joined(separator: " · "),
                            summary: cask.summary,
                            badges: [("Homebrew", .orange)] + (cask.github != nil ? [("GitHub releases", .purple)] : [])
                                + (cask.deprecated ? [("Deprecated", .red)] : []),
                            status: model.status(of: cask), link: cask.homepage.flatMap(URL.init(string:)),
                            add: { model.beginAdding(cask) }
                        )
                    }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            switch model.indexState {
            case let .ready(count, updated):
                Text("Homebrew: \(count.formatted()) apps, updated \(updated.formatted(.relative(presentation: .named)))")
            case .loading:
                Text("Loading Homebrew's catalog…")
            case .failed:
                Text("Homebrew's catalog is unavailable")
            case .idle:
                EmptyView()
            }
            Button { Task { await model.loadIndex(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh Homebrew's catalog")
            Spacer()
            if let notice = model.notice {
                Text(notice).foregroundStyle(.green)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(10)
    }
}

private struct CatalogRow: View {
    enum Icon {
        case remote(URL?)
        case local(URL)
        case symbol(String)
    }

    let icon: Icon
    let name: String
    let subtitle: String
    let summary: String?
    let badges: [(String, Color)]
    let status: CatalogModel.Status
    let link: URL?
    let add: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            iconView.frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.semibold))
                    ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in Badge(badge.0, color: badge.1) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                if let summary {
                    Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                switch status {
                case let .inManifest(entry):
                    Label("In manifest", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                        .help("Listed as \(entry)")
                case .installed:
                    Button("Add…", action: add)
                    Text("Installed here").font(.caption2).foregroundStyle(.secondary)
                case .none:
                    Button("Add…", action: add)
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if let link { Button("Open Web Page") { NSWorkspace.shared.open(link) } }
        }
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case let .remote(url):
            AsyncImage(url: url) { image in
                image.resizable().clipShape(RoundedRectangle(cornerRadius: 9))
            } placeholder: {
                RoundedRectangle(cornerRadius: 9).fill(.quaternary)
            }
        case let .local(url):
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        case let .symbol(name):
            Image(systemName: name).font(.system(size: 26)).foregroundStyle(.tertiary)
        }
    }
}

private struct AddEntrySheet: View {
    @ObservedObject var model: CatalogModel
    @ViewState var request: CatalogModel.AddRequest
    @Environment(\.dismiss) private var dismiss

    init(model: CatalogModel, request: CatalogModel.AddRequest) {
        self.model = model
        _request = State(initialValue: request)
    }

    private var autoInstall: Binding<Bool> {
        Binding(
            get: { request.draft.autoInstall ?? !request.draft.isBrowser },
            set: { request.draft.autoInstall = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add \(request.draft.name) to the manifest").font(.title3.weight(.semibold))
            Text(request.origin).font(.caption).foregroundStyle(.secondary)

            Form {
                Picker("Section", selection: $request.draft.isBrowser) {
                    Text("Apps").tag(false)
                    Text("Browsers").tag(true)
                }
                .pickerStyle(.segmented)
                Toggle("Install automatically when it is missing", isOn: autoInstall)
                Toggle("Open it after installing", isOn: $request.draft.openAfterInstall)
                LabeledContent("Sources") {
                    Text(request.draft.sources.map(\.description).joined(separator: " → ")).multilineTextAlignment(.trailing)
                }
                LabeledContent("Detected by") { Text(request.detection).multilineTextAlignment(.trailing) }
                LabeledContent("Signing team") { Text(request.team).multilineTextAlignment(.trailing) }
            }
            .formStyle(.grouped)
            .font(.callout)

            Text("Adds to manifest.yaml:").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(ManifestWriter.entryYAML(request.draft, indent: ""))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 120)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))

            if let error = model.addError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.isAdding ? "Adding…" : addLabel) {
                    Task { if await model.add(request.draft) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isAdding)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var addLabel: String {
        AppsSettings.shared.manifestSource.map { GitHubFile(url: $0) != nil } == true ? "Add & Commit" : "Add & Save"
    }
}
