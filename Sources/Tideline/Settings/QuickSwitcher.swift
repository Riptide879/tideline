import AppKit
import Carbon.HIToolbox
import SwiftUI
import TidelineCore

// MARK: - Settings

enum QuickSwitcherSettings {
    private static let key = "switcher.hotKey"

    /// ⌥Space unless changed. ⌘Space works too once Spotlight's own shortcut
    /// is moved (System Settings > Keyboard > Keyboard Shortcuts > Spotlight).
    static let defaultHotKey = KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .option)

    static var hotKey: KeyCombo {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let combo = try? JSONDecoder().decode(KeyCombo.self, from: data), combo.isValid else { return defaultHotKey }
            return combo
        }
        set {
            guard newValue.isValid, let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - Model

@MainActor
final class QuickSwitcherModel: ObservableObject {
    enum Item: Identifiable {
        case routine(Routine)
        case browser(BrowserItem)
        case github(GitAccountsModule.Account)
        case app(AppFinder.InstalledApp)
        case spotlight(String)

        var id: String {
            switch self {
            case let .routine(r): return "routine:\(r.id)"
            case let .browser(b): return "browser:\(b.id)"
            case let .github(a): return "github:\(a.login)"
            case let .app(a): return "app:\(a.id)"
            case let .spotlight(q): return "spotlight:\(q)"
            }
        }
    }

    @Published var query = "" {
        didSet { if query != oldValue { selection = 0 } }
    }
    @Published var selection = 0
    /// What the last click did, shown along the bottom.
    @Published var status: String?
    /// Bumped each time the panel opens, to put the cursor back in the search field.
    @Published private(set) var opened = 0

    let routines: RoutinesModule
    let browsers: BrowsersModule
    let git: GitAccountsModule
    /// Closes the panel, optionally giving the previous app its focus back.
    var close: (_ restoreFocus: Bool) -> Void = { _ in }
    /// Brings the panel back to the front after macOS's browser dialog.
    var refocus: () -> Void = {}

    init(routines: RoutinesModule, browsers: BrowsersModule, git: GitAccountsModule) {
        self.routines = routines
        self.browsers = browsers
        self.git = git
    }

    func prepare() {
        query = ""
        selection = 0
        status = nil
        opened += 1
        browsers.refreshIfStale()
        Task { await git.refresh() }
    }

    /// What the query matches: routines and switches by name, then apps,
    /// then a hand-off to Spotlight. Names that start with the query come first.
    var results: [Item] {
        let q = AppFinder.normalize(query)
        guard !q.isEmpty else { return [] }
        func rank(_ name: String) -> Int? {
            let n = AppFinder.normalize(name)
            if n.hasPrefix(q) { return 0 }
            if n.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 1 }
            return n.contains(q) ? 2 : nil
        }
        var scored: [(Item, Int)] = []
        scored += routines.routines.compactMap { r in rank(r.name).map { (.routine(r), $0) } }
        scored += browsers.menuBrowsers.compactMap { b in rank(b.name).map { (.browser(b), $0) } }
        scored += git.accounts.compactMap { a in rank(a.login).map { (.github(a), $0) } }
        let switches = scored.sorted { $0.1 < $1.1 }.map(\.0)
        let apps = AppFinder.installedApps().compactMap { app in rank(app.name).map { (Item.app(app), $0) } }
            .sorted { $0.1 < $1.1 }.prefix(8).map(\.0)
        return switches + apps + [.spotlight(query)]
    }

    func activate(_ item: Item) {
        switch item {
        case let .routine(routine):
            close(true)
            Task { await routines.run(routine) }
        case let .browser(browser):
            Task {
                await browsers.makeDefault(browser)
                status = browsers.message
                refocus()
            }
        case let .github(account):
            Task {
                await git.switchTo(account.login)
                status = git.message
            }
        case let .app(app):
            close(false)
            NSWorkspace.shared.openApplication(at: app.url, configuration: .init(), completionHandler: nil)
        case let .spotlight(text):
            close(false)
            NSWorkspace.shared.showSearchResults(forQueryString: text)
        }
    }

    func activateSelection() {
        let items = results
        guard items.indices.contains(selection) else { return }
        activate(items[selection])
    }

    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }
}

// MARK: - Panel

/// A borderless floating panel that can take keyboard focus, like Spotlight's.
final class QuickSwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor
final class QuickSwitcherController: NSObject, NSWindowDelegate {
    let model: QuickSwitcherModel
    private var panel: QuickSwitcherPanel?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?

    init(model: QuickSwitcherModel) {
        self.model = model
        super.init()
        model.close = { [weak self] restore in self?.hide(restoreFocus: restore) }
        model.refocus = { [weak self] in
            guard let panel = self?.panel, panel.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    var isVisible: Bool { panel?.isVisible == true }
    var window: NSWindow? { panel }

    func toggle() {
        isVisible ? hide(restoreFocus: true) : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if NSRunningApplication.current != NSWorkspace.shared.frontmostApplication {
            previousApp = NSWorkspace.shared.frontmostApplication
        }
        model.prepare()
        // Where Spotlight sits: centred, a third of the way down the active screen.
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - frame.height / 3 - size.height / 2))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        watchKeys()
    }

