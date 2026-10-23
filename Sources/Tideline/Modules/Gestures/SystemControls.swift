import AppKit
import CoreAudio

/// Applies one step of change to volume / display brightness / keyboard
/// backlight.
///
/// Two backends:
///
/// * **Media keys** synthesise the same events the physical F-keys send, so
///   macOS draws its own HUD and handles per-device quirks. With fine control
///   the events carry ⇧⌥, which macOS interprets as quarter steps.
/// * **Direct** talks to CoreAudio, DisplayServices and CoreBrightness, and
///   draws our own HUD.
///
/// Which one works is a property of the machine, not something to assume:
/// on Apple Silicon volume and brightness are gated separately. `.auto`
/// measures each control once — nudge it with a media key, see whether the
/// system noticed, put it back — and caches the answer per macOS build.
enum SystemControls {

    enum Direction { case up, down }

    /// Per-control probe results. Absent = not measured yet.
    private(set) static var mediaKeyResults: [SlideAction: Bool] = [:]

    // NX_KEYTYPE_* constants from IOKit/hidsystem/ev_keymap.h.
    private static let keySoundUp: Int32 = 0
    private static let keySoundDown: Int32 = 1
    private static let keyBrightnessUp: Int32 = 2
    private static let keyBrightnessDown: Int32 = 3
    private static let keyIlluminationUp: Int32 = 21
    private static let keyIlluminationDown: Int32 = 22

    /// The keyboard backlight always takes the direct path: macOS drives it
    /// from the ambient light sensor, which overrides whatever either backend
    /// sets until auto-brightness is switched off.
    static func backend(for action: SlideAction) -> BackendMode {
        switch GestureSettings.shared.backendMode {
        case .mediaKeys: return .mediaKeys
        case .direct: return .direct
        case .auto:
            if action == .keyboardBrightness { return .direct }
            return mediaKeyResults[action] == true ? .mediaKeys : .direct
        }
    }

    static func apply(_ action: SlideAction, _ direction: Direction, fine: Bool) {
        guard action != .none else { return }
        switch backend(for: action) {
        case .direct: applyDirect(action, direction, fine: fine)
        case .mediaKeys, .auto: applyMediaKey(action, direction, fine: fine)
        }
    }

    // MARK: - Probe

    private static var osBuild: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// Reuses cached results when they were measured on this macOS build, so
    /// the brief probe flicker happens once per update rather than per launch.
    static func probeMediaKeysIfNeeded(completion: (() -> Void)? = nil) {
        let settings = GestureSettings.shared
        let cached = settings.cachedProbeResults
        if settings.probeOSBuild == osBuild, !cached.isEmpty {
            for (key, value) in cached {
                if let action = SlideAction(rawValue: key) { mediaKeyResults[action] = value }
            }
            completion?()
            return
        }
        probeMediaKeys(completion: completion)
    }

    static func probeMediaKeys(completion: (() -> Void)? = nil) {
        guard AXIsProcessTrusted() else {
            mediaKeyResults = [.volume: false, .displayBrightness: false]
            completion?()
            return
        }
        probe(action: .volume, read: { Audio.volume() }, restore: { Audio.setVolume($0) },
              up: keySoundUp, down: keySoundDown) {
            probe(action: .displayBrightness, read: { Display.brightness() },
                  restore: { Display.setBrightness($0) },
                  up: keyBrightnessUp, down: keyBrightnessDown) {
                var cache: [String: Bool] = [:]
                for (action, worked) in mediaKeyResults { cache[action.rawValue] = worked }
                GestureSettings.shared.cachedProbeResults = cache
                GestureSettings.shared.probeOSBuild = osBuild
                completion?()
            }
        }
    }

    private static func probe(action: SlideAction, read: @escaping () -> Float?,
                              restore: @escaping (Float) -> Void,
                              up: Int32, down: Int32, next: @escaping () -> Void) {
        guard let before = read() else {
            mediaKeyResults[action] = false
            return next()
        }
        // Step away from whichever end of the range the control is sitting at,
        // so one already at its limit is not mistaken for a dead backend.
        post(key: before < 0.05 ? up : down, fine: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            let after = read() ?? before
            let moved = abs(after - before) > 0.005
            mediaKeyResults[action] = moved
            if moved { restore(before) }
            next()
        }
    }

    // MARK: - Media key backend

    private static func applyMediaKey(_ action: SlideAction, _ direction: Direction, fine: Bool) {
        let key: Int32
        switch (action, direction) {
        case (.volume, .up): key = keySoundUp
        case (.volume, .down): key = keySoundDown
        case (.displayBrightness, .up): key = keyBrightnessUp
        case (.displayBrightness, .down): key = keyBrightnessDown
        case (.keyboardBrightness, .up): key = keyIlluminationUp
        case (.keyboardBrightness, .down): key = keyIlluminationDown
        case (.none, _): return
        }
        post(key: key, fine: fine)
    }

