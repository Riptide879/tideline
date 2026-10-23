import AppKit
import Carbon.HIToolbox

/// System-wide hotkey via Carbon's `RegisterEventHotKey`.
///
/// Deliberately not an `NSEvent` global monitor: those require Accessibility
/// permission, whereas Carbon hotkeys need no TCC grant at all.
final class HotKeyManager {
    private static let signature: OSType = 0x474C_4D50 // 'GLMP'

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var action: (() -> Void)?
    /// Each manager owns one hotkey; the id tells their presses apart, since
    /// every handler sees every hotkey registered with this signature.
    private let hotKeyID: UInt32

    init(id: UInt32 = 1) {
        hotKeyID = id
        installEventHandler()
    }

    deinit {
        unregister()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    private func installEventHandler() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var id = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id
                )
                guard status == noErr, id.signature == HotKeyManager.signature else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                // Another manager's hotkey: let its own handler take it.
                guard id.id == manager.hotKeyID else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async { manager.action?() }
                return noErr
            },
            1, &spec, context, &eventHandler
        )
    }

    /// Returns false if the combo is invalid or already claimed by another app.
    @discardableResult
    func register(_ combo: KeyCombo, action: @escaping () -> Void) -> Bool {
        unregister()
        guard combo.isValid else {
            Log.hotkey.error("Refusing to register modifier-less hotkey")
            return false
        }
        self.action = action
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: HotKeyManager.signature, id: hotKeyID)
        let status = RegisterEventHotKey(
            UInt32(combo.keyCode), combo.carbonModifiers, id,
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            Log.hotkey.error("RegisterEventHotKey failed for \(combo.displayString, privacy: .public): \(status)")
            return false
        }
        hotKeyRef = ref
        Log.hotkey.info("Registered \(combo.displayString, privacy: .public)")
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}
