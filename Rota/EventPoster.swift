import AppKit
import CoreGraphics

/// Counts only commands Rota dispatches, never general typing. Collection is
/// disabled until this Mac's Screen Time consent enables the listener.
enum RotaActionUsage {
    static var enabled = false
    private static var depth: Int {
        get { Thread.current.threadDictionary["rota.usage.dispatchDepth"] as? Int ?? 0 }
        set { Thread.current.threadDictionary["rota.usage.dispatchDepth"] = newValue }
    }
    static func record(_ action: BindingAction) {
        guard enabled, depth == 0, action.isValid else { return }
        NotificationCenter.default.post(name: .init("local.rota.action.invoked"), object: action)
    }
    static func begin(_ action: BindingAction) { record(action); depth += 1 }
    static func end() { depth = max(0, depth - 1) }
}

protocol GestureEventPosting: AnyObject {
    var dragging: Bool { get }
    func performTap(_ action: TapAction, shortcut: RecordedShortcut?)
    func performMacro(_ macro: NamedHotkey)
    func click(button: CGMouseButton, count: Int)
    func move(dx: Double, dy: Double)
    func scroll(dx: Double, dy: Double, momentum: Bool)
    func beginDrag()
    func endDrag()
}

extension GestureEventPosting {
    func performMacro(_ macro: NamedHotkey) {
        guard macro.isValid, macro.resolvedSequence.allSatisfy({ $0.kind == .keystroke }) else { return }
        for step in macro.resolvedSequence { performTap(.shortcut, shortcut: step.shortcut) }
    }
    func click(count: Int) { click(button: .left, count: count) }
    func scroll(dx: Double, dy: Double) { scroll(dx: dx, dy: dy, momentum: false) }
}

final class EventPoster: GestureEventPosting {
    // Quartz does not infer a multi-click from separately posted single clicks.
    // Keep the count across ordinary taps, without delaying the first click.
    struct ClickSequence {
        private var previous: (position: CGPoint, time: TimeInterval, button: CGMouseButton,
                               target: pid_t?, flags: CGEventFlags, count: Int)?

        mutating func reset() { previous = nil }

        mutating func events(position: CGPoint, button: CGMouseButton = .left, count: Int = 1,
                             at time: TimeInterval, interval: TimeInterval,
                             target: pid_t? = nil, flags: CGEventFlags = []) -> [CGEvent] {
            let requested = max(1, min(3, count))
            let modifiers = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            var first = 1
            if requested == 1, let previous, previous.button == button,
               previous.target == target, previous.flags == modifiers,
               time >= previous.time, time - previous.time <= interval,
               hypot(position.x - previous.position.x, position.y - previous.position.y) <= 4,
               previous.count < 3 {
                first = previous.count + 1
            }
            previous = (position, time, button, target, modifiers, first + requested - 1)
            return EventPoster.clickEvents(position: position, button: button, count: requested, startingAt: first)
        }
    }

    private var clickSequence = ClickSequence()
    private let source = CGEventSource(stateID: .hidSystemState)
    private(set) var dragging = false
    // CGEvent scrolling takes integral deltas. Keep the fractional remainder
    // so low-speed kinetic scrolling does not disappear between timer ticks.
    private var scrollRemainder = CGVector.zero
    // Cursor events have the same practical pixel granularity. Accumulating
    // sub-pixel fine movements lets a low Fine speed remain responsive.
    private var cursorRemainder = CGVector.zero

    static func tapKeyEvents(_ action: TapAction) -> [CGEvent] {
        guard action == .optionF19 || action == .enter else { return [] }
        return shortcutEvents(RecordedShortcut(keyCode: action == .optionF19 ? 80 : 36,
            modifiers: action == .optionF19 ? CGEventFlags.maskAlternate.rawValue : 0,
            keyLabel: action.title))
    }

