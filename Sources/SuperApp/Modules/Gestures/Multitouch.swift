import Foundation
import CMultitouch

/// Thin wrapper around the private MultitouchSupport framework.
///
/// Everything is resolved with `dlsym`, so a missing or renamed symbol on a
/// future macOS degrades to "no trackpad found" instead of a launch crash.
final class MultitouchReader {

    typealias DeviceRef = UnsafeMutableRawPointer
    typealias ContactCallback = @convention(c)
        (UnsafeMutableRawPointer?, UnsafeMutablePointer<MTTouch>?, Int32, Double, Int32) -> Int32

    /// Called on the multitouch thread for every contact frame.
    var onFrame: (([MTTouch]) -> Void)?

    private let handle: UnsafeMutableRawPointer?

    /// Strong references to the attached devices.
    ///
    /// `MTDeviceCreateList` returns a +1 array whose elements are CF objects it
    /// does not otherwise keep alive. Holding only raw pointers lets them be
    /// deallocated the moment the array goes out of scope, and the next
    /// `MTDeviceStop` then trips `__CFCheckCFInfoPACSignature` and kills the
    /// process. Keeping the objects themselves is what pins them.
    private var deviceObjects: [AnyObject] = []

    /// Hardware IDs of the attached devices, for hotplug detection. Pointer
    /// identity is useless here: each `MTDeviceCreateList` call returns fresh
    /// wrappers, so comparing pointers reports a change every single time.
    private var deviceIDs: Set<UInt64> = []

    // Resolved symbols.
    private let createList: (@convention(c) () -> Unmanaged<CFArray>?)?
    private let register: (@convention(c) (DeviceRef, ContactCallback) -> Void)?
    private let unregister: (@convention(c) (DeviceRef, ContactCallback) -> Void)?
    private let start: (@convention(c) (DeviceRef, Int32) -> Void)?
    private let stop: (@convention(c) (DeviceRef) -> Void)?
    private let isRunning: (@convention(c) (DeviceRef) -> DarwinBoolean)?
    private let getDeviceID:
        (@convention(c) (DeviceRef, UnsafeMutablePointer<UInt64>) -> Int32)?
    private let surfaceDimensions:
        (@convention(c) (DeviceRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Void)?

    /// The multitouch callback is a bare C function pointer with no context
    /// argument, so the live reader has to be reachable from a global.
    fileprivate static weak var active: MultitouchReader?

    init() {
        // Resolve against a local handle: the helper must not touch `self`
        // while the stored properties are still uninitialised.
        let library = dlopen(
            "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
            RTLD_LAZY)

        func sym<T>(_ name: String, as type: T.Type) -> T? {
            guard let library, let pointer = dlsym(library, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }

        createList = sym("MTDeviceCreateList", as: (@convention(c) () -> Unmanaged<CFArray>?).self)
        register = sym("MTRegisterContactFrameCallback",
                       as: (@convention(c) (DeviceRef, ContactCallback) -> Void).self)
        unregister = sym("MTUnregisterContactFrameCallback",
                         as: (@convention(c) (DeviceRef, ContactCallback) -> Void).self)
        start = sym("MTDeviceStart", as: (@convention(c) (DeviceRef, Int32) -> Void).self)
        stop = sym("MTDeviceStop", as: (@convention(c) (DeviceRef) -> Void).self)
        isRunning = sym("MTDeviceIsRunning", as: (@convention(c) (DeviceRef) -> DarwinBoolean).self)
        getDeviceID = sym(
            "MTDeviceGetDeviceID",
            as: (@convention(c) (DeviceRef, UnsafeMutablePointer<UInt64>) -> Int32).self)
        surfaceDimensions = sym(
            "MTDeviceGetSensorSurfaceDimensions",
            as: (@convention(c) (DeviceRef, UnsafeMutablePointer<Int32>,
                                 UnsafeMutablePointer<Int32>) -> Void).self)
        handle = library
    }

    var isAvailable: Bool { handle != nil && createList != nil && register != nil }

    var deviceCount: Int { deviceObjects.count }

    /// True when every attached device is still streaming. Used by the probe
    /// and the health check.
    var isStreaming: Bool {
        guard !deviceObjects.isEmpty else { return false }
        guard let isRunning else { return true }
        return deviceObjects.allSatisfy { isRunning(pointer(to: $0)).boolValue }
    }

    // MARK: - Lifecycle

    /// Attaches to every trackpad currently present. Safe to call repeatedly;
    /// it detaches first, so it doubles as the wake-from-sleep recovery path.
    func startTracking() {
        stopTracking()
        guard let createList, let register, let start,
              let list = createList()?.takeRetainedValue() as? [AnyObject]
        else { return }
        MultitouchReader.active = self

        for object in list {
            let device = pointer(to: object)
            guard isTrackpad(device) else { continue }
            register(device, multitouchFrameCallback)
            start(device, 0)
            // Retain the object, not just its address.
            deviceObjects.append(object)
            if let id = deviceID(of: device) { deviceIDs.insert(id) }
        }
    }

    func stopTracking() {
        for object in deviceObjects {
            let device = pointer(to: object)
            unregister?(device, multitouchFrameCallback)
            stop?(device)
        }
        deviceObjects.removeAll()
        deviceIDs.removeAll()
    }

    /// Re-attaches only when a trackpad was connected or removed, or when a
    /// device stopped streaming — never on a healthy, unchanged set.
    func syncDevicesIfNeeded() {
        guard let createList else { return }
        guard let list = createList()?.takeRetainedValue() as? [AnyObject] else { return }

        var present: Set<UInt64> = []
        for object in list {
            let device = pointer(to: object)
            guard isTrackpad(device), let id = deviceID(of: device) else { continue }
            present.insert(id)
        }
        if present != deviceIDs || !isStreaming { startTracking() }
    }

    // MARK: - Device helpers

    private func pointer(to object: AnyObject) -> DeviceRef {
        Unmanaged.passUnretained(object).toOpaque()
    }

    private func deviceID(of device: DeviceRef) -> UInt64? {
        guard let getDeviceID else { return nil }
        var id: UInt64 = 0
        return getDeviceID(device, &id) == 0 ? id : nil
    }

    /// Filters out the Touch Bar, Magic Mouse and other multitouch surfaces by
    /// shape: a trackpad is wider than it is tall and at least 60 x 40 mm.
    /// Dimensions come back in hundredths of a millimetre.
    private func isTrackpad(_ device: DeviceRef) -> Bool {
        guard let surfaceDimensions else { return true }
        var width: Int32 = 0, height: Int32 = 0
        surfaceDimensions(device, &width, &height)
        guard width > 0, height > 0 else { return true }
        return width > height && width >= 6000 && height >= 4000
    }
}

/// Free function so its address is stable across `register`/`unregister` pairs.
private let multitouchFrameCallback: MultitouchReader.ContactCallback = {
    _, touches, count, _, _ in
    guard let reader = MultitouchReader.active, let touches, count >= 0 else { return 0 }
    reader.onFrame?(Array(UnsafeBufferPointer(start: touches, count: Int(count))))
    return 0
}
