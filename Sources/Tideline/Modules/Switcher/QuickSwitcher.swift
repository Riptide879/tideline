import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import TidelineCore

// MARK: - Settings

enum QuickSwitcherSettings {
    private static let hotKeyKey = "switcher.hotKey"
    private static let aboveSearchBarKey = "switcher.aboveSearchBar"

    /// Opens the switches on their own. ⌘Space stays macOS's Search or Ask,
    /// which gets the switches above it anyway.
    static let defaultHotKey = KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .option)

    static var hotKey: KeyCombo {
        get {
            guard let data = UserDefaults.standard.data(forKey: hotKeyKey),
                  let combo = try? JSONDecoder().decode(KeyCombo.self, from: data), combo.isValid else { return defaultHotKey }
            return combo
        }
        set {
            guard newValue.isValid, let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: hotKeyKey)
        }
    }

    /// Search or Ask's width once it has arrived, as last seen, so the strip
    /// matches it from the start (while arriving, only its inner search
    /// area can be read, which is narrower).
    static var searchBarWidth: CGFloat {
        get { UserDefaults.standard.object(forKey: "switcher.searchBarWidth") as? CGFloat ?? 520 }
        set { UserDefaults.standard.set(newValue, forKey: "switcher.searchBarWidth") }
    }

    /// Whether the switches appear above Search or Ask when it opens.
    static var aboveSearchBar: Bool {
        get { UserDefaults.standard.object(forKey: aboveSearchBarKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: aboveSearchBarKey) }
    }

    private static func columnKey(_ column: SwitchColumn) -> String { "switcher.columns.\(column.rawValue)" }

    /// The columns chosen to show. Every one starts chosen; Claude's still
    /// waits for Claude Accounts to be turned on.
    static var columns: Set<SwitchColumn> {
        Set(SwitchColumn.allCases.filter { UserDefaults.standard.object(forKey: columnKey($0)) as? Bool ?? true })
    }

    static func setShows(_ column: SwitchColumn, _ shown: Bool) {
        UserDefaults.standard.set(shown, forKey: columnKey(column))
    }

    /// The component a column belongs to, when it is one that can be turned
    /// off. Routines and GitHub accounts have none.
    static func module(for column: SwitchColumn) -> Module? {
        switch column {
        case .browser: return .browsers
        case .claude: return .claude
        case .routines, .github: return nil
        }
    }
}

// MARK: - Model

@MainActor
final class QuickSwitcherModel: ObservableObject {
    /// What the last click did, shown along the bottom.
    @Published var status: String?
    /// The height there is room for; the columns scroll past it.
    @Published var room: CGFloat = .infinity
    /// The columns chosen on the Routines & Switcher page.
    @Published private(set) var chosen = QuickSwitcherSettings.columns

    let routines: RoutinesModule
    let browsers: BrowsersModule
    let git: GitAccountsModule
    let claude: ClaudeAccountsModule
    /// Closes the switches, after an action that is finished with them.
    var close: () -> Void = {}

    init(routines: RoutinesModule, browsers: BrowsersModule, git: GitAccountsModule, claude: ClaudeAccountsModule) {
        self.routines = routines
        self.browsers = browsers
        self.git = git
        self.claude = claude
    }

    func setShows(_ column: SwitchColumn, _ shown: Bool) {
        QuickSwitcherSettings.setShows(column, shown)
        chosen = QuickSwitcherSettings.columns
    }

    /// Whether a column's component is on; a column without one always is.
    static func isOn(_ column: SwitchColumn) -> Bool {
        QuickSwitcherSettings.module(for: column).map(AppSettings.shared.isEnabled) ?? true
    }

    /// The columns on screen: chosen, and with their component on.
    var columns: [SwitchColumn] { SwitchColumn.shown(chosen: chosen, isOn: Self.isOn) }

    var rowCount: Int { columns.map(rows(in:)).max() ?? 0 }

    private func rows(in column: SwitchColumn) -> Int {
        switch column {
        case .routines: return routines.routines.count
        case .browser: return browsers.menuBrowsers.count
        case .github: return git.accounts.count
        case .claude: return ClaudeAccountsModule.Profile.allCases.count
        }
    }

    /// Brings the shown lists up to date while nothing is on screen, so
    /// showing never waits on them or changes size as they arrive.
    func refresh() {
        let columns = columns
        if columns.contains(.browser) { browsers.refreshIfStale() }
        if columns.contains(.github) { Task { await git.refresh() } }
    }

    func run(_ routine: Routine) {
        close()
        Task { await routines.run(routine) }
    }

    func makeDefault(_ browser: BrowserItem) {
        // macOS asks to confirm with Tideline in front, which closes Search or Ask.
        close()
        Task { await browsers.makeDefault(browser) }
    }