    /// `heldFlags` are modifiers already down on the keyboard; they are never
    /// pressed or released here. With `exact`, the key itself carries only the
    /// shortcut's own modifiers, so a macro started by Ctrl+Opt+1 still sends
    /// Cmd+K rather than Ctrl+Opt+Cmd+K while those keys are down.
    static func shortcutEvents(_ shortcut: RecordedShortcut, heldFlags: CGEventFlags = [], exact: Bool = false) -> [CGEvent] {
        guard shortcut.isPhysicalShortcut else { return [] }
        let allowed: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let requested = CGEventFlags(rawValue: shortcut.modifiers).intersection(allowed)
        let modifiers: [(CGKeyCode, CGEventFlags)] = [(59, .maskControl), (58, .maskAlternate), (56, .maskShift), (55, .maskCommand)]
        let pressed = modifiers.filter { requested.contains($0.1) && !heldFlags.contains($0.1) }
        let eventSource = CGEventSource(stateID: .privateState)
        var flags = heldFlags.intersection(allowed)
        var events: [CGEvent] = []
        func append(_ key: CGKeyCode, down: Bool, modifier: Bool = false) -> Bool {
            guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: key, keyDown: down) else { return false }
            if modifier { event.type = .flagsChanged }
            event.flags = exact && !modifier ? requested : flags
            events.append(event)
            return true
        }
        for (key, flag) in pressed {
            flags.insert(flag)
            guard append(key, down: true, modifier: true) else { return [] }
        }
        guard append(shortcut.keyCode, down: true), append(shortcut.keyCode, down: false) else { return [] }
        for (key, flag) in pressed.reversed() {
            flags.remove(flag)
            guard append(key, down: false, modifier: true) else { return [] }
        }
        return events
    }

    /// Keyboard events that type `text` as unicode strings, one key down/up
    /// pair per character with no modifier flags, so the receiving app sees
    /// ordinary typing regardless of keyboard layout. Each newline becomes a
    /// Return keystroke. Returns nothing for text a macro step would reject.
    static func textEvents(_ text: String) -> [CGEvent] {
        guard MacroStep.isValidText(text) else { return [] }
        let eventSource = CGEventSource(stateID: .privateState)
        var events: [CGEvent] = []
        for character in text {
            if character == "\n" {
                let newline = shortcutEvents(RecordedShortcut(keyCode: 36, modifiers: 0, keyLabel: "Return"))
                guard !newline.isEmpty else { return [] }
                events += newline
                continue
            }
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down) else { return [] }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                events.append(event)
            }
        }
        return events
    }

    private func postShortcut(_ shortcut: RecordedShortcut) {
        guard shortcut.isPhysicalShortcut else { return }
        postSequence([.key(shortcut)], delay: 0, exactModifiers: false)
    }

    func performMacro(_ macro: NamedHotkey) {
        guard !dragging, macro.isValid else { return }
        RotaActionUsage.record(.macro(macro))
        clickSequence.reset()
        postSequence(macro.resolvedSequence, delay: Double(macro.resolvedDelay) / 1000, scope: macro.scope)
    }

    private func postSequence(_ steps: [MacroStep], delay: TimeInterval, scope: MacroScope? = nil, exactModifiers: Bool = true) {
        let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // HUD tiles and hotkeys already run on the main thread: start playback
        // now rather than one run-loop turn later. Gesture threads hop over.
        if Thread.isMainThread {
            MainActor.assumeIsolated { MacroPlayback.shared.enqueue(steps, delay: delay, target: targetPID, scope: scope, exactModifiers: exactModifiers) }
        } else {
            DispatchQueue.main.async {
                MacroPlayback.shared.enqueue(steps, delay: delay, target: targetPID, scope: scope, exactModifiers: exactModifiers)
            }
        }
    }

    func performTap(_ action: TapAction, shortcut: RecordedShortcut? = nil) {
        guard !dragging else { return }
        if action == .shortcut, let shortcut, shortcut.isPhysicalShortcut { RotaActionUsage.record(.from(shortcut: shortcut)) }
        else if action != .none && action != .shortcut { RotaActionUsage.record(.tap(action)) }
        if ![TapAction.leftClick, .doubleLeftClick, .tripleLeftClick, .rightClick].contains(action) {
            clickSequence.reset()
        }
        switch action {
        case .leftClick: click()
        case .doubleLeftClick: click(button: .left, count: 2)
        case .tripleLeftClick: click(button: .left, count: 3)
        case .rightClick: click(button: .right)
        case .none: break
        case .appExplorer, .windowManager: break // Handled by GestureEngine's local action coordinator.
        case .shortcut:
            if let shortcut { postShortcut(shortcut) }
        case .optionF19, .enter:
            postShortcut(RecordedShortcut(keyCode: action == .optionF19 ? 80 : 36,
                modifiers: action == .optionF19 ? CGEventFlags.maskAlternate.rawValue : 0,
                keyLabel: action.title))
        }
    }

    func move(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return }
        let accumulatedX = dx + cursorRemainder.dx
        let accumulatedY = dy + cursorRemainder.dy
        let emittedX = accumulatedX.rounded(.towardZero)
        let emittedY = accumulatedY.rounded(.towardZero)
        cursorRemainder = CGVector(dx: accumulatedX - emittedX, dy: accumulatedY - emittedY)
        guard emittedX != 0 || emittedY != 0 else { return }
        let quartzCurrent = quartzMouseLocation()
        let target = constrained(CGPoint(x: quartzCurrent.x + emittedX, y: quartzCurrent.y + emittedY))
        let type: CGEventType = (dragging || CGEventSource.buttonState(.combinedSessionState, button: .left)) ? .leftMouseDragged : .mouseMoved
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func click(button: CGMouseButton = .left, count: Int = 1) {
        guard !dragging else { return }
        let position = quartzMouseLocation()
        clickSequence.events(position: position, button: button, count: count,
            at: ProcessInfo.processInfo.systemUptime, interval: NSEvent.doubleClickInterval,
            target: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            flags: CGEventSource.flagsState(.combinedSessionState))
            .forEach { $0.post(tap: .cghidEventTap) }
    }

    static func clickEvents(position: CGPoint, button: CGMouseButton = .left, count: Int, startingAt: Int = 1) -> [CGEvent] {
        var events: [CGEvent] = []
        let down: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
        let up: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
        let first = max(1, min(3, startingAt))
        for click in first..<(first + max(1, min(3, count))) {
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: position, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
                if let event { events.append(event) }
            }
        }
        return events
    }

    func beginDrag() {
        guard !dragging else { return }
        clickSequence.reset()
        dragging = true
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: quartzMouseLocation(), mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: quartzMouseLocation(), mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    func scroll(dx: Double, dy: Double, momentum: Bool = false) {
        guard dx.isFinite, dy.isFinite else { return }
        if dx != 0 || dy != 0 { clickSequence.reset() }
        let accumulatedX = dx + scrollRemainder.dx
        let accumulatedY = dy + scrollRemainder.dy
        let emittedX = accumulatedX.rounded(.towardZero)
        let emittedY = accumulatedY.rounded(.towardZero)
        scrollRemainder = CGVector(dx: accumulatedX - emittedX, dy: accumulatedY - emittedY)
        let sx = Int32(max(Double(Int32.min), min(Double(Int32.max), emittedX)))
        let sy = Int32(max(Double(Int32.min), min(Double(Int32.max), emittedY)))
        guard sx != 0 || sy != 0 else { return }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: sy, wheel2: sx, wheel3: 0) else { return }
        // These are deliberately ordinary continuous scroll events. Synthetic
        // momentum-phase events are ignored by a number of macOS apps; the
        // timer itself provides the inertial motion.
        _ = momentum
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.post(tap: .cghidEventTap)
    }

    private func quartzMouseLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private func constrained(_ point: CGPoint) -> CGPoint {
        for screen in NSScreen.screens {
            let frame = Self.quartzFrame(screen.frame)
            if frame.contains(point) { return point }
        }
        return NSScreen.screens
            .map { Self.quartzFrame($0.frame) }
            .map { frame in CGPoint(x: max(frame.minX, min(frame.maxX - 1, point.x)), y: max(frame.minY, min(frame.maxY - 1, point.y))) }
            .min(by: { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }) ?? point
    }

    private static var desktopHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    private static func quartzFrame(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: desktopHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}
