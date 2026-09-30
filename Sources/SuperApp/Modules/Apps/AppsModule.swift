import AppKit
import SuperAppCore
import UserNotifications

/// App Manager: keeps the apps in the manifest installed.
///
/// On launch it loads the cached (or bundled) manifest, then syncs from the
/// source. After every sync it takes stock of what is installed and, when
/// automatic installs are on, installs whatever is missing, one app at a time.
/// Apps that need a password (installer packages) wait for a click.
@MainActor
final class AppsModule: ObservableObject {
    enum State: Equatable {
        case installed(version: String?, path: String)
        case outdated(version: String?, required: String, path: String)
        /// A required app that is not installed. `blocker` says why it will
        /// not install on its own, if it will not.
        case missing(blocker: String?)
        /// An entry with `auto_install: false` that is not installed.
        case optional
        case queued
        case installing(String)
        case needsApproval(String)
        case needsTerminal(String)
        case failed(String)

        var isInstalled: Bool {
            if case .installed = self { return true }
            return false
        }

        /// Wants a person to look at it.
        var needsAttention: Bool {
            switch self {
            case .outdated, .needsApproval, .needsTerminal, .failed: return true
            case .missing(let blocker): return blocker != nil
            default: return false
            }
        }

        var isBusy: Bool {
            switch self {
            case .queued, .installing: return true
            default: return false
            }
        }
    }

    struct Row: Identifiable, Equatable {
        let entry: AppEntry
        let isBrowser: Bool
        var state: State
        var id: String { (isBrowser ? "browser:" : "app:") + entry.id }
    }

    @Published private(set) var rows: [Row] = []
    let store = ManifestStore()
    let settings = AppsSettings.shared

    /// Called whenever the manifest changes, so Default Browser can follow.
    var onManifestChanged: ((Manifest?, URL?) -> Void)?

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var lastSync: Date?
    /// Outcomes that outlive an inventory refresh: failures, pending approvals.
    private var sticky: [String: State] = [:]
    private var queue: [(row: String, userInitiated: Bool, upgrade: Bool)] = []
    private var worker: Task<Void, Never>?
    private(set) var isRunning = false

    var syncIntervalHours: Double {
        settings.syncIntervalHours ?? store.manifest?.settings.syncIntervalHours ?? AppsSettings.defaultSyncHours
    }

    /// False while the App Manager module is switched off. The manifest is
    /// still synced then, because Default Browser reads its browser list.
    var managesApps = true {
        didSet { refreshInventory() }
    }

