import AppKit
import ServiceManagement
import SuperAppCore

/// The four parts of SuperApp. Each can be switched off, and a switched-off
/// module registers nothing: no hotkey, no trackpad reader, no sync timer.
enum Module: String, CaseIterable, Identifiable {
    case capture, gestures, browsers, apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capture: return "Screen Capture"
        case .gestures: return "Trackpad Edges"
        case .browsers: return "Default Browser"
        case .apps: return "App Manager"
        }
    }

    var summary: String {
        switch self {
        case .capture: return "Hotkey region capture with an annotation editor (formerly Glimpse)."
        case .gestures: return "Slide along a trackpad edge for volume and brightness (formerly EdgeSlide)."
        case .browsers: return "Switch the default browser from the menu bar, with launcher apps."
        case .apps: return "Keeps the apps in your GitHub manifest installed."
        }
    }

    var symbol: String {
        switch self {
        case .capture: return "camera.viewfinder"
        case .gestures: return "slider.vertical.3"
        case .browsers: return "globe"
        case .apps: return "square.and.arrow.down.on.square"
        }
    }
}

/// App-wide preferences. Module-specific ones live with their module
/// (`CapturePreferences`, `GestureSettings`, `BrowserSettings`, `AppsSettings`).
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard
    static let didChangeModules = Notification.Name("SuperAppModulesChanged")

    private init() {
        defaults.register(defaults: [
            key(.capture): true,
            key(.browsers): true,
            key(.apps): true,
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
