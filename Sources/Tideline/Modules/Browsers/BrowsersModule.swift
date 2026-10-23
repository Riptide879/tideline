import AppKit
import TidelineCore
import UniformTypeIdentifiers

/// One row in the browser list: a manifest entry, an installed browser, or both.
struct BrowserItem: Identifiable, Equatable {
    /// Lower-cased bundle identifier; stable across launches.
    var id: String { bundleID.lowercased() }
    let bundleID: String
    let name: String
    let appURL: URL?
    /// Present when the manifest lists this browser.
    let entry: BrowserEntry?

    var isInstalled: Bool { appURL != nil }
    var fromManifest: Bool { entry != nil }
    var wantsLauncher: Bool { entry?.launcher ?? true }
}

final class BrowserSettings {
    static let shared = BrowserSettings()
    private let defaults = UserDefaults.standard

    private enum Key {
        static let launcherFolder = "browsers.launcherFolder"
        static let showDiscovered = "browsers.showDiscovered"
        static let hidden = "browsers.hidden"
    }

    private init() {
        defaults.register(defaults: [Key.showDiscovered: true])
    }

    /// Where "Set <Browser> Default.app" launchers go. /Applications by
    /// default, which is where the old build script put its applets, so the
    /// new launchers replace them rather than appearing twice in Spotlight.
    var launcherFolder: URL {
        get { defaults.string(forKey: Key.launcherFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? URL(fileURLWithPath: "/Applications", isDirectory: true) }
        set { defaults.set(newValue.path, forKey: Key.launcherFolder) }
    }

    /// Also list installed browsers the manifest does not mention.
    var showDiscovered: Bool {
        get { defaults.bool(forKey: Key.showDiscovered) }
        set { defaults.set(newValue, forKey: Key.showDiscovered) }
    }

    /// Browsers left out of the menu, by lower-cased bundle identifier.
    var hidden: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.hidden) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.hidden) }
    }
}

/// Default Browser: switch from the menu bar, per-browser icons, and launcher
/// apps. The list comes from the manifest's `browsers:` section plus whatever
/// else is installed that can open web pages.
@MainActor
final class BrowsersModule: ObservableObject {
    @Published private(set) var browsers: [BrowserItem] = []
    @Published private(set) var defaultBundleID: String?
    @Published private(set) var switchingTo: String?
    @Published var message: String?
    /// Bumped whenever an icon changes, so views redraw.
    @Published private(set) var iconRevision = 0

    let settings = BrowserSettings.shared
    /// Called after a switch, so the menu-bar icon can show the new browser.
    var onSwitched: ((BrowserItem, DefaultBrowser.Outcome) -> Void)?

    private var manifestBrowsers: [BrowserEntry] = []
    private var manifestSource: URL?
    private var iconCache: [String: NSImage] = [:]
    private var lastRefresh: Date?

    init() {
        refresh()
    }

    // MARK: List

    func update(manifest: Manifest?, source: URL?) {
        manifestBrowsers = manifest?.browsers ?? []
        manifestSource = source
        refresh()
        Task { await refreshManifestIcons() }
    }

