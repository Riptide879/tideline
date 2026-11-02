import AppKit
import Combine

/// Owns the four modules and the menu-bar item, and routes `tideline://` links.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let capture = CaptureModule()
    let gestures = GesturesModule()
    let browsers = BrowsersModule()
    let apps = AppsModule()
    let git = GitAccountsModule()
    let claude = ClaudeAccountsModule()
    lazy var routines = RoutinesModule(apps: apps, browsers: browsers, git: git)
    let settings = AppSettings.shared
    let router = SettingsRouter()
    private(set) lazy var switcher = QuickSwitcherController(
        model: QuickSwitcherModel(routines: routines, browsers: browsers, git: git, claude: claude)
    )
    /// Its own id, so it and the capture hotkey can both be registered.
    private let switcherHotKey = HotKeyManager(id: 2)
    private(set) var switcherHotKeyRegistered = false

    private var statusMenu: StatusMenu?
    private var settingsWindow: SettingsWindowController?
    private var manifestEditor: ManifestEditorWindowController?
    private var catalog: CatalogWindowController?
    private var cancellables: Set<AnyCancellable> = []
    /// Links that arrive while Tideline is still starting (a launcher that
    /// launched it, say) wait until the manifest is loaded and modules are up.
    private var modulesReady = false
    private var pendingLinks: [URL] = []
    private static let onboardedKey = "app.onboarded"

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Registered before launch finishes, so a launcher that starts
        // Tideline still has its link delivered.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !terminateIfAlreadyRunning() else { return }

        // A menu-bar agent holds no windows most of the time, which makes it a
        // candidate for automatic termination. Opt out, or macOS reaps the
        // process and the hotkey silently stops working.
        ProcessInfo.processInfo.disableAutomaticTermination("Tideline is a background agent")
        ProcessInfo.processInfo.disableSuddenTermination()

        LegacyImport.importSettingsIfNeeded()
        statusMenu = StatusMenu(delegate: self)
        wireModules()
        switcherShortcutChanged()
        Task { await git.refresh() }

        // Glimpse and EdgeSlide would fight the capture hotkey and the trackpad
        // reader, so settle that before either module starts.
        let quitting = LegacyImport.offerToQuitStandaloneApps()
        Task {
            if quitting { await waitForStandaloneAppsToQuit() }
            await SuperAppMigration.quitSuperApp()
            applyModules()
            switcher.applySettings()
            modulesReady = true
            pendingLinks.forEach(handleLink)
            pendingLinks = []
            let moved = await SuperAppMigration.retireSuperApp(browsers: browsers)
            if !moved.isEmpty { announceRename(moved) }
            if !UserDefaults.standard.bool(forKey: Self.onboardedKey) {
                UserDefaults.standard.set(true, forKey: Self.onboardedKey)
                showSettings(tab: .general)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        gestures.stop()
    }

    /// Closing the settings window or the last editor must leave the agent running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Modules

    private func wireModules() {
        capture.onAutoSaved = { [weak self] in
            self?.statusMenu?.flash(NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Saved"))
        }
        browsers.onSwitched = { [weak self] item, outcome in
            guard let self, outcome == .confirmed || outcome == .alreadyDefault else { return }
            self.statusMenu?.flash(self.browsers.icon(for: item, size: 18), template: false)
        }
        apps.onManifestChanged = { [weak self] manifest, base in
            self?.browsers.update(manifest: manifest, source: base)
        }
        apps.onSynced = { [weak self] in
            guard let self else { return }
            Task { await self.browsers.refreshManifestIcons() }
        }
        // Hiding a row changes the badge as much as an install does.
        apps.$rows.map { _ in () }
            .merge(with: apps.$hiddenIDs.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.statusMenu?.updateBadge() }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(forName: AppSettings.didChangeModules, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.applyModules() }
        }
    }

    func applyModules() {
        settings.isEnabled(.capture) ? capture.start() : capture.stop()
        settings.isEnabled(.gestures) ? gestures.start() : gestures.stop()

        // The manifest feeds both App Manager and Default Browser's list, so it
        // keeps syncing while either is on.
        apps.managesApps = settings.isEnabled(.apps)
        if settings.isEnabled(.apps) || settings.isEnabled(.browsers) {
            apps.start()
        } else {
            apps.stop()
        }
        if settings.isEnabled(.browsers) { browsers.refresh() }
        if settings.isEnabled(.claude) { claude.refresh() }
        statusMenu?.updateBadge()
    }

    /// Settings → General → Uninstall: confirm what goes, remove it, quit.
    func uninstall() {
        let plan = Uninstaller.plan(launcherFolder: browsers.settings.launcherFolder)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Uninstall Tideline?"
        alert.informativeText = "These go to the Trash or are removed:\n• " + plan.joined(separator: "\n• ")
            + "\n\nApps Tideline installed, your default browser, the manifest on GitHub and Homebrew stay as they are."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        apps.stop()
        capture.stop()
        let problems = Uninstaller.run(gestures: gestures, launcherFolder: browsers.settings.launcherFolder)
        if !problems.isEmpty {
            let report = NSAlert()
            report.messageText = "Tideline is uninstalled, apart from:"
            report.informativeText = problems.joined(separator: "\n")
            report.runModal()
        }
        NSApp.terminate(nil)
    }

    /// Once, on the first launch after SuperApp became Tideline.
    private func announceRename(_ notes: [String]) {
        let alert = NSAlert()
        alert.messageText = "SuperApp is now Tideline"
        alert.informativeText = (notes + [
            "",
            "macOS ties privacy permissions to an app's identity, so grant Screen Recording and Accessibility to Tideline in the window that opens next.",
        ]).joined(separator: "\n")
        alert.addButton(withTitle: "Continue")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func waitForStandaloneAppsToQuit() async {
        for _ in 0..<20 where !LegacyImport.runningStandaloneApps.isEmpty {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func terminateIfAlreadyRunning() -> Bool {
        let id = Bundle.main.bundleIdentifier ?? ""
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0 != .current }
        guard !others.isEmpty else { return false }
        others.first?.activate()
        NSApp.terminate(nil)
        return true
    }

    // MARK: Links

    /// `tideline://browser/<bundle id>` switches the default browser (what the
    /// launchers open); `routine/<id>` runs a routine (what a Shortcut or Focus
    /// automation opens); `capture`, `sync`, `manifest` (the editor), `catalog`
    /// (Add Apps), `switcher` and `settings` do what they say.
    /// Installing is deliberately not reachable from a link: a web page can
    /// open one.
    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // Read the link now: the event is only good while this handler runs.
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text), url.scheme?.lowercased() == "tideline" else { return }
        guard modulesReady else {
            pendingLinks.append(url)
            return
        }
        handleLink(url)
    }

    private func handleLink(_ url: URL) {
        let text = url.absoluteString
        let target = url.pathComponents.filter { $0 != "/" }.first

        switch url.host?.lowercased() {
        case "browser":
            guard let target, settings.isEnabled(.browsers) else { return NSSound.beep() }
            browsers.handle(identifier: target)
        case "capture":
            guard settings.isEnabled(.capture) else { return NSSound.beep() }
            capture.beginCapture()
        case "routine":
            guard let target, let routine = routines.routine(id: target) else {
                Log.app.error("No routine \(target ?? "", privacy: .public)")
                return NSSound.beep()
            }
            Task { await routines.run(routine) }
        case "switcher":
            // Like its shortcut, the link opens the switches or closes them.
            switcher.toggle()
        case "sync":
            Task { await apps.sync() }
        case "manifest":
            showManifestEditor()
        case "diagnose":
            diagnose(url)
        case "catalog":
            // tideline://catalog/<search terms> opens with a search filled in.
            showCatalog(query: target)
        case "settings":
            showSettings(tab: target.flatMap(SettingsRouter.Tab.init(rawValue:)) ?? .general)
        default:
            Log.app.error("Unhandled link \(text, privacy: .public)")
        }
    }

    // MARK: Settings

    func showSettings(tab: SettingsRouter.Tab? = nil) {
        if let tab { router.tab = tab }
        if settingsWindow == nil { settingsWindow = SettingsWindowController(delegate: self) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    /// `tideline://diagnose/browser-dialog/<bundle id>` asks macOS to switch
    /// to that browser and then presses Keep, which tests the dialog search
    /// without changing anything, and writes the dialog's structure to a file.
    /// `diagnose/snapshot/switcher[/<search>]`, `diagnose/snapshot/settings/<tab>`
    /// and `diagnose/snapshot/editor[/<earlier snapshot>]` (a sample capture,
    /// or that snapshot, marked up) open that window and save a picture of it
    /// (see `Snapshot`).
    /// `diagnose/spotlight[/hover|/type]` opens Search or Ask and records how
    /// its windows behave (see `SpotlightProbe`).
    /// Off unless `defaults write com.gregg.tideline debug.diagnostics -bool YES`,
    /// since any web page can open a tideline:// link.
    private func diagnose(_ url: URL) {
        guard UserDefaults.standard.bool(forKey: "debug.diagnostics") else {
            Log.app.error("Diagnostics link ignored; debug.diagnostics is off")
            return
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.first == "snapshot", parts.count >= 2 { return snapshot(Array(parts.dropFirst())) }
        if parts.first == "spotlight" { return SpotlightProbe.run(steps: parts.dropFirst().first) }
        guard parts.first == "browser-dialog", parts.count >= 2 else { return }
        let bundleID = parts[1]
        Task.detached {
            let outcome = await DefaultBrowser.set(bundleID, answer: .keep)
            Log.browsers.info("Diagnostic for \(bundleID, privacy: .public): \(String(describing: outcome), privacy: .public)")
        }
    }

    private func snapshot(_ parts: [String]) {
        let window: NSWindow?
        var shownForPicture = false
        switch parts[0] {
        case "switcher":
            if !switcher.isVisible {
                switcher.showOnItsOwn()
                shownForPicture = true
            }
            window = switcher.window
        case "settings":
            showSettings(tab: parts.dropFirst().first.flatMap(SettingsRouter.Tab.init(rawValue:)) ?? .general)
            window = settingsWindow?.window
        case "editor":
            let saved = parts.dropFirst().first.flatMap(Snapshot.saved)
            guard let sample = saved ?? Snapshot.sampleCapture() else { return }
            let editor = capture.openEditor(sample)
            editor.demonstrate()
            window = editor.window
        default:
            return
        }
        guard let window else { return }
        let name = parts.joined(separator: "-")
        Task {
            // Let it draw, and fetch anything it shows.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            do {
                let file = try await Snapshot.capture(window, name: name)
                Log.app.info("Snapshot saved to \(file.path, privacy: .public)")
            } catch {
                Log.app.error("Snapshot failed: \(error.localizedDescription, privacy: .public)")
            }
            // A sample editor, or switches it opened, are only there for the picture.
            if parts[0] == "editor" { window.close() }
            if shownForPicture { switcher.hide() }
        }
    }

    /// Opens the manifest editor, optionally at one entry (`apps/<id>` or
    /// `browsers/<id>`).
    func showManifestEditor(entry: String? = nil) {
        if manifestEditor == nil { manifestEditor = ManifestEditorWindowController(apps: apps) }
        manifestEditor?.show(entry: entry)
    }

    /// The Add Apps window: search the App Store and Homebrew.
    func showCatalog(query: String? = nil) {
        if catalog == nil { catalog = CatalogWindowController(apps: apps) }
        catalog?.show(query: query)
    }

    static var shared: AppDelegate? { NSApp.delegate as? AppDelegate }

    /// The hotkey changed in Settings.
    func captureShortcutChanged() {
        capture.registerHotKey()
    }

    func switcherShortcutChanged() {
        switcherHotKeyRegistered = switcherHotKey.register(QuickSwitcherSettings.hotKey) { [weak self] in
            self?.switcher.toggle()
        }
    }

    func showSwitcher() {
        switcher.showOnItsOwn()
    }

    /// The "above Search or Ask" setting changed.
    func switcherFollowingChanged() {
        switcher.applySettings()
    }

    var switcherFollowsSearchBar: Bool { switcher.followsSearchBar }
}
