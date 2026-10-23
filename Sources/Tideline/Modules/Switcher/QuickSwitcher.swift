import AppKit
import Carbon.HIToolbox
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

    /// Whether the switches appear above Search or Ask when it opens.
    static var aboveSearchBar: Bool {
        get { UserDefaults.standard.object(forKey: aboveSearchBarKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: aboveSearchBarKey) }
    }
}

// MARK: - Model

@MainActor
final class QuickSwitcherModel: ObservableObject {
    /// What the last click did, shown along the bottom.
    @Published var status: String?
    /// The most height there is room for; the columns scroll past it.
    @Published var maxHeight: CGFloat = .infinity

    let routines: RoutinesModule
    let browsers: BrowsersModule
    let git: GitAccountsModule
    /// Closes the switches, after an action that is finished with them.
    var close: () -> Void = {}

    init(routines: RoutinesModule, browsers: BrowsersModule, git: GitAccountsModule) {
        self.routines = routines
        self.browsers = browsers
        self.git = git
    }

    func prepare() {
        status = nil
        browsers.refreshIfStale()
        Task { await git.refresh() }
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
    private var contentHeight: CGFloat = 160
    private var searchBar: CGRect?
    private var keyMonitor: Any?

    static let width: CGFloat = 600

    init(model: QuickSwitcherModel) {
        self.model = model
        super.init()
        model.close = { [weak self] in self?.hide() }
        watcher.onShow = { [weak self] frame in self?.showAbove(frame) }
        watcher.onHide = { [weak self] in self?.searchBarClosed() }
    }

    var isVisible: Bool { panel?.isVisible == true }
    var window: NSWindow? { panel }
    var followsSearchBar: Bool { watcher.isWatching }

    /// Starts or stops following Search or Ask, as the setting says.
    func applySettings() {
        QuickSwitcherSettings.aboveSearchBar ? watcher.start() : watcher.stop()
    }

    func toggle() {
        mode == .onItsOwn ? hide() : showOnItsOwn()
    }

    /// Centred where Spotlight would be, and focused so Esc closes it.
    func showOnItsOwn() {
        let panel = makePanelIfNeeded()
        if mode == .hidden { model.prepare() }
        mode = .onItsOwn
        searchBar = nil
        place()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        watchEscape()
    }

    private func showAbove(_ bar: CGRect) {
        guard mode != .onItsOwn else { return }
        let panel = makePanelIfNeeded()
        if mode == .hidden { model.prepare() }
        mode = .aboveSearchBar
        searchBar = bar
        place()
        // In front, but the bar keeps the keyboard.
        panel.orderFrontRegardless()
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
        panel?.orderOut(nil)
        mode = .hidden
        searchBar = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // On its own, clicking elsewhere dismisses it, as Spotlight does;
        // macOS's default-browser dialog taking focus does not.
        guard mode == .onItsOwn, model.browsers.switchingTo == nil else { return }
        hide()
    }

    // MARK: Placing

    private func place() {
        guard let panel else { return }
        let size = CGSize(width: Self.width, height: contentHeight)
        var origin: CGPoint
        if let bar = searchBar {
            // Just above the bar, centred on it. Its results grow downward, so
            // the switches stay above, scrolling if the room there is short.
            let gap: CGFloat = 8
            origin = CGPoint(x: bar.midX - size.width / 2, y: bar.maxY + gap)
            if let screen = NSScreen.screens.first(where: { $0.frame.intersects(bar) }) {
                let visible = screen.visibleFrame
                origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
                let room = visible.maxY - origin.y
                if model.maxHeight != room { model.maxHeight = room }
            }
        } else {
            if model.maxHeight != .infinity { model.maxHeight = .infinity }
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            origin = CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - visible.height * 0.22 - size.height)
        }
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    fileprivate func fit(height: CGFloat) {
        guard height > 0, abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if isVisible { place() }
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
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: contentHeight),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Above Search or Ask, which sits at the pop-up level's neighbours.
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self

        let host = FirstClickHostingView(rootView: SwitchStrip(
            model: model, routines: model.routines, browsers: model.browsers, git: model.git
        ) { [weak self] height in
            self?.fit(height: height)
        })
        panel.contentView = Self.glass(around: host, cornerRadius: 24)
        self.panel = panel
        return panel
    }

    /// Liquid Glass to match Search or Ask, or a blurred material before macOS 26.
    private static func glass(around content: NSView, cornerRadius: CGFloat) -> NSView {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.contentView = content
            return glass
        }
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

/// Routines, default browser and GitHub account, a column each.
struct SwitchStrip: View {
    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var routines: RoutinesModule
    @ObservedObject var browsers: BrowsersModule
    @ObservedObject var git: GitAccountsModule
    let heightChanged: (CGFloat) -> Void

    /// Rows a column shows before it scrolls.
    private let visibleRows = 6
    private let rowHeight: CGFloat = 28
    private let headerHeight: CGFloat = 20
    private let padding: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 0) {
                column("Routines", symbol: "play.circle") {
                    if routines.routines.isEmpty { placeholder("Add some in Tideline") }
                    ForEach(routines.routines) { routine in
                        SwitchRow(title: routine.name, symbol: "play.fill", active: false,
                                  busy: routines.running == routine.id) { model.run(routine) }
                    }
                }
                Divider().padding(.vertical, 4)
                column("Default Browser", symbol: "globe") {
                    if browsers.menuBrowsers.isEmpty { placeholder("No browsers found") }
                    ForEach(browsers.menuBrowsers) { browser in
                        SwitchRow(title: browser.name, icon: browsers.icon(for: browser, size: 18),
                                  active: browsers.isDefault(browser), busy: browsers.switchingTo == browser.id) {
                            model.makeDefault(browser)
                        }
                    }
                }
                Divider().padding(.vertical, 4)
                column("GitHub", symbol: "person.crop.circle") {
                    if !git.available { placeholder("Install the GitHub CLI") }
                    ForEach(git.accounts) { account in
                        SwitchRow(title: account.login, symbol: "person.crop.circle",
                                  active: account.active, busy: git.switching == account.login) { model.use(account) }
                    }
                }
            }
            .frame(height: columnsHeight)

            if let status = model.status {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, padding)
        .padding(.vertical, padding)
        .frame(width: QuickSwitcherController.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
    }

    private var rowCount: Int {
        max(routines.routines.count, browsers.menuBrowsers.count, git.accounts.count)
    }

    /// Every row when there is room, fewer (scrolling) when there is not.
    private var columnsHeight: CGFloat {
        let full = headerHeight + CGFloat(min(max(rowCount, 1), visibleRows)) * rowHeight
        let room = model.maxHeight - padding * 2 - (model.status == nil ? 0 : 22)
        return max(headerHeight + rowHeight, min(full, room))
    }

    private func column<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title.uppercased(), systemImage: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: headerHeight - 2)
            ScrollView(.vertical) {
                VStack(spacing: 0) { content() }
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One switch in a column: an icon, a name, and a tick when it is the active one.
private struct SwitchRow: View {
    let title: String
    var symbol: String?
    var icon: NSImage?
    let active: Bool
    var busy = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else if let icon {
                        Image(nsImage: icon).resizable()
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                    }
                }
                .frame(width: 16, height: 16)
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if active {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(background, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.bottom, 2)
    }

    private var background: Color {
        if active { return Color.accentColor.opacity(0.2) }
        return hovering ? Color.primary.opacity(0.08) : .clear
    }
}
