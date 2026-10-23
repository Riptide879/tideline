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
        case ask(String)

        var id: String {
            switch self {
            case let .routine(r): return "routine:\(r.id)"
            case let .browser(b): return "browser:\(b.id)"
            case let .github(a): return "github:\(a.login)"
            case let .app(a): return "app:\(a.id)"
            case .ask: return "ask"
            }
        }
    }

    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            // An answer belongs to the text it answered; the conversation stays
            // for a follow-up.
            if assistant.question != nil { assistant.reset() }
        }
    }
    @Published var selection = 0
    /// What the last click did, shown along the bottom.
    @Published var status: String?
    /// Bumped each time the panel opens, to put the cursor back in the search field.
    @Published private(set) var opened = 0

    let routines: RoutinesModule
    let browsers: BrowsersModule
    let git: GitAccountsModule
    let assistant = Assistant()
    /// Closes the panel, optionally giving the previous app its focus back.
    var close: (_ restoreFocus: Bool) -> Void = { _ in }
    /// Brings the panel back to the front after macOS's browser dialog.
    var refocus: () -> Void = {}

    init(routines: RoutinesModule, browsers: BrowsersModule, git: GitAccountsModule) {
        self.routines = routines
        self.browsers = browsers
        self.git = git
        assistant.context = { [unowned self] in self.facts() }
    }

    func prepare() {
        query = ""
        selection = 0
        status = nil
        opened += 1
        assistant.reset(forget: true)
        browsers.refreshIfStale()
        Task { await git.refresh() }
    }

    /// What the query matches: routines and switches by name, then apps, and
    /// asking Apple Intelligence, first when the query reads like a question
    /// or nothing else matches. Names that start with the query come first.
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
            .sorted { $0.1 < $1.1 }.prefix(6).map(\.0)
        let matches = switches + apps
        let ask = Item.ask(query.trimmingCharacters(in: .whitespaces))
        return looksLikeQuestion || matches.isEmpty ? [ask] + matches : matches + [ask]
    }

    private var looksLikeQuestion: Bool {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasSuffix("?") { return true }
        let words = text.split(separator: " ")
        let starters: Set<Substring> = ["what", "how", "why", "when", "where", "who", "which", "is", "are", "can", "could",
                                        "should", "do", "does", "explain", "define", "convert", "summarize", "write", "tell"]
        return words.count >= 4 || (words.count >= 2 && starters.contains(words[0]))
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
        case let .ask(text):
            assistant.ask(text)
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

    /// This Mac's setup, for answering questions about it.
    private func facts() -> String {
        var lines = ["Facts about this Mac, from Tideline:"]
        if let browser = browsers.defaultBrowser { lines.append("- Default browser: \(browser.name)") }
        let others = browsers.menuBrowsers.map(\.name)
        if !others.isEmpty { lines.append("- Browsers Tideline can make the default: \(others.joined(separator: ", "))") }
        if let login = git.activeLogin { lines.append("- Active GitHub account: \(login)") }
        let logins = git.accounts.map(\.login)
        if !logins.isEmpty { lines.append("- GitHub accounts signed in: \(logins.joined(separator: ", "))") }
        for routine in routines.routines {
            var parts: [String] = []
            if !routine.quit.isEmpty { parts.append("quits \(routine.quit.joined(separator: ", "))") }
            if !routine.open.isEmpty { parts.append("opens \(routine.open.joined(separator: ", "))") }
            if !routine.openHidden.isEmpty { parts.append("opens hidden \(routine.openHidden.joined(separator: ", "))") }
            if !routine.hide.isEmpty { parts.append("hides \(routine.hide.joined(separator: ", "))") }
            if let browser = routine.browser { parts.append("makes \(browser) the default browser") }
            if let github = routine.github { parts.append("switches GitHub to \(github)") }
            if let shortcut = routine.shortcut { parts.append("runs the Shortcut \(shortcut)") }
            lines.append("- Routine \"\(routine.name)\": " + (parts.isEmpty ? "empty so far" : parts.joined(separator: "; ")))
        }
        return lines.joined(separator: "\n")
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
        // Near where Spotlight sits, with the top edge fixed so the panel
        // grows downward as results come in.
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = panel.frame.size
            let top = visible.maxY - visible.height * 0.18
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: top - size.height))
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

    /// Follows the content's height, keeping the top edge where it is.
    fileprivate func fit(height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true, animate: false)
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
            contentRect: NSRect(x: 0, y: 0, width: QuickSwitcherView.width, height: 300),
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

        let view = QuickSwitcherView(model: model, routines: model.routines, browsers: model.browsers,
                                     git: model.git, assistant: model.assistant) { [weak self] height in
            self?.fit(height: height)
        }
        let host = NSHostingView(rootView: view)
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: 20)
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
    static let width: CGFloat = 700

    @ObservedObject var model: QuickSwitcherModel
    @ObservedObject var routines: RoutinesModule
    @ObservedObject var browsers: BrowsersModule
    @ObservedObject var git: GitAccountsModule
    @ObservedObject var assistant: Assistant
    let heightChanged: (CGFloat) -> Void
    @FocusState private var searchFocused: Bool
    /// How tall the results are, so the panel fits them up to a limit and
    /// scrolls past it.
    @State private var resultsHeight: CGFloat = 0

    /// Rows a column shows before it scrolls.
    private let visibleRows = 5
    private let rowHeight: CGFloat = 30

    var body: some View {
        VStack(spacing: 0) {
            switchGrid
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 10)
            Divider()
            searchField
            if !model.query.isEmpty {
                Divider()
                results
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
        .onAppear { searchFocused = true }
        .onChange(of: model.opened) { _, _ in searchFocused = true }
    }

    // MARK: Switches

    private var switchGrid: some View {
        HStack(alignment: .top, spacing: 0) {
            column("Routines", symbol: "play.circle") {
                if routines.routines.isEmpty { placeholder("Add routines in Tideline > Routines") }
                ForEach(routines.routines) { routine in
                    SwitchRow(title: routine.name, symbol: routines.running == routine.id ? "hourglass" : "play.fill",
                              active: false, busy: routines.running == routine.id) {
                        model.activate(.routine(routine))
                    }
                }
            }
            Divider().padding(.vertical, 2)
            column("Default Browser", symbol: "globe") {
                if browsers.menuBrowsers.isEmpty { placeholder("No browsers found") }
                ForEach(browsers.menuBrowsers) { browser in
                    SwitchRow(title: browser.name, icon: browsers.icon(for: browser, size: 18),
                              active: browsers.isDefault(browser), busy: browsers.switchingTo == browser.id) {
                        model.activate(.browser(browser))
                    }
                }
            }
            Divider().padding(.vertical, 2)
            column("GitHub Account", symbol: "person.crop.circle") {
                if !git.available { placeholder("Install the GitHub CLI") }
                ForEach(git.accounts) { account in
                    SwitchRow(title: account.login, symbol: "person.crop.circle",
                              active: account.active, busy: git.switching == account.login) {
                        model.activate(.github(account))
                    }
                }
            }
        }
        .frame(height: 24 + CGFloat(min(max(rowCount, 2), visibleRows)) * rowHeight)
    }

    private var rowCount: Int {
        max(routines.routines.count, browsers.menuBrowsers.count, git.accounts.count)
    }

    private func column<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title.uppercased(), systemImage: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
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

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
            TextField(assistant.isAvailable ? "Search apps, or ask Apple Intelligence" : "Search apps", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .focused($searchFocused)
                .onSubmit { model.activateSelection() }
            Image(nsImage: TidelineGlyph.image(size: 22)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: Results

    private var results: some View {
        let items = model.results
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if assistant.question != nil {
                        AnswerCard(assistant: assistant)
                            .padding(.bottom, 6)
                            .id("answer")
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button { model.activate(item) } label: {
                            resultRow(item, selected: index == model.selection)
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
                .padding(10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resultsHeight = $0 }
            }
            .frame(height: min(max(resultsHeight, 44), 400))
            .onChange(of: model.selection) { _, index in
                if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
            }
            .onChange(of: assistant.question) { _, question in
                if question != nil { proxy.scrollTo("answer", anchor: .top) }
            }
        }
    }

    @ViewBuilder private func resultRow(_ item: QuickSwitcherModel.Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            switch item {
            case let .routine(routine):
                Image(systemName: "play.circle.fill").font(.title3).frame(width: 24)
                Text("Run \(routine.name)")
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
            case let .ask(text):
                IntelligenceMark().font(.title3).frame(width: 24)
                if let reason = assistant.unavailableReason {
                    Text(reason).foregroundStyle(.secondary)
                } else {
                    Text("Ask Apple Intelligence: “\(text)”").lineLimit(1)
                }
                Spacer()
                if selected { Text("↩").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            Text("↩ open or ask")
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
            .frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.bottom, 2)
    }

    private var background: Color {
        if active { return Color.accentColor.opacity(0.18) }
        return hovering ? Color.primary.opacity(0.08) : .clear
    }
}

/// Apple Intelligence's answer, written in as it streams.
private struct AnswerCard: View {
    @ObservedObject var assistant: Assistant
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                IntelligenceMark()
                Text("Apple Intelligence").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if assistant.isResponding {
                    ProgressView().controlSize(.small)
                } else if !assistant.answer.isEmpty {
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(assistant.answer, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
            }
            if let question = assistant.question {
                Text(question).font(.headline)
            }
            if let failure = assistant.failure {
                Text(failure).foregroundStyle(.secondary)
            } else if assistant.answer.isEmpty {
                Text("Thinking…").foregroundStyle(.secondary)
            } else {
                Text(rendered).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(IntelligenceMark.gradient.opacity(assistant.isResponding ? 0.9 : 0.45), lineWidth: 1.5)
        )
        .animation(.easeOut(duration: 0.2), value: assistant.isResponding)
    }

    private var rendered: AttributedString {
        (try? AttributedString(markdown: assistant.answer,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(assistant.answer)
    }
}

/// Apple Intelligence's symbol in its colours.
private struct IntelligenceMark: View {
    static let gradient = AngularGradient(colors: [.blue, .purple, .pink, .orange, .yellow, .blue], center: .center)

    var body: some View {
        Image(systemName: NSImage(systemSymbolName: "apple.intelligence", accessibilityDescription: nil) == nil
              ? "sparkles" : "apple.intelligence")
            .foregroundStyle(LinearGradient(colors: [.blue, .purple, .pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
