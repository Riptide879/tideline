import AppKit

/// Writes a snapshot of what the trackpad-edge module is seeing to
/// `~/Library/Caches/com.gregg.superapp/gestures-status.json`, refreshed every
/// few seconds.
///
/// It answers, from outside the process, the three questions that otherwise
/// need guesswork: is Accessibility granted, is the trackpad being read, and
/// are gestures resolving to an action.
enum GestureDiagnostics {

    static let path = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.gregg.superapp", isDirectory: true)
        .appendingPathComponent("gestures-status.json")

    static func write(reader: MultitouchReader, engine: GestureEngine) {
        let settings = GestureSettings.shared
        var report: [String: Any] = [
            "updated": ISO8601DateFormatter().string(from: Date()),
            "accessibilityTrusted": AXIsProcessTrusted(),
            "trackpadsAttached": reader.deviceCount,
            "trackpadsStreaming": reader.isStreaming,
            "enabled": settings.enabled,
            "backendSetting": settings.backendMode.rawValue,
            "backendInUse": [
                "volume": SystemControls.backend(for: .volume).rawValue,
                "displayBrightness": SystemControls.backend(for: .displayBrightness).rawValue,
                "keyboardBrightness": SystemControls.backend(for: .keyboardBrightness).rawValue,
            ],
            "mediaKeysWork": [
                "volume": SystemControls.mediaKeyResults[.volume].map { $0 ? "yes" : "no" } ?? "unprobed",
                "displayBrightness": SystemControls.mediaKeyResults[.displayBrightness].map { $0 ? "yes" : "no" } ?? "unprobed",
            ],
            "keyboardBacklightAvailable": KeyboardBacklight.isAvailable,
            "keyboardAutoBrightness": KeyboardBacklight.autoBrightnessEnabled,
            "primaryModifier": settings.primaryModifier.title,
            "keyboardBacklightModifier":
                settings.secondaryEnabled ? settings.secondaryModifier.title : "off",
            "edgeWidth": settings.edgeWidth,
            "stepsPerSwipe": settings.effectiveTicks,
        ]
        report.merge(engine.diagnostics) { current, _ in current }

        guard let data = try? JSONSerialization.data(
            withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: path, options: .atomic)
    }
}
