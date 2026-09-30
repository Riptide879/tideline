import AppKit

enum Edge: String { case left, right }

enum SlideAction: String, CaseIterable {
    case volume, displayBrightness, keyboardBrightness, none

    var title: String {
        switch self {
        case .volume: return "Volume"
        case .displayBrightness: return "Display brightness"
        case .keyboardBrightness: return "Keyboard backlight"
        case .none: return "Nothing"
        }
    }

    var symbolName: String {
        switch self {
        case .volume: return "speaker.wave.2.fill"
        case .displayBrightness: return "sun.max.fill"
        case .keyboardBrightness: return "keyboard.fill"
        case .none: return "circle.slash"
        }
    }
}

/// How a change is applied to the system.
enum BackendMode: String, CaseIterable {
    /// Probe media keys once at launch and use whichever path works.
    case auto
    /// Synthesise the media keys the physical F-keys send (native HUD).
    case mediaKeys
    /// Drive CoreAudio / DisplayServices / CoreBrightness (own HUD).
    case direct

    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .mediaKeys: return "Media keys"
        case .direct: return "Direct API"
        }
    }
}

/// A modifier combination, stored as the raw `CGEventFlags` bits we care about.
struct ModifierCombo: Equatable {
    let raw: UInt64

    static let mask: UInt64 = CGEventFlags.maskCommand.rawValue
        | CGEventFlags.maskAlternate.rawValue
        | CGEventFlags.maskControl.rawValue
        | CGEventFlags.maskShift.rawValue

    init(_ raw: UInt64) { self.raw = raw & ModifierCombo.mask }

    /// Live state of the physical modifier keys. Unlike a global event
    /// monitor this needs no Accessibility permission.
    static var current: ModifierCombo {
        ModifierCombo(CGEventSource.flagsState(.combinedSessionState).rawValue)
    }

    var isEmpty: Bool { raw == 0 }

    var title: String {
        if isEmpty { return "No modifier" }
        var s = ""
        if raw & CGEventFlags.maskControl.rawValue != 0 { s += "⌃" }
        if raw & CGEventFlags.maskAlternate.rawValue != 0 { s += "⌥" }
        if raw & CGEventFlags.maskShift.rawValue != 0 { s += "⇧" }
        if raw & CGEventFlags.maskCommand.rawValue != 0 { s += "⌘" }
        return s
    }

    static let none = ModifierCombo(0)
    static let command = ModifierCombo(CGEventFlags.maskCommand.rawValue)
    static let option = ModifierCombo(CGEventFlags.maskAlternate.rawValue)
    static let control = ModifierCombo(CGEventFlags.maskControl.rawValue)
    static let commandOption = ModifierCombo(
        CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue)
    static let commandControl = ModifierCombo(
        CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue)
    static let commandShift = ModifierCombo(
        CGEventFlags.maskCommand.rawValue | CGEventFlags.maskShift.rawValue)
    static let optionControl = ModifierCombo(
        CGEventFlags.maskAlternate.rawValue | CGEventFlags.maskControl.rawValue)

    /// Offered in the menu, in the order shown.
    static let choices: [ModifierCombo] = [
        .none, .command, .option, .control,
        .commandOption, .commandControl, .commandShift, .optionControl,
    ]
}

/// Every user-visible preference, persisted in UserDefaults.
final class GestureSettings {
    static let shared = GestureSettings()
    /// Keys are prefixed with `gestures.` because every module shares the
    /// SuperApp defaults domain. `LegacyImport` maps EdgeSlide's unprefixed
    /// keys onto these on first launch.
    private let defaults = UserDefaults.standard

    private init() {
        defaults.register(defaults: [
            Key.enabled: true,
            Key.primaryModifier: Int(ModifierCombo.command.raw),
            Key.secondaryModifier: Int(ModifierCombo.commandOption.raw),
            Key.secondaryEnabled: true,
            Key.swapSides: false,
            Key.edgeWidth: 0.08,
            Key.ticksPerSwipe: 16,
            Key.fineControl: false,
            Key.bottomOnly: false,
            Key.ignoreWhileTyping: true,
            Key.freezeCursor: true,
            Key.haptics: false,
            Key.invertDirection: false,
            Key.backendMode: BackendMode.auto.rawValue,
            Key.keyboardAutoDisabled: false,
            Key.probeResults: [String: Bool](),
            Key.probeOSBuild: "",
            Key.middleClick: false,
        ])
    }

    enum Key {
        static let enabled = "gestures.enabled"
        static let primaryModifier = "gestures.primaryModifier"
        static let secondaryModifier = "gestures.secondaryModifier"
        static let secondaryEnabled = "gestures.secondaryEnabled"
        static let swapSides = "gestures.swapSides"
        static let edgeWidth = "gestures.edgeWidth"
        static let ticksPerSwipe = "gestures.ticksPerSwipe"
        static let fineControl = "gestures.fineControl"
        static let bottomOnly = "gestures.bottomOnly"
        static let ignoreWhileTyping = "gestures.ignoreWhileTyping"
        static let freezeCursor = "gestures.freezeCursor"
        static let haptics = "gestures.haptics"
        static let invertDirection = "gestures.invertDirection"
        static let backendMode = "gestures.backendMode"
        static let keyboardAutoDisabled = "gestures.keyboardAutoDisabled"
        static let probeResults = "gestures.probeResults"
        static let probeOSBuild = "gestures.probeOSBuild"
        static let middleClick = "gestures.middleClick"

