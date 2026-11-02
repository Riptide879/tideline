import AppKit

/// The menu-bar item. The menu is rebuilt each time it opens, so the default
/// browser, app status and gesture bindings are always current.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private unowned let delegate: AppDelegate
    private var flashing = false

    init(delegate: AppDelegate) {
        self.delegate = delegate
        super.init()
        menu.delegate = self
        statusItem.menu = menu
        setIcon()
    }

    private func setIcon() {
        guard let button = statusItem.button else { return }
        button.image = TidelineGlyph.image()
        button.imagePosition = .imageLeading
        button.toolTip = "Tideline"
    }

    /// A count beside the icon while any app needs a click.
    func updateBadge() {
        guard let button = statusItem.button else { return }
        let attention = AppSettings.shared.isEnabled(.apps) ? delegate.apps.summary.attention : 0
        button.title = attention > 0 ? " \(attention)" : ""
        button.font = .menuBarFont(ofSize: 11)
        button.toolTip = attention > 0 ? "Tideline: \(attention) app\(attention == 1 ? "" : "s") need attention" : "Tideline"
    }

    /// Briefly shows another image in place of the icon: a capture saved to
    /// disk, or the browser just made default.
    func flash(_ image: NSImage?, template: Bool = true) {
        guard let button = statusItem.button, let image, !flashing else { return }
        flashing = true
        let flashed = image.copy() as? NSImage ?? image
        flashed.size = NSSize(width: 18, height: 18)
        flashed.isTemplate = template
        button.image = flashed
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.flashing = false
            self?.setIcon()
        }
    }

    // MARK: Building

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = AppSettings.shared

        addSwitcherItem()
        if settings.isEnabled(.capture) { addCaptureSection() }
        addRoutinesSection()
        if settings.isEnabled(.browsers) { addBrowserSection() }
        addGitHubSection()
        if settings.isEnabled(.claude) { addClaudeSection() }
        addGestureSection()
        if settings.isEnabled(.apps) { addAppsSection() }

        menu.addItem(.separator())
        menu.addItem(item("Open Tideline…", #selector(openSettings), key: ","))
        menu.addItem(item("About Tideline", #selector(openAbout)))
        menu.addItem(item("Quit Tideline", #selector(quit), key: "q"))
    }

    private func addSwitcherItem() {
        let entry = item("Quick Switcher", #selector(openSwitcher))
        entry.image = symbol("sparkle.magnifyingglass")
        entry.attributedTitle = withShortcut("Quick Switcher", QuickSwitcherSettings.hotKey.displayString)
        menu.addItem(entry)
        if !delegate.switcherHotKeyRegistered {
            menu.addItem(note("⚠︎ \(QuickSwitcherSettings.hotKey.displayString) is taken by another app"))
        }
    }

    private func addRoutinesSection() {
        let routines = delegate.routines
        menu.addItem(NSMenuItem.sectionHeader(title: "Routines"))
        if routines.routines.isEmpty {
            menu.addItem(item("Add a Routine…", #selector(openRoutines)))
        }
        for routine in routines.routines {
            let entry = item(routine.name, #selector(runRoutine(_:)))
            entry.representedObject = routine.id
            entry.image = symbol(routines.running == routine.id ? "hourglass" : "play.circle")
            entry.isEnabled = routines.running == nil
            menu.addItem(entry)
        }
        menu.addItem(.separator())
    }

    /// Accounts as gh last reported them; opening the menu asks again for next time.
    private func addGitHubSection() {
        let git = delegate.git
        Task { await git.refresh() }
        guard git.accounts.count > 1 else { return }
        menu.addItem(NSMenuItem.sectionHeader(title: "GitHub Account"))
        for account in git.accounts {
            let entry = item(account.login, #selector(switchGitHub(_:)))
            entry.representedObject = account.login
            entry.image = symbol("person.crop.circle")
            entry.state = account.active ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
    }

    private func addClaudeSection() {
        let claude = delegate.claude
        guard claude.active != nil else { return }
        menu.addItem(NSMenuItem.sectionHeader(title: "Claude Account"))
        for profile in ClaudeAccountsModule.Profile.allCases {
            let entry = item(profile.title, #selector(switchClaude(_:)))
            entry.representedObject = profile.rawValue
            entry.image = symbol(profile.symbol)
            entry.state = claude.active == profile ? .on : .off
            if claude.switching != nil { entry.action = nil }
            menu.addItem(entry)
        }
        menu.addItem(.separator())
    }

    private func addCaptureSection() {
        let capture = delegate.capture
        let entry = item("Capture Region", #selector(captureRegion))
        entry.image = symbol("camera.viewfinder")
        entry.attributedTitle = withShortcut("Capture Region", capture.shortcutDisplay)
        menu.addItem(entry)
        if capture.isRunning && !capture.hotKeyRegistered {
            menu.addItem(note("⚠︎ \(capture.shortcutDisplay) is taken by another app"))
        }
        menu.addItem(.separator())
    }

    private func addBrowserSection() {
        let browsers = delegate.browsers
        browsers.refreshIfStale()
        menu.addItem(NSMenuItem.sectionHeader(title: "Default Browser"))
        let list = browsers.menuBrowsers
        if list.isEmpty { menu.addItem(note("No browsers found")) }
        for browser in list {
            let entry = item(browser.name, #selector(makeDefault(_:)))
            entry.representedObject = browser.id
            entry.image = browsers.icon(for: browser, size: 16)
            entry.state = browsers.isDefault(browser) ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
    }

    private func addGestureSection() {
        let enabled = AppSettings.shared.isEnabled(.gestures)
        let toggle = item("Trackpad Edges", #selector(toggleGestures))
        toggle.image = symbol("slider.vertical.3")
        toggle.state = enabled ? .on : .off
        menu.addItem(toggle)
        guard enabled else { return menu.addItem(.separator()) }

        if !delegate.gestures.isAvailable {
            menu.addItem(note("The trackpad framework could not be loaded"))
        } else {
            GesturesModule.gestureSummary().forEach { menu.addItem(note($0)) }
        }
        if !Permission.accessibility.isGranted {
            let grant = item("⚠︎ Grant Accessibility access…", #selector(grantAccessibility))
            grant.indentationLevel = 1
            menu.addItem(grant)
        }
        menu.addItem(.separator())
    }

    private func addAppsSection() {
        let apps = delegate.apps
        let summary = apps.summary
        let title = summary.total == 0 ? "Apps" : "Apps — \(summary.installed) of \(summary.total) installed"
        menu.addItem(NSMenuItem.sectionHeader(title: title))

        for row in apps.visibleRows where row.state.needsAttention || row.state.isBusy {
            let entry = item("\(row.entry.name): \(describe(row.state))", #selector(openApps))
            entry.image = symbol(row.state.isBusy ? "arrow.down.circle" : "exclamationmark.triangle")
            menu.addItem(entry)
        }
        let missing = apps.visibleRows.contains {
            if case .missing = $0.state { return true }
            if case .failed = $0.state { return true }
            return false
        }
        if missing { menu.addItem(item("Install Missing Apps", #selector(installMissing))) }

        menu.addItem(item("Add Apps…", #selector(addApps)))
        menu.addItem(item("Edit Manifest…", #selector(editManifest)))
        let sync = item(apps.store.isSyncing ? "Syncing…" : "Sync Now", #selector(syncNow))
        sync.isEnabled = !apps.store.isSyncing
        menu.addItem(sync)
        if let error = apps.store.lastError {
            menu.addItem(note("⚠︎ " + String(error.prefix(70))))
        } else {
            menu.addItem(note(apps.store.origin.label))
        }
    }

    private func describe(_ state: AppsModule.State) -> String {
        switch state {
        case .missing: return "missing"
        case .outdated(_, let required, _): return "older than \(required)"
        case .queued: return "queued"
        case .installing(let phase): return phase
        case .needsApproval: return "click to install"
        case .needsTerminal: return "needs Terminal"
        case .waitingForHomebrew: return "waiting for Homebrew"
        case .failed: return "install failed"
        case .installed, .optional: return ""
        }
    }

    // MARK: Helpers

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func note(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.indentationLevel = 1
        return item
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// The global shortcut, right-aligned like a key equivalent. A real key
    /// equivalent would only work while the menu is open, which is misleading.
    private func withShortcut(_ title: String, _ shortcut: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 220)]
        let text = NSMutableAttributedString(string: "\(title)\t", attributes: [
            .font: NSFont.menuFont(ofSize: 0), .paragraphStyle: style,
        ])
        text.append(NSAttributedString(string: shortcut, attributes: [
            .font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]))
        return text
    }

    // MARK: Actions

    @objc private func captureRegion() { delegate.capture.beginCapture() }
    @objc private func openSwitcher() { delegate.showSwitcher() }
    @objc private func openRoutines() { delegate.showSettings(tab: .routines) }

    @objc private func runRoutine(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let routine = delegate.routines.routine(id: id) else { return }
        Task { await delegate.routines.run(routine) }
    }

    @objc private func switchGitHub(_ sender: NSMenuItem) {
        guard let login = sender.representedObject as? String else { return }
        Task { await delegate.git.switchTo(login) }
    }

    @objc private func switchClaude(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let profile = ClaudeAccountsModule.Profile(rawValue: raw),
              profile != delegate.claude.active else { return }
        Task { await delegate.claude.switchWithCheck(to: profile) }
    }

    @objc private func makeDefault(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let browser = delegate.browsers.browsers.first(where: { $0.id == id }) else { return }
        Task { await delegate.browsers.makeDefault(browser) }
    }

    @objc private func toggleGestures() {
        AppSettings.shared.setEnabled(.gestures, !AppSettings.shared.isEnabled(.gestures))
    }

    @objc private func grantAccessibility() { Permission.accessibility.request() }
    @objc private func openApps() { delegate.showSettings(tab: .apps) }
    @objc private func installMissing() { delegate.apps.installAllMissing() }
    @objc private func syncNow() { Task { await delegate.apps.sync() } }
    @objc private func editManifest() { delegate.showManifestEditor() }
    @objc private func addApps() { delegate.showCatalog() }
    @objc private func openSettings() { delegate.showSettings() }
    @objc private func openAbout() { delegate.showSettings(tab: .about) }
    @objc private func quit() { NSApp.terminate(nil) }
}