    func hide(restoreFocus: Bool) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel?.orderOut(nil)
        if restoreFocus { previousApp?.activate() }
        previousApp = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking elsewhere dismisses it, as Spotlight does; macOS's
        // default-browser dialog taking focus does not.
        guard model.browsers.switchingTo == nil else { return }
        hide(restoreFocus: false)
    }

    /// Arrows and Esc, which the search field would otherwise keep for itself.
    private func watchKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            switch Int(event.keyCode) {
            case kVK_Escape:
                self.hide(restoreFocus: true)
            case kVK_DownArrow:
                self.model.move(1)
            case kVK_UpArrow:
                self.model.move(-1)
            default:
                return event
            }
            return nil
        }
    }

    private func makePanel() -> QuickSwitcherPanel {
        let panel = QuickSwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self

        let host = NSHostingView(rootView: QuickSwitcherView(model: model, routines: model.routines,
                                                             browsers: model.browsers, git: model.git))
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: 18)
        host.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        return panel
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

struct QuickSwitcherView: View {
    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var routines: RoutinesModule
    @ObservedObject var browsers: BrowsersModule
    @ObservedObject var git: GitAccountsModule
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField("Search apps, or switch below", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22))
                    .focused($searchFocused)
                    .onSubmit { model.activateSelection() }
                Image(nsImage: TidelineGlyph.image(size: 22)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.query.isEmpty {
                            switches
                        } else {
                            resultList
                        }
                    }
                    .padding(16)
                }
                .onChange(of: model.selection) { _, index in
                    let items = model.results
                    if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
                }
            }

            Divider()
            HStack(spacing: 14) {
                Text("↩ open").monospacedDigit()
                Text("↑↓ choose")
                Text("esc close")
                Spacer()
                if let status = model.status {
                    Text(status).lineLimit(1).truncationMode(.tail)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(width: 640, height: 420)
        .onAppear { searchFocused = true }
        .onChange(of: model.opened) { _, _ in searchFocused = true }
    }

    // MARK: Switches

    @ViewBuilder private var switches: some View {
        section("Routines") {
            if routines.routines.isEmpty {
                Text("No routines yet. Add them in Settings > Routines.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(routines.routines) { routine in
                chip(routine.name, symbol: routines.running == routine.id ? "hourglass" : "play.fill", active: false) {
                    model.activate(.routine(routine))
                }
            }
        }
        section("Default browser") {
            ForEach(browsers.menuBrowsers) { browser in
                chip(browser.name, icon: browsers.icon(for: browser, size: 18), active: browsers.isDefault(browser),
                     busy: browsers.switchingTo == browser.id) {
                    model.activate(.browser(browser))
                }
            }
        }
        section("GitHub account") {
            if !git.available {
                Text("Install the GitHub CLI (gh) and run `gh auth login`.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(git.accounts) { account in
                chip(account.login, symbol: "person.crop.circle", active: account.active, busy: git.switching == account.login) {
                    model.activate(.github(account))
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            FlowRow { content() }
        }
    }

    private func chip(_ title: String, symbol: String? = nil, icon: NSImage? = nil, active: Bool,
                      busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else if let icon {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                } else if let symbol {
                    Image(systemName: symbol).font(.caption)
                }
                Text(title)
                if active { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.accentColor.opacity(0.6) : .clear))
        }
        .buttonStyle(.plain)
    }

    // MARK: Results

    private var resultList: some View {
        let items = model.results
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { model.activate(item) } label: {
                    resultRow(item)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(index == model.selection ? Color.accentColor.opacity(0.22) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func resultRow(_ item: QuickSwitcherModel.Item) -> some View {
        HStack(spacing: 10) {
            switch item {
            case let .routine(routine):
                Image(systemName: "play.circle.fill").font(.title3).frame(width: 24)
                Text(routine.name)
                Spacer()
                Text("Routine").font(.caption).foregroundStyle(.secondary)
            case let .browser(browser):
                Image(nsImage: browsers.icon(for: browser, size: 24)).resizable().frame(width: 24, height: 24)
                Text("Make \(browser.name) the default browser")
                Spacer()
                if browsers.isDefault(browser) { Text("Default").font(.caption).foregroundStyle(.secondary) }
            case let .github(account):
                Image(systemName: "person.crop.circle").font(.title3).frame(width: 24)
                Text("Use GitHub account \(account.login)")
                Spacer()
                if account.active { Text("Active").font(.caption).foregroundStyle(.secondary) }
            case let .app(app):
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 24, height: 24)
                Text(app.name)
                Spacer()
                Text("App").font(.caption).foregroundStyle(.secondary)
            case let .spotlight(text):
                Image(systemName: "magnifyingglass").font(.title3).frame(width: 24)
                Text("Search Spotlight for “\(text)”")
                Spacer()
            }
        }
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
