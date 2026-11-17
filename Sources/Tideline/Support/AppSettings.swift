import AppKit
import ServiceManagement
import TidelineCore

/// The parts of Tideline that can be switched off. A switched-off module
/// registers nothing: no hotkey, no trackpad reader, no sync timer.
enum Module: String, CaseIterable, Identifiable {
    case capture, gestures, browsers, apps, claude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capture: return "Screen Capture"
        case .gestures: return "Trackpad Edges"
        case .browsers: return "Default Browser"
        case .apps: return "App Manager"
        case .claude: return "Claude Accounts"
        }
    }

    var summary: String {
        switch self {
        case .capture: return "Hotkey region capture with an annotation editor."
        case .gestures: return "Slide along a trackpad edge for volume and brightness."
        case .browsers: return "Switch the default browser from the menu bar, with launcher apps."
        case .apps: return "Keeps the apps in your GitHub manifest installed."
        case .claude: return "Switch the Claude app and Claude Code between your personal and work accounts."
        }
    }

    var symbol: String {
        switch self {
        case .capture: return "camera.viewfinder"
        case .gestures: return "slider.vertical.3"
        case .browsers: return "globe"
        case .apps: return "square.and.arrow.down.on.square"
        case .claude: return "sparkle"
        }
    }
}

/// App-wide preferences. Module-specific ones live with their module
/// (`CapturePreferences`, `GestureSettings`, `BrowserSettings`, `AppsSettings`).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    static let didChangeModules = Notification.Name("TidelineModulesChanged")

    private init() {
        defaults.register(defaults: [
            key(.capture): true,
            key(.browsers): true,
            // Opt-in: it installs software. OptInDefaults keeps it on where
            // it was on before.
            key(.apps): false,
        ])
    }

    private func key(_ module: Module) -> String { "modules.\(module.rawValue).enabled" }

    func isEnabled(_ module: Module) -> Bool {
        // Trackpad Edges keeps EdgeSlide's own on/off switch, so the menu toggle
        // and the Settings switch are one setting rather than two.
        if module == .gestures { return GestureSettings.shared.enabled }
        return defaults.bool(forKey: key(module))
    }

    func setEnabled(_ module: Module, _ enabled: Bool) {
        objectWillChange.send()
        if module == .gestures {
            GestureSettings.shared.enabled = enabled
        } else {
            defaults.set(enabled, forKey: key(module))
        }
        NotificationCenter.default.post(name: Self.didChangeModules, object: module)
    }

    // MARK: Login item

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        objectWillChange.send()
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
