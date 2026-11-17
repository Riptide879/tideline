import AppKit
import Combine
import SwiftUI

/// Which page of the Tideline window is showing; the menu and links can open
/// straight to one.
final class SettingsRouter: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case about, general, routines, browsers, github, claude, apps, capture, gestures

        var id: String { rawValue }

        var title: String {
            switch self {
            case .about: return "About Tideline"
            case .general: return "General"
            case .routines: return "Routines & Switcher"
            case .browsers: return "Default Browser"
            case .github: return "GitHub Accounts"
            case .claude: return "Claude Accounts"
            case .apps: return "App Manager"
            case .capture: return "Screen Capture"
            case .gestures: return "Trackpad Edges"
            }
        }

        var subtitle: String {
            switch self {
            case .about: return "What Tideline is for, and how it works."
            case .general: return "Components, permissions, startup and uninstalling."
            case .routines: return "Start Work, Stop Work and the rest, and the switches above Search or Ask."
            case .browsers: return Module.browsers.summary
            case .github: return "Switch gh and git between your GitHub accounts."
            case .claude: return Module.claude.summary
            case .apps: return Module.apps.summary
            case .capture: return Module.capture.summary
            case .gestures: return Module.gestures.summary
            }
        }

        var symbol: String {
            switch self {
            case .about: return "info"
            case .general: return "gearshape.fill"
            case .routines: return "play.fill"
            case .browsers: return "globe"
            case .github: return "person.2.fill"
            case .claude: return "sparkle"
            case .apps: return "square.and.arrow.down.fill"
            case .capture: return "camera.viewfinder"
            case .gestures: return "hand.draw.fill"
            }
        }

        var tint: Color {
            switch self {
            case .about: return Color(red: 0.84, green: 0.25, blue: 0.53)
            case .general: return .gray
            case .routines: return .orange
            case .browsers: return .blue
            case .github: return Color(white: 0.2)
            case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
            case .apps: return .green
            case .capture: return .purple
            case .gestures: return .teal
            }
        }

        /// The component a page turns on and off, if it is one.
        var module: Module? {
            switch self {
            case .browsers: return .browsers
            case .apps: return .apps
            case .capture: return .capture
            case .gestures: return .gestures
            case .claude: return .claude
            default: return nil
            }
        }
    }

    @Published var tab: Tab = .general
}

