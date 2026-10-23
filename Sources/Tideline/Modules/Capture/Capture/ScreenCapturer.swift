import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case permissionDenied
    case noDisplays
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Tideline needs Screen Recording permission to take screenshots."
        case .noDisplays:
            return "No displays were available to capture."
        case .captureFailed(let reason):
            return "Screen capture failed: \(reason)"
        }
    }
}

/// Grabs a full-resolution still of every display using ScreenCaptureKit.
///
/// The whole screen is captured *before* the selection overlay appears. That
/// way the overlay's dimming never contaminates the pixels, the magnifier can
/// read true colours, and "capture the selection" is just a crop — so there is
/// no flicker or race between hiding the UI and taking the shot.
enum ScreenCapturer {

    /// True if the Screen Recording TCC grant is already in place.
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Triggers the system permission prompt. Returns immediately; macOS only
    /// applies a fresh grant after the app restarts.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    static func captureAllDisplays() async throws -> [CapturedDisplay] {
        guard hasPermission else { throw CaptureError.permissionDenied }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }

        guard !content.displays.isEmpty else { throw CaptureError.noDisplays }

        // Keep Tideline's own windows (a previous editor, the prefs panel) out of
        // the frozen background.
        let ownApps = content.applications.filter {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier
        }

        let screensByID = Dictionary(
            uniqueKeysWithValues: NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
                guard let id = screen.displayID else { return nil }
                return (id, screen)
            }
        )

        var captured: [CapturedDisplay] = []
        for display in content.displays {
            guard let screen = screensByID[display.displayID] else {
                Log.capture.warning("SCDisplay \(display.displayID) has no matching NSScreen; skipping")
                continue
            }
            let scale = screen.backingScaleFactor
            let config = SCStreamConfiguration()
            // SCDisplay dimensions are points; ask for native pixels.
            config.width = Int((CGFloat(display.width) * scale).rounded())
            config.height = Int((CGFloat(display.height) * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            config.scalesToFit = false

            let filter = SCContentFilter(
                display: display, excludingApplications: ownApps, exceptingWindows: []
            )
            do {
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: config
                )
                captured.append(
                    CapturedDisplay(
                        displayID: display.displayID, screen: screen, image: image, scale: scale
                    )
                )
            } catch {
                Log.capture.error("Capture failed for display \(display.displayID): \(error.localizedDescription)")
            }
        }

        guard !captured.isEmpty else {
            throw CaptureError.captureFailed("every display failed to capture")
        }
        return captured
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