    func use(_ account: GitAccountsModule.Account) {
        Task {
            await git.switchTo(account.login)
            status = git.message
        }
    }

    /// Claude quits and opens again, which leaves nothing for the switches to show.
    func use(_ profile: ClaudeAccountsModule.Profile) {
        guard claude.active != profile else { return }
        close()
        Task { await claude.switchWithCheck(to: profile) }
    }
}

// MARK: - Panel

/// The switches' window: floats above Search or Ask without taking its focus.
final class QuickSwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

/// Clicks land on the first try, though the panel is never made key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class QuickSwitcherController: NSObject, NSWindowDelegate {
    enum Mode { case hidden, aboveSearchBar, onItsOwn }

    let model: QuickSwitcherModel
    private let watcher = SearchBarWatcher()
    private(set) var mode = Mode.hidden
    private var panel: QuickSwitcherPanel?
    /// The middle of the bar's top edge, which the strip sits on.
    private var anchor: CGPoint?
    private var keyMonitor: Any?
    private var pendingFollow: DispatchWorkItem?
    /// Bumped on every show and hide, so a fade-out that finishes after the
    /// strip was shown again leaves it alone.
    private var generation = 0
    /// Where the strip was last sent; mid-animation its frame is somewhere between.
    private var placed = CGRect.zero
    private var cancellables: Set<AnyCancellable> = []

    private static let gap: CGFloat = 8

    init(model: QuickSwitcherModel) {
        self.model = model
        super.init()
        model.close = { [weak self] in self?.hide() }
        watcher.onShow = { [weak self] frame in self?.showAbove(frame) }
        watcher.onMove = { [weak self] frame in self?.follow(frame) }
        watcher.onHide = { [weak self] in self?.searchBarClosed() }
        // A list, the columns or the status line changing while it is up
        // resizes it smoothly.
        Publishers.Merge7(
            model.routines.objectWillChange.map { _ in () },
            model.browsers.$browsers.map { _ in () },
            model.git.$accounts.map { _ in () },
            model.$status.map { _ in () },
            model.$chosen.map { _ in () },
            model.claude.objectWillChange.map { _ in () },
            AppSettings.shared.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.relayout(animated: true) }
        .store(in: &cancellables)
    }

    var isVisible: Bool { panel?.isVisible == true && mode != .hidden }
    var window: NSWindow? { panel }
    var followsSearchBar: Bool { watcher.isWatching }

    /// Starts or stops following Search or Ask, as the setting says, and
    /// gets the strip ready so the first ⌘Space shows it at once.
    func applySettings() {
        QuickSwitcherSettings.aboveSearchBar ? watcher.start() : watcher.stop()
        prewarm()
    }

    func toggle() {
        mode == .onItsOwn ? hide() : showOnItsOwn()
    }

    /// Centred where Spotlight would be, and focused so Esc closes it.
    func showOnItsOwn() {
        let panel = makePanelIfNeeded()
        mode = .onItsOwn
        anchor = nil
        model.status = nil
        present(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        watchEscape()
    }

    private func showAbove(_ bar: CGRect) {
        // With every column hidden there is nothing to put above the bar.
        guard mode != .onItsOwn, !model.columns.isEmpty else { return }
        let panel = makePanelIfNeeded()
        Log.app.info("Search or Ask opened at \(Int(bar.minX)),\(Int(bar.minY)) \(Int(bar.width))x\(Int(bar.height))")
        learnWidth(from: bar)
        anchor = Self.anchor(for: bar)
        guard mode == .hidden else { return relayout(animated: true) }
        mode = .aboveSearchBar
        model.status = nil
        // In front, but the bar keeps the keyboard.
        present(panel)
    }

    /// The bar moved or resized. Results growing under it change nothing;
    /// its top edge moving does, once it has settled.
    private func follow(_ bar: CGRect) {
        guard mode == .aboveSearchBar else { return }
        learnWidth(from: bar)
        let moved = Self.anchor(for: bar)
        if let anchor, abs(moved.x - anchor.x) < 3, abs(moved.y - anchor.y) < 3 { return }
        Log.app.info("Search or Ask moved to \(Int(bar.minX)),\(Int(bar.minY)) \(Int(bar.width))x\(Int(bar.height))")
        anchor = moved
        pendingFollow?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.relayout(animated: true) }
        pendingFollow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    /// Keeps the bar's arrived width for next time; changing it while the
    /// strip is up would be a jump.
    private func learnWidth(from bar: CGRect) {
        guard bar.width >= 480, bar.width <= 1000, abs(bar.width - QuickSwitcherSettings.searchBarWidth) > 1 else { return }
        QuickSwitcherSettings.searchBarWidth = bar.width
    }

    private func searchBarClosed() {
        guard mode == .aboveSearchBar else { return }
        // A click on a switch can close the bar before the click finishes;
        // let it land first.
        if NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.searchBarClosed() }
            return
        }
        hide()
    }

    func hide() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        pendingFollow?.cancel()
        guard mode != .hidden, let panel else { return }
        mode = .hidden
        anchor = nil
        generation += 1
        let current = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.07
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                panel.orderOut(nil)
                self.model.refresh()
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // On its own, clicking elsewhere dismisses it, as Spotlight does;
        // macOS's default-browser dialog taking focus does not.
        guard mode == .onItsOwn, model.browsers.switchingTo == nil else { return }
        hide()
    }

    // MARK: Placing

    /// The middle of the bar's top edge. Search or Ask is centred on its
    /// screen, so the middle comes from the screen: while the bar is still
    /// appearing, the frame read from it can be its inner search area, which
    /// sits off-centre, and following that made the strip shift sideways.
    private static func anchor(for bar: CGRect) -> CGPoint {
        let top = CGPoint(x: bar.midX, y: bar.maxY)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: top.x, y: top.y - 1)) }
        return CGPoint(x: screen?.frame.midX ?? top.x, y: top.y)
    }

    /// Where the strip goes and how big it is, worked out before it shows.
    private func targetFrame() -> CGRect {
        // As wide as Search or Ask, whether above it or on its own.
        let width = QuickSwitcherSettings.searchBarWidth
        let hasStatus = model.status != nil
        if let anchor {
            let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.x, y: anchor.y - 1)) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            let bottom = anchor.y + Self.gap
            // Its results grow downward, so the strip stays above the bar,
            // scrolling when the room there is short.
            let room = visible.maxY - bottom
            if model.room != room { model.room = room }
            let height = SwitchStripLayout.height(rows: model.rowCount, room: room, status: hasStatus)
            let x = min(max(anchor.x - width / 2, visible.minX + 8), visible.maxX - width - 8)
            return CGRect(x: x, y: bottom, width: width, height: height)
        }
        if model.room != .infinity { model.room = .infinity }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let height = SwitchStripLayout.height(rows: model.rowCount, room: .infinity, status: hasStatus)
        return CGRect(x: visible.midX - width / 2, y: visible.maxY - visible.height * 0.22 - height, width: width, height: height)
    }

    /// Sized, placed and laid out first, then faded in where it stays.
    private func present(_ panel: QuickSwitcherPanel) {
        generation += 1
        let frame = targetFrame()
        placed = frame
        panel.alphaValue = 0
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func relayout(animated: Bool) {
        guard let panel, mode != .hidden else { return }
        // The last column hidden, or its component turned off, while it was up.
        if mode == .aboveSearchBar && model.columns.isEmpty { return hide() }
        let frame = targetFrame()
        guard frame.integral != placed.integral else { return }
        placed = frame
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    /// Builds the window and draws it once, unseen, so the first showing
    /// does not pay for it.
    private func prewarm() {
        guard panel == nil else { return }
        let panel = makePanelIfNeeded()
        panel.alphaValue = 0
        panel.setFrame(targetFrame(), display: false)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        panel.orderOut(nil)
    }

    private func watchEscape() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel, Int(event.keyCode) == kVK_Escape else { return event }
            self.hide()
            return nil
        }
    }

    private func makePanelIfNeeded() -> QuickSwitcherPanel {
        if let panel { return panel }
        let panel = QuickSwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickSwitcherSettings.searchBarWidth, height: 160),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Above Search or Ask, which sits just under the pop-up level.
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.delegate = self

        let host = FirstClickHostingView(rootView: SwitchStrip(
            model: model, routines: model.routines, browsers: model.browsers, git: model.git,
            claude: model.claude, settings: AppSettings.shared
        ))
        panel.contentView = Self.glass(around: host, cornerRadius: 26)
        self.panel = panel
        return panel
    }

    /// Liquid Glass to match Search or Ask, or a blurred material before macOS 26.
    private static func glass(around content: NSView, cornerRadius: CGFloat) -> NSView {
        // NSGlassEffectView is in the macOS 26 SDK, which comes with Swift 6.2.
        // Built with older tools (all a Mac on macOS 14 can run), it is left out.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = roundedMask(radius: cornerRadius)
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    /// Rounds the blur itself, which a layer's corner radius does not do for
    /// a behind-window material; the window shadow follows it.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - View

/// Routines, default browser, GitHub account and Claude account, a column
/// each, less those hidden on the Routines & Switcher page or whose component
/// is off. Fills the window, which has already been sized to fit.
struct SwitchStrip: View {
    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var routines: RoutinesModule
    @ObservedObject var browsers: BrowsersModule
    @ObservedObject var git: GitAccountsModule
    @ObservedObject var claude: ClaudeAccountsModule
    /// Watched so a component turned on or off adds or removes its column.
    @ObservedObject var settings: AppSettings

    private typealias Layout = SwitchStripLayout

    private var rowHeight: CGFloat {
        Layout.rowHeight(rows: model.rowCount, room: model.room, status: model.status != nil)
    }

    private var columns: [SwitchColumn] { model.columns }
    private var compact: Bool { SwitchColumn.isCompact(columns: columns.count) }
    private var logo: CGFloat { compact ? 22 : 26 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                if columns.isEmpty {
                    // Only reachable on its own (⌥Space): above the bar it stays hidden.
                    column("Switches") { placeholder("Choose some on Tideline's Routines & Switcher page") }
                }
                ForEach(Array(columns.enumerated()), id: \.element) { index, column in
                    if index > 0 { Divider().padding(.vertical, 4) }
                    self.column(column)
                }
            }
            .frame(height: Layout.columnsHeight(rows: model.rowCount, room: model.room, status: model.status != nil))

            if let status = model.status {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: Layout.statusHeight)
            }
        }
        .padding(Layout.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func column(_ column: SwitchColumn) -> some View {
        switch column {
        case .routines:
            self.column(column.title) {
                if routines.routines.isEmpty { placeholder("Add some in Tideline") }
                ForEach(routines.routines) { routine in
                    SwitchRow(title: routine.name, height: rowHeight, active: false, busy: routines.running == routine.id,
                              compact: compact) {
                        IconTile(symbol: Self.symbol(for: routine), tint: .orange, size: logo - 2)
                    } action: { model.run(routine) }
                }
            }
        case .browser:
            self.column(column.title) {
                if browsers.menuBrowsers.isEmpty { placeholder("No browsers found") }
                ForEach(browsers.menuBrowsers) { browser in
                    SwitchRow(title: browser.name, height: rowHeight, active: browsers.isDefault(browser),
                              busy: browsers.switchingTo == browser.id, compact: compact) {
                        Image(nsImage: browsers.icon(for: browser, size: 48)).resizable().frame(width: logo, height: logo)
                    } action: { model.makeDefault(browser) }
                }
            }
        case .github:
            self.column(column.title) {
                if !git.available { placeholder("Install the GitHub CLI") }
                ForEach(git.accounts) { account in
                    SwitchRow(title: account.login, height: rowHeight, active: account.active,
                              busy: git.switching == account.login, compact: compact) {
                        if let avatar = git.avatars[account.login] {
                            Image(nsImage: avatar).resizable().frame(width: logo - 2, height: logo - 2).clipShape(Circle())
                        } else {
                            Image(systemName: "person.crop.circle.fill").font(.system(size: logo - 4)).foregroundStyle(.secondary)
                        }
                    } action: { model.use(account) }
                }
            }
        case .claude:
            self.column(column.title) {
                if claude.active == nil { placeholder("Set up in Tideline") }
                else {
                    ForEach(ClaudeAccountsModule.Profile.allCases) { profile in
                        SwitchRow(title: profile.title, height: rowHeight, active: claude.active == profile,
                                  busy: claude.switching == profile, compact: compact) {
                            IconTile(symbol: profile.symbol, tint: SettingsRouter.Tab.claude.tint, size: logo - 2)
                        } action: { model.use(profile) }
                    }
                }
            }
        }
    }

    private func column<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: Layout.headerHeight, alignment: .center)
            ScrollView(.vertical) {
                VStack(spacing: 0) { content() }
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// A picture for a routine from its name: work, home, opening apps.
    static func symbol(for routine: Routine) -> String {
        let name = routine.name.lowercased()
        if name.contains("stop") || name.contains("end") || name.contains("home") || name.contains("personal") { return "house.fill" }
        if name.contains("work") || name.contains("start") { return "briefcase.fill" }
        if name.contains("open") || name.contains("apps") { return "square.grid.2x2.fill" }
        return "play.fill"
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One switch in a column: a logo, a name, and a tick when it is the active
/// one. Compact rows, four columns to the bar, are smaller and show the
/// active one by its tint and bold name alone, which leaves the name room.
private struct SwitchRow<Logo: View>: View {
    let title: String
    let height: CGFloat
    let active: Bool
    var busy = false
    var compact = false
    @ViewBuilder let logo: () -> Logo
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 5 : 9) {
                ZStack {
                    logo().opacity(busy ? 0.3 : 1)
                    if busy { ProgressView().controlSize(.small) }
                }
                .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
                Text(title)
                    .font(.system(size: compact ? 13 : 15, weight: compact && active ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: compact ? 0 : 2)
                if active && !compact {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, compact ? 3 : 6)
            .frame(height: height - 2)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .onHover { hovering = $0 }
        .padding(.bottom, 2)
    }

    private var background: Color {
        if active { return Color.accentColor.opacity(0.22) }
        return hovering ? Color.primary.opacity(0.08) : .clear
    }
}