@MainActor
final class SettingsWindowController: NSWindowController {
    init(delegate: AppDelegate) {
        let root = SettingsView(delegate: delegate)
            .environmentObject(delegate.router)
            .environmentObject(delegate.browsers)
            .environmentObject(delegate.apps)
            .environmentObject(delegate.apps.store)
            .environmentObject(delegate.settings)
            .environmentObject(delegate.routines)
            .environmentObject(delegate.git)
            .environmentObject(delegate.claude)
        let host = NSHostingController(rootView: root)
        // The window keeps the size you give it; pages do not resize it.
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = "Tideline"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 980, height: 680))
        window.contentMinSize = NSSize(width: 880, height: 540)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TidelineWindow")
        super.init(window: window)
        if !window.setFrameUsingName("TidelineWindow") { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

struct SettingsView: View {
    let delegate: AppDelegate
    @EnvironmentObject private var router: SettingsRouter
    @EnvironmentObject private var settings: AppSettings

    private let groups: [(title: String?, tabs: [SettingsRouter.Tab])] = [
        (nil, [.about, .general]),
        ("Switching", [.routines, .browsers, .github, .claude]),
        ("Tools", [.apps, .capture, .gestures]),
    ]

    /// The sidebar's width. A plain two-pane layout rather than
    /// NavigationSplitView, which let pages squeeze the sidebar until its
    /// names were cut off.
    static let sidebarWidth: CGFloat = 230

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
                .background(SidebarMaterial())
            Divider()
            VStack(spacing: 0) {
                PaneHeader(tab: router.tab)
                Divider()
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 880, minHeight: 540)
    }

    private var sidebar: some View {
        List(selection: Binding(get: { router.tab }, set: { if let tab = $0 { router.tab = tab } })) {
            ForEach(groups, id: \.tabs) { group in
                Section {
                    ForEach(group.tabs) { tab in
                        HStack {
                            Label {
                                Text(tab == .about ? "About" : tab.title).lineLimit(1)
                            } icon: {
                                IconTile(symbol: tab.symbol, tint: tab.tint, size: 22)
                            }
                            Spacer()
                            if let module = tab.module, !settings.isEnabled(module) {
                                Text("Off").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .tag(tab)
                    }
                } header: {
                    if let title = group.title { Text(title) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top) { brand }
    }

    /// The logo and name at the top of the sidebar.
    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 1) {
                Text("Tideline").font(.title3.weight(.semibold))
                Text("Version \(AboutPage.version)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var page: some View {
        switch router.tab {
        case .about: AboutPage(delegate: delegate)
        case .general: GeneralTab(delegate: delegate)
        case .routines: RoutinesTab(delegate: delegate)
        case .browsers: BrowsersTab()
        case .github: GitHubTab()
        case .claude: ClaudeTab()
        case .apps: AppsTab()
        case .capture: CaptureTab(delegate: delegate)
        case .gestures: GesturesTab(delegate: delegate)
        }
    }
}

extension View {
    /// A form footer: small, secondary, and left-aligned, which grouped forms
    /// otherwise right-align when it wraps.
    func footnote() -> some View {
        font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The translucent material macOS uses behind sidebars.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A rounded, coloured square holding a symbol, as System Settings uses.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

/// The top of each page: what it is, and the switch for its component.
private struct PaneHeader: View {
    let tab: SettingsRouter.Tab
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: tab.symbol, tint: tab.tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).font(.title2.weight(.semibold))
                Text(tab.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if let module = tab.module {
                Toggle(isOn: Binding(get: { settings.isEnabled(module) }, set: { settings.setEnabled(module, $0) })) {
                    Text(settings.isEnabled(module) ? "On" : "Off").foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .help("Turn \(module.title) on or off")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}

// MARK: - General

struct GeneralTab: View {
    let delegate: AppDelegate
    @EnvironmentObject private var settings: AppSettings
    @ViewState private var loginError: String?
    @ViewState private var tick = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Components") {
                ForEach(Module.allCases) { module in
                    Toggle(isOn: Binding(
                        get: { _ = tick; return settings.isEnabled(module) },
                        set: { settings.setEnabled(module, $0) }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(module.title)
                                Text(module.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            if let tab = SettingsRouter.Tab.allCases.first(where: { $0.module == module }) {
                                IconTile(symbol: tab.symbol, tint: tab.tint, size: 26)
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(Permission.allCases) { permission in
                    HStack {
                        let granted = { _ = tick; return permission.isGranted }()
                        Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(granted ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(permission.title)
                            Text("Used by \(permission.usedBy)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if granted {
                            Text("Granted").foregroundStyle(.secondary)
                        } else {
                            Button("Grant…") { permission.request() }
                        }
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("A new Screen Recording grant takes effect after Tideline is quit and reopened.")
                    .footnote()
            }

            Section("Startup") {
                Toggle("Open Tideline at login", isOn: Binding(
                    get: { _ = tick; return settings.launchAtLogin },
                    set: { enabled in
                        do { try settings.setLaunchAtLogin(enabled) } catch { loginError = error.localizedDescription }
                    }
                ))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            let standalone = { _ = tick; return LegacyImport.runningStandaloneApps }()
            if !standalone.isEmpty {
                Section("Standalone apps") {
                    HStack {
                        Text("\(standalone.compactMap(\.localizedName).joined(separator: " and ")) still running alongside Tideline.")
                        Spacer()
                        Button("Quit Them") {
                            standalone.forEach { $0.terminate() }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { delegate.applyModules() }
                        }
                    }
                }
            }

            Section("Uninstall") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Uninstall Tideline")
                        Text("Removes Tideline, its launchers, login item, saved token, settings and permissions. Apps it installed stay.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Uninstall…", role: .destructive) { delegate.uninstall() }
                }
            }

            Section("Files") {
                HStack {
                    Text(Paths.support.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Show in Finder") {
                        Paths.ensure(Paths.support)
                        NSWorkspace.shared.activateFileViewerSelecting([Paths.support])
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in tick += 1 }
    }
}