    func refresh() {
        var items: [BrowserItem] = []
        var claimed = Set<String>()

        for entry in manifestBrowsers {
            let installed = entry.app.bundleIDs.lazy.compactMap { id in self.appURL(for: id).map { (id, $0) } }.first
            let bundleID = installed?.0 ?? entry.app.bundleIDs.first ?? entry.id
            items.append(BrowserItem(bundleID: bundleID, name: entry.name, appURL: installed?.1, entry: entry))
            entry.app.bundleIDs.forEach { claimed.insert($0.lowercased()) }
        }

        if settings.showDiscovered {
            var discovered: [String: BrowserItem] = [:]
            for url in discoveredBrowserURLs() {
                guard let bundleID = AppLocator.bundleIdentifier(of: url) else { continue }
                let key = bundleID.lowercased()
                guard !claimed.contains(key), discovered[key] == nil,
                      !bundleID.hasPrefix(LauncherBuilder.bundlePrefix) else { continue }
                let name = FileManager.default.displayName(atPath: url.path)
                discovered[key] = BrowserItem(
                    bundleID: bundleID, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                    appURL: url, entry: nil
                )
            }
            items += discovered.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        // Icons only need reloading when the list itself changed.
        if items != browsers { iconCache.removeAll() }
        browsers = items
        defaultBundleID = DefaultBrowser.currentBundleID
        lastRefresh = Date()
    }

    /// For each menu open: the default browser is always re-read (one cheap
    /// lookup), the full list of installed browsers at most every 30 seconds.
    func refreshIfStale() {
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 30 {
            defaultBundleID = DefaultBrowser.currentBundleID
        } else {
            refresh()
        }
    }

    /// Installed browsers shown in the menu, in list order.
    var menuBrowsers: [BrowserItem] {
        let hidden = settings.hidden
        return browsers.filter { $0.isInstalled && !hidden.contains($0.id) }
    }

    func isDefault(_ item: BrowserItem) -> Bool {
        guard let defaultBundleID else { return false }
        if item.bundleID.caseInsensitiveCompare(defaultBundleID) == .orderedSame { return true }
        return item.entry?.app.bundleIDs.contains { $0.caseInsensitiveCompare(defaultBundleID) == .orderedSame } ?? false
    }

    var defaultBrowser: BrowserItem? { browsers.first(where: isDefault) }

    func setHidden(_ item: BrowserItem, _ hidden: Bool) {
        var set = settings.hidden
        if hidden { set.insert(item.id) } else { set.remove(item.id) }
        settings.hidden = set
        objectWillChange.send()
    }

    /// Apps that open https links *and* HTML files: that pair is what makes a
    /// browser, and it leaves out things like Chrome's web-app shims, which
    /// claim links but not documents.
    private func discoveredBrowserURLs() -> [URL] {
        let html = Set(NSWorkspace.shared.urlsForApplications(toOpen: .html).map(\.standardizedFileURL))
        return DefaultBrowser.installedHandlers()
            .map(\.standardizedFileURL)
            .filter { html.contains($0) && !Inventory.isEphemeralLocation($0.path) }
            // Prefer the copy in /Applications when one browser shows up twice.
            .sorted { $0.path.hasPrefix("/Applications/") && !$1.path.hasPrefix("/Applications/") }
    }

    private func appURL(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
            .first { !Inventory.isEphemeralLocation($0.path) }
    }

    // MARK: Switching

    func item(matching identifier: String) -> BrowserItem? {
        let key = identifier.lowercased()
        return browsers.first { $0.id == key || $0.entry?.id == key
            || ($0.entry?.app.bundleIDs.contains { $0.lowercased() == key } ?? false) }
    }

    func makeDefault(_ item: BrowserItem) async {
        guard item.isInstalled else {
            message = "\(item.name) is not installed."
            return
        }
        switchingTo = item.id
        defer { switchingTo = nil }

        let outcome = await DefaultBrowser.set(item.bundleID)
        defaultBundleID = DefaultBrowser.currentBundleID
        switch outcome {
        case .alreadyDefault: message = "\(item.name) is already the default browser."
        case .confirmed: message = "\(item.name) is now the default browser."
        case .needsManualConfirmation:
            message = "Click “Use \(item.name)” in the dialog. Grant Tideline Accessibility access to have it clicked for you."
        case .notConfirmed:
            message = "macOS did not confirm the change to \(item.name). If its dialog is showing, click “Use \(item.name)”."
        case .kept:
            message = "Kept the current browser."
        case .awaitingConfirmation:
            message = "macOS is asking whether to use \(item.name); answer its dialog."
        }
        Log.browsers.info("Switch to \(item.bundleID, privacy: .public): \(String(describing: outcome), privacy: .public)")
        onSwitched?(item, outcome)
    }

    /// `tideline://browser/<bundle id or manifest id>`, as opened by the
    /// launchers.
    func handle(identifier: String) {
        refresh()
        guard let item = item(matching: identifier) else {
            Log.browsers.error("No browser matches \(identifier, privacy: .public)")
            NSSound.beep()
            return
        }
        Task { await makeDefault(item) }
    }

    // MARK: Icons

    enum IconOrigin { case custom, manifest, app, none }

    func iconOrigin(for item: BrowserItem) -> IconOrigin {
        if IconStore.customIconURL(for: item.bundleID) != nil { return .custom }
        if manifestIconFile(for: item) != nil { return .manifest }
        return item.appURL == nil ? .none : .app
    }

    /// The icon file a launcher should carry, if any beats the app's own.
    func iconFile(for item: BrowserItem) -> URL? {
        IconStore.customIconURL(for: item.bundleID) ?? manifestIconFile(for: item)
    }

    func icon(for item: BrowserItem, size: CGFloat) -> NSImage {
        let key = "\(item.id)@\(Int(size))"
        if let cached = iconCache[key] { return cached }
        let image: NSImage
        if let file = iconFile(for: item), let loaded = NSImage(contentsOf: file) {
            image = loaded
        } else if let appURL = item.appURL {
            image = NSWorkspace.shared.icon(forFile: appURL.path)
        } else {
            image = NSImage(systemSymbolName: "globe", accessibilityDescription: item.name) ?? NSImage()
        }
        let sized = image.copy() as? NSImage ?? image
        sized.size = NSSize(width: size, height: size)
        iconCache[key] = sized
        return sized
    }

    func setCustomIcon(from file: URL, for item: BrowserItem) {
        do {
            try IconStore.importIcon(from: file, for: item.bundleID)
            iconsChanged(for: item)
            message = "New icon for \(item.name)."
        } catch {
            message = error.localizedDescription
        }
    }

    func resetCustomIcon(for item: BrowserItem) {
        IconStore.removeCustomIcon(for: item.bundleID)
        iconsChanged(for: item)
    }

    private func iconsChanged(for item: BrowserItem) {
        iconCache.removeAll()
        iconRevision += 1
        // Keep an existing launcher in step with the icon it is shown with.
        if LauncherBuilder.existingLauncher(for: item.name, in: settings.launcherFolder) != nil {
            Task { await buildLauncher(for: item) }
        }
    }

    private func manifestIconFile(for item: BrowserItem) -> URL? {
        guard let reference = manifestIconReference(for: item) else { return nil }
        return IconStore.cachedManifestIcon(for: reference)
    }

    private func manifestIconReference(for item: BrowserItem) -> URL? {
        guard let icon = item.entry?.icon, let manifestSource else { return nil }
        return ManifestLocation.resolve(icon, relativeTo: manifestSource)
    }

    /// Re-checks every icon the manifest names; called after each sync, not
    /// just when the manifest text changes, since an icon can be replaced in
    /// the repository without touching manifest.yaml.
    func refreshManifestIcons() async {
        var changed: [BrowserItem] = []
        for item in browsers {
            guard let reference = manifestIconReference(for: item) else { continue }
            do {
                if try await IconStore.fetchManifestIcon(reference) { changed.append(item) }
            } catch {
                Log.browsers.error("Icon \(reference.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        guard !changed.isEmpty else { return }
        iconCache.removeAll()
        iconRevision += 1
        // A launcher wearing the manifest's icon should wear the new one.
        for item in changed where iconOrigin(for: item) == .manifest && hasLauncher(item) {
            await buildLauncher(for: item)
        }
    }

    // MARK: Launchers

    func hasLauncher(_ item: BrowserItem) -> Bool {
        LauncherBuilder.existingLauncher(for: item.name, in: settings.launcherFolder) != nil
    }

    /// Launchers being built right now. A rebuild asked for while one is
    /// under way (an icon refresh landing during the move from SuperApp, say)
    /// is skipped rather than racing it to the same file.
    private var buildingLaunchers: Set<String> = []

    @discardableResult
    func buildLauncher(for item: BrowserItem) async -> Bool {
        guard buildingLaunchers.insert(item.id).inserted else { return true }
        defer { buildingLaunchers.remove(item.id) }
        do {
            // Without a custom or manifest icon, the launcher wears the browser's own.
            var icon = iconFile(for: item)
            var scratch: URL?
            if icon == nil, let appURL = item.appURL {
                let dir = try Paths.makeScratchDirectory("appicon")
                scratch = dir
                let file = dir.appendingPathComponent("icon.icns")
                try IconStore.writeICNS(from: appURL, to: file)
                icon = file
            }
            defer { scratch.map { try? FileManager.default.removeItem(at: $0) } }

            let url = try await LauncherBuilder.build(
                browserName: item.name, bundleID: item.bundleID, icon: icon, in: settings.launcherFolder
            )
            message = "Built \(url.lastPathComponent)."
            objectWillChange.send()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// Builds a launcher for every installed browser that wants one.
    func buildAllLaunchers() async {
        var built = 0, failed: [String] = []
        for item in menuBrowsers where item.wantsLauncher {
            if await buildLauncher(for: item) { built += 1 } else { failed.append(item.name) }
        }
        message = "Built \(built) launcher\(built == 1 ? "" : "s") in \(settings.launcherFolder.path)"
            + (failed.isEmpty ? "." : "; failed: \(failed.joined(separator: ", ")).")
    }
}
