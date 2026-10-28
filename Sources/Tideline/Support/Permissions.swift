import AppKit
import CoreGraphics

/// The two privacy grants Tideline uses, and which modules need them.
///
/// Both are keyed to the app's code signature. Signed with a stable identity
/// (`make setup`; docs/development.md, "Signing") they survive rebuilds;
/// signed ad-hoc they are dropped every time the binary changes.
enum Permission: CaseIterable, Identifiable {
    /// Capture reads screen pixels.
    case screenRecording
    /// Trackpad Edges posts media keys; Default Browser presses the
    /// "Use …" button in the system's confirmation dialog; the Quick
    /// Switcher follows Search or Ask through Siri's accessibility.
    case accessibility

    var id: Self { self }

    var title: String {
        switch self {
        case .screenRecording: return "Screen Recording"
        case .accessibility: return "Accessibility"
        }
    }

    var usedBy: String {
        switch self {
        case .screenRecording: return "Screen Capture"
        case .accessibility: return "Trackpad Edges, Default Browser and the Quick Switcher"
        }
    }

    var isGranted: Bool {
        switch self {
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .accessibility: return AXIsProcessTrusted()
        }
    }

    /// Adds Tideline to the relevant list in System Settings (switched off),
    /// then opens that pane.
    func request() {
        switch self {
        case .screenRecording:
            CGRequestScreenCaptureAccess()
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        openSettings()
    }

    func openSettings() {
        let anchor = self == .screenRecording ? "Privacy_ScreenCapture" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
