import AppKit
import CMultitouch

/// Turns raw contact frames into volume / brightness steps.
///
/// A gesture starts when a single finger lands inside an edge strip while the
/// configured modifier is held, and follows that finger by its identifier until
/// it lifts, leaves, or the modifier is released.
final class GestureEngine {

    private let settings = GestureSettings.shared

    // Active gesture.
    private var fingerID: Int32?
    private var action: SlideAction = .none
    private var modifiers: ModifierCombo = .none
    private var lastY: Double = 0
    private var accumulator: Double = 0
    private var cursorFrozen = false
    private var lastActivity: CFAbsoluteTime = 0

    // Counters, for the diagnostics file. They make the difference between
    // "the gesture was never seen", "it was seen but the modifier did not
    // match" and "steps were emitted but nothing moved" visible from outside.
    private var frames = 0
    private var edgeTouches = 0
    private var modifierMismatches = 0
    private var typingBlocks = 0
    private var gestures = 0
    private var ticks = 0
    private var lastEdge = "—"
    private var lastModifiers = "—"
    private var lastAction = "—"
    private var lastTickAt: CFAbsoluteTime?

    // Three-finger tap tracking.
    private var tapStart: CFAbsoluteTime?
    private var tapOrigin: (x: Double, y: Double)?
    private var tapMoved = false

    private let touchingStates: Set<Int32> = [3, 4]
    private let typingGuardSeconds = 0.4
    private let maxStepsPerFrame = 4

    /// Entry point from the multitouch thread.
    func handle(frame touches: [MTTouch]) {
        DispatchQueue.main.async { [weak self] in self?.process(touches) }
    }

    private func process(_ touches: [MTTouch]) {
        lastActivity = CFAbsoluteTimeGetCurrent()
        frames += 1
        let down = touches.filter { touchingStates.contains($0.state) }
        detectThreeFingerTap(down)

        guard settings.enabled else { return endGesture() }

        if fingerID != nil {
            continueGesture(down)
        } else {
            tryActivate(down)
        }
    }

    // MARK: - Activation

    private func tryActivate(_ down: [MTTouch]) {
        guard down.count == 1, let touch = down.first else { return }
        guard let edge = edge(forX: Double(touch.normalized.pos.x)) else { return }

        edgeTouches += 1
        let mods = ModifierCombo.current
        let resolved = settings.action(forModifiers: mods, edge: edge)
        lastEdge = edge.rawValue
        lastModifiers = mods.title
        lastAction = resolved.title
        guard resolved != .none else { return modifierMismatches += 1 }

        let y = Double(touch.normalized.pos.y)
        if settings.bottomOnly && y > 0.25 { return }
        if settings.ignoreWhileTyping && isTyping() { return typingBlocks += 1 }

        fingerID = touch.identifier
        action = resolved
        modifiers = mods
        lastY = y
        accumulator = 0
        gestures += 1
        freezeCursorIfNeeded()
    }

    private func edge(forX x: Double) -> Edge? {
        let width = settings.edgeWidth
        if x <= width { return .left }
        if x >= 1 - width { return .right }
        return nil
    }

    /// Key presses only. Holding a modifier is a flags-changed event, so it
    /// never trips this guard.
    private func isTyping() -> Bool {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            < typingGuardSeconds
    }

    // MARK: - Tracking

    private func continueGesture(_ down: [MTTouch]) {
        guard let id = fingerID,
              down.count == 1,
              let touch = down.first(where: { $0.identifier == id }),
              ModifierCombo.current == modifiers
        else { return endGesture() }

        let y = Double(touch.normalized.pos.y)
        var delta = y - lastY
        lastY = y
        if settings.invertDirection { delta = -delta }

        accumulator += delta
        let step = 1.0 / Double(max(settings.effectiveTicks, 1))
        var emitted = 0
        while abs(accumulator) >= step && emitted < maxStepsPerFrame {
            let direction: SystemControls.Direction = accumulator > 0 ? .up : .down
            accumulator -= accumulator > 0 ? step : -step
            SystemControls.apply(action, direction, fine: settings.fineControl)
            if settings.haptics {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            emitted += 1
            ticks += 1
            lastTickAt = CFAbsoluteTimeGetCurrent()
        }
        // A fast flick can outrun the cap; drop the backlog rather than
        // replaying it on later frames.
        if emitted == maxStepsPerFrame { accumulator = 0 }
    }

    func endGesture() {
        guard fingerID != nil else { return unfreezeCursor() }
        fingerID = nil
        action = .none
        accumulator = 0
        unfreezeCursor()
    }

    // MARK: - Cursor freeze

    private func freezeCursorIfNeeded() {
        guard settings.freezeCursor, !cursorFrozen else { return }
        CGAssociateMouseAndMouseCursorPosition(0)
        cursorFrozen = true
    }

    private func unfreezeCursor() {
        guard cursorFrozen else { return }
        CGAssociateMouseAndMouseCursorPosition(1)
        cursorFrozen = false
    }

    /// Safety net: never leave the pointer detached because a frame stopped
    /// arriving mid-gesture.
    func recoverCursorIfStuck() {
        if fingerID != nil, CFAbsoluteTimeGetCurrent() - lastActivity > 1 { return endGesture() }
        if cursorFrozen && fingerID == nil { unfreezeCursor() }
    }

    // MARK: - Diagnostics

    var diagnostics: [String: Any] {
        var report: [String: Any] = [
            "contactFrames": frames,
            "edgeTouches": edgeTouches,
            "blockedByModifier": modifierMismatches,
            "blockedByTyping": typingBlocks,
            "gesturesStarted": gestures,
            "stepsEmitted": ticks,
            "lastEdge": lastEdge,
            "lastModifiers": lastModifiers,
            "lastResolvedAction": lastAction,
            "gestureInProgress": fingerID != nil,
        ]
        if let lastTickAt {
            report["secondsSinceLastStep"] =
                (CFAbsoluteTimeGetCurrent() - lastTickAt).rounded()
        }
        return report
    }

    // MARK: - Three-finger middle click

    private func detectThreeFingerTap(_ down: [MTTouch]) {
        guard settings.middleClick else { tapStart = nil; return }

        if down.count == 3 {
            let centreX = down.reduce(0.0) { $0 + Double($1.normalized.pos.x) } / 3
            let centreY = down.reduce(0.0) { $0 + Double($1.normalized.pos.y) } / 3
            if tapStart == nil {
                tapStart = CFAbsoluteTimeGetCurrent()
                tapOrigin = (centreX, centreY)
                tapMoved = false
            } else if let origin = tapOrigin,
                      hypot(centreX - origin.x, centreY - origin.y) > 0.03 {
                tapMoved = true
            }
            return
        }

        if let start = tapStart, down.isEmpty {
            let quick = CFAbsoluteTimeGetCurrent() - start < 0.35
            if quick && !tapMoved { postMiddleClick() }
        }
        if down.count < 3 { tapStart = nil }
    }

    private func postMiddleClick() {
        let location = CGEvent(source: nil)?.location ?? .zero
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: location, mouseButton: .center)
            event?.post(tap: .cghidEventTap)
        }
    }
}
