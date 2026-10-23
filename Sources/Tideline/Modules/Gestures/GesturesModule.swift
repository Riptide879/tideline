import AppKit

/// Trackpad Edges, formerly EdgeSlide: hold a modifier and slide along a
/// trackpad edge for volume, display brightness and keyboard backlight.
///
/// This is EdgeSlide's app delegate as a start/stop-able module. The engine,
/// multitouch reader and both output backends are unchanged; the EdgeSlide
/// README's notes on device lifetimes and the keyboard-backlight caveat apply.
final class GesturesModule {
    private let reader = MultitouchReader()
    private let engine = GestureEngine()
    private var healthTimer: Timer?
    private var wakeObservers: [NSObjectProtocol] = []
    private var probed = false

    private(set) var isRunning = false
    var isAvailable: Bool { reader.isAvailable }
    var trackpadCount: Int { reader.deviceCount }

    func start() {
        guard !isRunning else { return }
        guard reader.isAvailable else {
            Log.gestures.error("MultitouchSupport could not be loaded; Trackpad Edges is unavailable")
            return
        }
        isRunning = true
        reader.onFrame = { [weak self] touches in self?.engine.handle(frame: touches) }
        reader.startTracking()

        if !probed {
            probed = true
            // Settle which output path actually works on this machine.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { SystemControls.probeMediaKeysIfNeeded() }
        }
        observeWakeEvents()

        // Re-attach after a trackpad is plugged in or unplugged, and make sure
        // a half-finished gesture never leaves the pointer detached.
        healthTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.reader.syncDevicesIfNeeded()
            self.engine.recoverCursorIfStuck()
            GestureDiagnostics.write(reader: self.reader, engine: self.engine)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        healthTimer?.invalidate()
        healthTimer = nil
        wakeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        wakeObservers = []
        engine.endGesture()
        reader.onFrame = nil
        reader.stopTracking()
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// A settings change can alter which gesture is live; drop any in progress.
    func settingsChanged() {
        engine.endGesture()
    }

    /// Sleep, lid close and fast user switching all leave the multitouch
    /// callback detached; re-registering restores it.
    private func observeWakeEvents() {
        let center = NSWorkspace.shared.notificationCenter
        for name: NSNotification.Name in [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            wakeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    guard let self, self.isRunning else { return }
                    self.engine.endGesture()
                    self.reader.startTracking()
                }
            })
        }
    }

    /// Plain-language description of the current bindings, for the menu.
    static func gestureSummary() -> [String] {
        let settings = GestureSettings.shared
        let modifier = settings.primaryModifier.title
        let volumeEdge = settings.swapSides ? "left" : "right"
        let brightnessEdge = settings.swapSides ? "right" : "left"
        var lines = [
            "\(modifier) + slide \(volumeEdge) edge → Volume",
            "\(modifier) + slide \(brightnessEdge) edge → Brightness",
        ]
        if settings.secondaryEnabled {
            lines.append("\(settings.secondaryModifier.title) + slide either edge → Keyboard backlight")
        }
        return lines
    }
}
