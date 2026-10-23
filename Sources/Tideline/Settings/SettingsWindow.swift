import AppKit
import Combine
import SwiftUI

/// Which Settings tab is showing; the menu can open straight to one.
final class SettingsRouter: ObservableObject {
    enum Tab: String, CaseIterable {
        case general, capture, gestures, browsers, apps, routines, github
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
        let host = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: host)
        window.title = "Tideline Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 760, height: 600))
        window.contentMinSize = NSSize(width: 680, height: 480)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TidelineSettings")
        super.init(window: window)
        if !window.setFrameUsingName("TidelineSettings") { window.center() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

struct SettingsView: View {
    let delegate: AppDelegate
    @EnvironmentObject private var router: SettingsRouter

    var body: some View {
        TabView(selection: $router.tab) {
            GeneralTab(delegate: delegate)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsRouter.Tab.general)
            CaptureTab(delegate: delegate)
                .tabItem { Label("Capture", systemImage: Module.capture.symbol) }
                .tag(SettingsRouter.Tab.capture)
            GesturesTab(delegate: delegate)
                .tabItem { Label("Trackpad", systemImage: Module.gestures.symbol) }
                .tag(SettingsRouter.Tab.gestures)
            BrowsersTab()
                .tabItem { Label("Browsers", systemImage: Module.browsers.symbol) }
                .tag(SettingsRouter.Tab.browsers)
            AppsTab()
                .tabItem { Label("Apps", systemImage: Module.apps.symbol) }
                .tag(SettingsRouter.Tab.apps)
            RoutinesTab(delegate: delegate)
                .tabItem { Label("Routines", systemImage: "play.circle") }
                .tag(SettingsRouter.Tab.routines)
            GitHubTab()
                .tabItem { Label("GitHub", systemImage: "person.2.circle") }
                .tag(SettingsRouter.Tab.github)
        }
        .padding(.top, 4)
        .frame(minWidth: 680, minHeight: 480)
    }
}

// MARK: - General

struct GeneralTab: View {
    let delegate: AppDelegate
    @EnvironmentObject private var settings: AppSettings
    @State private var loginError: String?
    @State private var tick = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Modules") {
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
                            Image(systemName: module.symbol)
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
                    .font(.caption).foregroundStyle(.secondary)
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