    /// The module, this Mac's switch and the manifest all have to allow it.
    var autoInstallEnabled: Bool {
        managesApps && settings.autoInstall && (store.manifest?.settings.autoInstall ?? true)
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        store.loadLocal()
        manifestChanged()

        // Check every quarter hour whether a sync is due, rather than one long
        // timer that sleep would stretch.
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncIfDue() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 10_000_000_000) // let the network come back
                await self?.syncIfDue()
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await sync()
        }
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        wakeObserver.map { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        wakeObserver = nil
        queue.removeAll()
    }

    private func syncIfDue() async {
        guard isRunning else { return }
        let due = lastSync.map { Date().timeIntervalSince($0) >= syncIntervalHours * 3600 } ?? true
        if due { await sync() }
    }

    // MARK: Sync

    /// A failure stays put until someone clicks Retry, SuperApp relaunches, or
    /// the manifest changes: editing the entry is usually the fix, so a new
    /// manifest gets a fresh attempt at everything.
    func sync() async {
        let changed = await store.sync()
        lastSync = Date()
        if changed {
            sticky.removeAll()
            manifestChanged()
        } else {
            refreshInventory()
        }
        installMissingAutomatically()
    }

    /// A different source means a different list; forget the old one's cache.
    func sourceChanged() {
        sticky.removeAll()
        store.loadLocal()
        manifestChanged()
        Task { await sync() }
    }

    private func manifestChanged() {
        onManifestChanged?(store.manifest, store.baseURL)
        refreshInventory()
    }

    // MARK: Inventory

    func refreshInventory() {
        let manifest = store.manifest ?? Manifest()
        let index = AppLocator.indexApplicationFolders()
        var newRows: [Row] = []

        func add(_ entry: AppEntry, isBrowser: Bool) {
            let id = (isBrowser ? "browser:" : "app:") + entry.id
            // A browser with nowhere to install from is only there to be switched to.
            if isBrowser && entry.sources.isEmpty { return }
            let installed = AppLocator.find(entry, folderIndex: index)
            let state: State
            if let busy = rows.first(where: { $0.id == id })?.state, busy.isBusy {
                state = busy
            } else {
                switch Inventory.status(of: entry, installed: installed) {
                case let .installed(app):
                    sticky[id] = nil
                    state = .installed(version: app.version, path: app.path)
                case let .outdated(app, required):
                    state = sticky[id] ?? .outdated(version: app.version, required: required, path: app.path)
                case .missing where !entry.autoInstall:
                    state = sticky[id] ?? .optional
                case .missing:
                    let blocker = Inventory.autoInstallBlocker(for: entry, autoInstallEnabled: autoInstallEnabled)
                    state = sticky[id] ?? .missing(blocker: blocker)
                }
            }
            newRows.append(Row(entry: entry, isBrowser: isBrowser, state: state))
        }

        manifest.apps.forEach { add($0, isBrowser: false) }
        manifest.browsers.forEach { add($0.app, isBrowser: true) }
        rows = newRows
    }

    var appRows: [Row] { rows.filter { !$0.isBrowser } }
    var browserRows: [Row] { rows.filter(\.isBrowser) }

    var summary: (installed: Int, total: Int, attention: Int) {
        let apps = appRows
        return (apps.filter { $0.state.isInstalled }.count, apps.count,
                rows.filter { $0.state.needsAttention }.count)
    }

    // MARK: Installing

    private func installMissingAutomatically() {
        guard autoInstallEnabled else { return }
        for row in rows {
            guard case .missing = row.state,
                  Inventory.autoInstallBlocker(for: row.entry, autoInstallEnabled: true) == nil else { continue }
            enqueue(row.id, userInitiated: false)
        }
    }

    /// A click on Install, Update or Retry. May show a password prompt.
    func install(_ row: Row) {
        sticky[row.id] = nil
        enqueue(row.id, userInitiated: true)
    }

    func installAllMissing() {
        for row in rows {
            switch row.state {
            case .missing, .failed, .needsApproval: install(row)
            // Optional entries stay optional; they install one click at a time.
            default: continue
            }
        }
    }

    func openTerminal(for row: Row) {
        guard case let .needsTerminal(command) = row.state else { return }
        do {
            try Homebrew.openInTerminal(command)
        } catch {
            setState(.failed(error.localizedDescription), for: row.id)
        }
    }

    private func enqueue(_ id: String, userInitiated: Bool) {
        guard !queue.contains(where: { $0.row == id }),
              let row = rows.first(where: { $0.id == id }), !row.state.isBusy else { return }
        // A copy already on disk (outdated, or a retried upgrade) gets replaced.
        let upgrade = AppLocator.find(row.entry) != nil
        queue.append((id, userInitiated, upgrade))
        setState(.queued, for: id)
        if worker == nil {
            worker = Task { [weak self] in
                await self?.drainQueue()
                self?.worker = nil
            }
        }
    }

    private func drainQueue() async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            guard let row = rows.first(where: { $0.id == job.row }) else { continue }
            await perform(row, userInitiated: job.userInitiated, upgrade: job.upgrade)
        }
        refreshInventory()
    }

    private func perform(_ row: Row, userInitiated: Bool, upgrade: Bool) async {
        let id = row.id
        let installer = Installer(
            entry: row.entry, allowAdminPrompt: userInitiated, replaceExisting: upgrade
        ) { [weak self] phase in
            self?.setState(.installing(phase.label), for: id)
        }
        setState(.installing("Starting…"), for: id)

        do {
            let report = try await installer.run()
            sticky[id] = nil
            setState(.installed(version: report.version, path: report.url.path), for: id)
            InstallLog.record(row.entry, source: report.source, outcome: "installed", path: report.url.path, version: report.version)
            Log.apps.info("Installed \(row.entry.name, privacy: .public) from \(report.source.description, privacy: .public)")
            if row.entry.openAfterInstall {
                NSWorkspace.shared.openApplication(at: report.url, configuration: .init(), completionHandler: nil)
            }
            if !userInitiated { Notifier.post("Installed \(row.entry.name)", body: "From \(report.source).") }
        } catch let failure as InstallFailure {
            let state: State
            switch failure {
            case let .needsApproval(reason): state = .needsApproval(reason)
            case let .needsTerminal(command): state = .needsTerminal(command)
            case .cancelled: state = row.entry.autoInstall ? .missing(blocker: "the install was cancelled") : .optional
            default: state = .failed(failure.localizedDescription)
            }
            record(state, for: row, failure.localizedDescription, notify: !userInitiated)
        } catch {
            record(.failed(error.localizedDescription), for: row, error.localizedDescription, notify: !userInitiated)
        }
    }

    private func record(_ state: State, for row: Row, _ message: String, notify: Bool) {
        sticky[row.id] = state
        setState(state, for: row.id)
        InstallLog.record(row.entry, source: nil, outcome: "not installed: \(message)", path: nil, version: nil)
        Log.apps.error("\(row.entry.name, privacy: .public): \(message, privacy: .public)")
        if notify { Notifier.post("\(row.entry.name) needs attention", body: message) }
    }

    private func setState(_ state: State, for id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = state
    }
}

// MARK: - Install log

/// `~/Library/Application Support/SuperApp/install-log.jsonl`: one line per
/// attempt, so "what did SuperApp put on this Mac, and from where?" always has
/// an answer.
enum InstallLog {
    static func record(_ entry: AppEntry, source: InstallSource?, outcome: String, path: String?, version: String?) {
        var line: [String: String] = [
            "date": ISO8601DateFormatter().string(from: Date()),
            "id": entry.id,
            "name": entry.name,
            "outcome": outcome,
        ]
        line["source"] = source?.description
        line["path"] = path
        line["version"] = version
        line["team_id"] = entry.teamID
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        Paths.ensure(Paths.support)
        if let handle = try? FileHandle(forWritingTo: Paths.installLog) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: Paths.installLog)
        }
    }
}

// MARK: - Notifications

/// Banners for things that happened while nobody was looking: an unattended
/// install, or one that needs a click. Asks for permission the first time.
enum Notifier {
    static func post(_ title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
