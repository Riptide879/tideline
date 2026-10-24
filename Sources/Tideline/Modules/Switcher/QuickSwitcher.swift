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
    /// The height there is room for; the columns scroll past it.
    @Published var room: CGFloat = .infinity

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

    var rowCount: Int {
        max(routines.routines.count, browsers.menuBrowsers.count, git.accounts.count)
    }

    /// Brings the lists up to date while nothing is on screen, so showing
    /// never waits on them or changes size as they arrive.
    func refresh() {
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

/// The strip's measurements, shared by the window (which sizes itself before
/// showing, so nothing jumps) and the view (which fills it).
enum SwitchStripLayout {
    static let width: CGFloat = 600
    static let rowHeight: CGFloat = 28
    static let headerHeight: CGFloat = 20
    static let padding: CGFloat = 10
    static let statusHeight: CGFloat = 20
    /// Rows a column shows before it scrolls.
    static let visibleRows = 6

    static func columnsHeight(rows: Int, room: CGFloat, status: Bool) -> CGFloat {
        let full = headerHeight + CGFloat(min(max(rows, 1), visibleRows)) * rowHeight
        let available = room - padding * 2 - (status ? statusHeight : 0)
        return max(headerHeight + rowHeight, min(full, available))
    }

    static func height(rows: Int, room: CGFloat, status: Bool) -> CGFloat {
        padding * 2 + columnsHeight(rows: rows, room: room, status: status) + (status ? statusHeight : 0)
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
        // A list or the status line changing while it is up resizes it smoothly.
        Publishers.Merge4(
            model.routines.objectWillChange.map { _ in () },
            model.browsers.$browsers.map { _ in () },
            model.git.$accounts.map { _ in () },
            model.$status.map { _ in () }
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
        guard mode != .onItsOwn else { return }
        let panel = makePanelIfNeeded()
        Log.app.info("Search or Ask opened at \(Int(bar.minX)),\(Int(bar.minY)) \(Int(bar.width))x\(Int(bar.height))")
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
        let moved = Self.anchor(for: bar)
        if let anchor, abs(moved.x - anchor.x) < 3, abs(moved.y - anchor.y) < 3 { return }
        Log.app.info("Search or Ask moved to \(Int(bar.minX)),\(Int(bar.minY)) \(Int(bar.width))x\(Int(bar.height))")
        anchor = moved
        pendingFollow?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.relayout(animated: true) }
        pendingFollow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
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
            context.duration = 0.12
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
        let width = SwitchStripLayout.width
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
            contentRect: NSRect(x: 0, y: 0, width: SwitchStripLayout.width, height: 160),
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
            model: model, routines: model.routines, browsers: model.browsers, git: model.git
        ))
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

/// Routines, default browser and GitHub account, a column each. Fills the
/// window, which has already been sized to fit.
struct SwitchStrip: View {
    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var routines: RoutinesModule
    @ObservedObject var browsers: BrowsersModule
    @ObservedObject var git: GitAccountsModule

    private typealias Layout = SwitchStripLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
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

    private func column<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title.uppercased(), systemImage: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: Layout.headerHeight - 2)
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
            .frame(height: SwitchStripLayout.rowHeight - 2)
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