    /// Sends the key-down/key-up pair as an NSSystemDefined event with
    /// subtype 8 (NX_SUBTYPE_AUX_CONTROL_BUTTONS).
    private static func post(key: Int32, fine: Bool) {
        // ⇧⌥ on a media key is the system shortcut for quarter increments.
        let flags: NSEvent.ModifierFlags = fine ? [.shift, .option] : []
        for state in [0x0A, 0x0B] {  // NX_KEYDOWN, NX_KEYUP
            let data1 = Int((key << 16)) | (state << 8)
            guard let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil,
                subtype: 8, data1: data1, data2: -1),
                let cgEvent = event.cgEvent
            else { return }
            cgEvent.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Direct backend

    private static func applyDirect(_ action: SlideAction, _ direction: Direction, fine: Bool) {
        let step = Float(fine ? 1.0 / 64.0 : 1.0 / 16.0) * (direction == .up ? 1 : -1)
        switch action {
        case .volume:
            guard let current = Audio.volume() else { return }
            let level = clamp(current + step)
            Audio.setVolume(level)
            Audio.setMuted(level <= 0.001)
            HUD.shared.show(action: action, level: level)
        case .displayBrightness:
            guard let current = Display.brightness() else { return }
            let level = clamp(current + step)
            Display.setBrightness(level)
            HUD.shared.show(action: action, level: level)
        case .keyboardBrightness:
            KeyboardBacklight.takeManualControl()
            guard let current = KeyboardBacklight.brightness() else { return }
            let level = clamp(current + step)
            KeyboardBacklight.setBrightness(level)
            HUD.shared.show(action: action, level: level)
        case .none:
            break
        }
    }

    private static func clamp(_ value: Float) -> Float { min(max(value, 0), 1) }

    /// Current 0...1 level, for diagnostics and the probe.
    static func level(of action: SlideAction) -> Float? {
        switch action {
        case .volume: return Audio.volume()
        case .displayBrightness: return Display.brightness()
        case .keyboardBrightness: return KeyboardBacklight.brightness()
        case .none: return nil
        }
    }
}

// MARK: - CoreAudio

private enum Audio {
    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    /// Element 0 is the main volume; some devices only expose per-channel
    /// controls, so fall back to channel 1.
    private static func volumeAddress(_ device: AudioDeviceID) -> AudioObjectPropertyAddress? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: AudioObjectPropertyElement(element))
            if AudioObjectHasProperty(device, &address) { return address }
        }
        return nil
    }

    static func volume() -> Float? {
        guard let device = defaultOutputDevice(), var address = volumeAddress(device) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func setVolume(_ value: Float) {
        guard let device = defaultOutputDevice(), var address = volumeAddress(device) else { return }
        var newValue = Float32(value)
        AudioObjectSetPropertyData(
            device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &newValue)
    }

    static func setMuted(_ muted: Bool) {
        guard let device = defaultOutputDevice() else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(
            device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

// MARK: - DisplayServices (private)

private enum Display {
    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static let get: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)? =
        sym("DisplayServicesGetBrightness")
    private static let set: (@convention(c) (CGDirectDisplayID, Float) -> Int32)? =
        sym("DisplayServicesSetBrightness")

    private static func sym<T>(_ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    /// The display the pointer is on, so an external monitor that supports
    /// software brightness is adjusted when you are working on it.
    private static func activeDisplay() -> CGDirectDisplayID {
        let point = NSEvent.mouseLocation
        for screen in NSScreen.screens where screen.frame.contains(point) {
            if let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return CGDirectDisplayID(number.uint32Value)
            }
        }
        return CGMainDisplayID()
    }

    static func brightness() -> Float? {
        guard let get else { return nil }
        var value: Float = 0
        return get(activeDisplay(), &value) == 0 ? value : nil
    }

    static func setBrightness(_ value: Float) {
        _ = set?(activeDisplay(), value)
    }
}

// MARK: - CoreBrightness (private)

/// Subset of the private `KeyboardBrightnessClient` interface. Signatures were
/// read off the ObjC runtime: `setBrightness:forKeyboard:` encodes as
/// `B28@0:8f16Q20`, i.e. BOOL(float, unsigned long long).
@objc private protocol KeyboardBrightnessClient {
    func brightnessForKeyboard(_ keyboard: UInt64) -> Float
    func setBrightness(_ brightness: Float, forKeyboard keyboard: UInt64) -> Bool
    func isAutoBrightnessEnabledForKeyboard(_ keyboard: UInt64) -> Bool
    func enableAutoBrightness(_ enabled: Bool, forKeyboard keyboard: UInt64) -> Bool
    @objc(copyKeyboardBacklightIDs) func copyKeyboardBacklightIDs() -> NSArray?
}

enum KeyboardBacklight {
    private static let client: KeyboardBrightnessClient? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let instance = cls.init()
        guard instance.responds(to: NSSelectorFromString("setBrightness:forKeyboard:")) else { return nil }
        return unsafeBitCast(instance, to: KeyboardBrightnessClient.self)
    }()

    /// Ask the framework for the ID: it is a large opaque number, not 1.
    private static let keyboardID: UInt64 = {
        if let ids = client?.copyKeyboardBacklightIDs() as? [NSNumber], let first = ids.first {
            return first.uint64Value
        }
        return 1
    }()

    static var isAvailable: Bool { client != nil }

    static var autoBrightnessEnabled: Bool {
        client?.isAutoBrightnessEnabledForKeyboard(keyboardID) ?? false
    }

    /// Turns off ambient control the first time a keyboard-backlight gesture is
    /// used, so a level we set actually sticks. Reversible from the menu.
    static func takeManualControl() {
        guard let client, !GestureSettings.shared.keyboardAutoBrightnessDisabled else { return }
        guard client.isAutoBrightnessEnabledForKeyboard(keyboardID) else { return }
        _ = client.enableAutoBrightness(false, forKeyboard: keyboardID)
        GestureSettings.shared.keyboardAutoBrightnessDisabled = true
    }

    /// Hands the backlight back to the ambient light sensor.
    static func restoreAutoBrightness() {
        guard let client else { return }
        _ = client.enableAutoBrightness(true, forKeyboard: keyboardID)
        GestureSettings.shared.keyboardAutoBrightnessDisabled = false
    }

    static func brightness() -> Float? {
        guard let client else { return nil }
        return client.brightnessForKeyboard(keyboardID)
    }

    static func setBrightness(_ value: Float) {
        _ = client?.setBrightness(value, forKeyboard: keyboardID)
    }
}