        /// Every key, for carrying EdgeSlide's settings over.
        static let all = [
            enabled, primaryModifier, secondaryModifier, secondaryEnabled, swapSides, edgeWidth,
            ticksPerSwipe, fineControl, bottomOnly, ignoreWhileTyping, freezeCursor, haptics,
            invertDirection, backendMode, keyboardAutoDisabled, probeResults, probeOSBuild, middleClick,
        ]
    }

    var enabled: Bool {
        get { defaults.bool(forKey: Key.enabled) }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }
    /// Held for volume (one edge) and display brightness (the other).
    var primaryModifier: ModifierCombo {
        get { ModifierCombo(UInt64(defaults.integer(forKey: Key.primaryModifier))) }
        set { defaults.set(Int(newValue.raw), forKey: Key.primaryModifier) }
    }
    /// Held for keyboard backlight, on either edge.
    var secondaryModifier: ModifierCombo {
        get { ModifierCombo(UInt64(defaults.integer(forKey: Key.secondaryModifier))) }
        set { defaults.set(Int(newValue.raw), forKey: Key.secondaryModifier) }
    }
    var secondaryEnabled: Bool {
        get { defaults.bool(forKey: Key.secondaryEnabled) }
        set { defaults.set(newValue, forKey: Key.secondaryEnabled) }
    }
    var swapSides: Bool {
        get { defaults.bool(forKey: Key.swapSides) }
        set { defaults.set(newValue, forKey: Key.swapSides) }
    }
    /// Fraction of trackpad width that counts as an edge.
    var edgeWidth: Double {
        get { defaults.double(forKey: Key.edgeWidth) }
        set { defaults.set(newValue, forKey: Key.edgeWidth) }
    }
    /// Steps emitted by a slide across the full height of the trackpad.
    var ticksPerSwipe: Int {
        get { defaults.integer(forKey: Key.ticksPerSwipe) }
        set { defaults.set(newValue, forKey: Key.ticksPerSwipe) }
    }
    var fineControl: Bool {
        get { defaults.bool(forKey: Key.fineControl) }
        set { defaults.set(newValue, forKey: Key.fineControl) }
    }
    var bottomOnly: Bool {
        get { defaults.bool(forKey: Key.bottomOnly) }
        set { defaults.set(newValue, forKey: Key.bottomOnly) }
    }
    var ignoreWhileTyping: Bool {
        get { defaults.bool(forKey: Key.ignoreWhileTyping) }
        set { defaults.set(newValue, forKey: Key.ignoreWhileTyping) }
    }
    var freezeCursor: Bool {
        get { defaults.bool(forKey: Key.freezeCursor) }
        set { defaults.set(newValue, forKey: Key.freezeCursor) }
    }
    var haptics: Bool {
        get { defaults.bool(forKey: Key.haptics) }
        set { defaults.set(newValue, forKey: Key.haptics) }
    }
    var invertDirection: Bool {
        get { defaults.bool(forKey: Key.invertDirection) }
        set { defaults.set(newValue, forKey: Key.invertDirection) }
    }
    /// Cached per-control media-key probe results, and the OS build they were
    /// measured on. A macOS update invalidates them.
    var cachedProbeResults: [String: Bool] {
        get { defaults.dictionary(forKey: Key.probeResults) as? [String: Bool] ?? [:] }
        set { defaults.set(newValue, forKey: Key.probeResults) }
    }
    var probeOSBuild: String {
        get { defaults.string(forKey: Key.probeOSBuild) ?? "" }
        set { defaults.set(newValue, forKey: Key.probeOSBuild) }
    }

    /// Which backend applies the change. `.auto` probes each control once.
    /// Whether SuperApp has switched the keyboard off auto-brightness.
    var keyboardAutoBrightnessDisabled: Bool {
        get { defaults.bool(forKey: Key.keyboardAutoDisabled) }
        set { defaults.set(newValue, forKey: Key.keyboardAutoDisabled) }
    }


    var backendMode: BackendMode {
        get { BackendMode(rawValue: defaults.string(forKey: Key.backendMode) ?? "") ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: Key.backendMode) }
    }
    var middleClick: Bool {
        get { defaults.bool(forKey: Key.middleClick) }
        set { defaults.set(newValue, forKey: Key.middleClick) }
    }

    /// Resolves a held modifier combination plus a trackpad edge into an action.
    func action(forModifiers mods: ModifierCombo, edge: Edge) -> SlideAction {
        if secondaryEnabled, mods == secondaryModifier { return .keyboardBrightness }
        guard mods == primaryModifier else { return .none }
        let volumeEdge: Edge = swapSides ? .left : .right
        return edge == volumeEdge ? .volume : .displayBrightness
    }

    /// Effective step count, accounting for quarter-step fine control.
    var effectiveTicks: Int { fineControl ? ticksPerSwipe * 4 : ticksPerSwipe }
}
