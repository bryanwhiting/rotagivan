import AppKit
import CoreGraphics
import Foundation

@MainActor
final class GestureEngine {
    enum InputMode {
        case navigator
        case nativeActions
    }

    var onAppExplorer: (() -> Void)?
    var onHUDLayer: ((UUID) -> Void)?
    var onWindowManager: (() -> Void)?
    var onBindingAction: ((BindingAction) -> Void)?
    var isEditingInterface = false {
        didSet { if oldValue != isEditingInterface { reset() } }
    }
    // Temporary UI interaction, never persisted to profiles: normal pointer and
    // scroll response, immediate click taps, and no app/keyboard swipe actions.
    private var activeGestures: ProfileGestures {
        let resolved = store.activeGestures(for: inputMode == .nativeActions ? .apple : .navigator)
        guard isEditingInterface else { return resolved }
        var settings = resolved.gestures
        settings.tapToClick = true
        settings.tapMaxDuration = max(0.25, settings.tapMaxDuration)
        settings.tapMaxMovement = max(30, settings.tapMaxMovement)
        settings.keepCursorStillForTaps = true
        settings.touchAndHoldDrag = false
        return ProfileGestures(gestures: settings, oneFingerTap: .leftClick, twoFingerTap: .rightClick)
    }
    private var activeDragging: DraggingSettings {
        guard !isEditingInterface else {
            return DraggingSettings(touchAndHoldDrag: false, dragRegrip: false, dragRegripWindow: 0)
        }
        return store.navigatorDragging
    }
    private static let tapDragHoldDelay = 0.12
    private static let tapDragMovementThreshold = 4.0
    /// One-frame finger travel that marks an ID reuse or palm artefact rather
    /// than motion. A speed, not a per-report distance: a host or hub that
    /// delivers frames at 62.5 Hz sees twice the travel per frame for the
    /// same flick and must not freeze the cursor on it.
    static func cursorJumpLimit(interval: TimeInterval) -> Double {
        guard interval.isFinite else { return 400 }
        return min(1_200, max(400, 400 * 125 * interval))
    }
    // Repositioning for a drag takes longer than a quick double tap. This
    // minimum pickup window is independent of tap duration/calibration.
    private static let tapDragPickupWindow = 0.4

    private struct PendingTap {
        var profileID: UInt32
        var fingerCount: Int
        var action: TapAction
        var shortcut: RecordedShortcut?
        var date: Date
        var tapCount = 1
        var precedingSingles: [PendingTap] = []
        var configuration: ProfileGestures?
    }

    private let store: SettingsStore
    private let poster: any GestureEventPosting
    private let clock: () -> Date
    private let inputMode: InputMode
    private let nativeDoubleClickInterval: () -> TimeInterval
    private var synthesizesPointerEvents: Bool { inputMode == .navigator }
    private var syntheticDragActive: Bool { synthesizesPointerEvents && poster.dragging }
    private struct DeferredDoubleTap {
        var profileID: UInt32
        var settings: DoubleTapSwipeSettings
        var fallback: [PendingTap]
        var tripleAction: TapAction
        var tripleShortcut: RecordedShortcut?
        var configuration: ProfileGestures
        var isSingleTapSwipe = false
    }
    private var deferredDoubleTap: DeferredDoubleTap?
    private var swipeRecognizer = DoubleTapSwipeRecognizer()
    private var twoFingerNavigation = TwoFingerNavigationRecognizer()
    private var tapPairSwipe: DoubleTapSwipeSettings?
    private var tapPairConfiguration: ProfileGestures?
    private var tapPairRecognizer = TwoFingerTapSwipeRecognizer()
    private var swipeTimer: Timer?
    private var singleSwipe: DoubleTapSwipeSettings?
    private var singleSwipeConfiguration: ProfileGestures?
    private var singleSwipeTimer: Timer?
    private var singleSwipeLast = CGPoint.zero
    private var singleSwipeBlocked = false
    private var previousContacts: [UInt8: FingerContact] = [:]
    private var touchStart = Date.distantPast
    private var touchOrigin: CGPoint = .zero
    private var maximumMovement = 0.0
    private var holdingTapMotion = false
    private var touchProfileID: UInt32?
    private var lastTap = Date.distantPast
    private var lastTapProfileID: UInt32?
    private var hadTwoFingers = false
    private var scrolling = false
    private var scrollVelocity = CGVector.zero
    private var scrollSpeedFilter = CursorVelocityFilter()
    private var scrollResponseSnapshot: ScrollResponse?
    private var cursorVelocity = CGVector.zero
    private var cursorTiming = CursorTiming()
    private var cursorFilter = CursorVelocityFilter()
    private var cursorGainFilter = CursorGainFilter()
    private var cursorInterval = 1.0 / 125
    private var momentumTimer: Timer?
    private var cursorDecelerationTimer: Timer?
    private var pendingDragEnd: Timer?
    private var pendingDragEndAt: Date?
    private var pendingTapTimer: Timer?
    private var pendingTap: PendingTap?
    private var physicalButtonDown = false
    private var touchHadPhysicalButton = false
    private var nativeContactBlocked = false
    // Apple reports locations on the same 2,048-unit / 55 mm scale as Navigator.
    // A deliberate two-finger tap must be a short, stationary, close pair.
    private static let nativeUnitsPerMillimeter = 2_048.0 / 55.0
    private static let nativePairMaxSeparation = 28.0 * nativeUnitsPerMillimeter
    private static let nativeFingerMaxTravel = 1.5 * nativeUnitsPerMillimeter
    private static let nativeLandingWindow = 0.07
    private static let nativeTapDuration = 0.18
    private var nativeFirstLanding: Date?
    private var nativeTapOrigins: [UInt8: CGPoint] = [:]
    private var nativePairIDs: Set<UInt8> = []
    private var nativeTapRejected = false
    private var keyboardDrag = false
    // A tap-and-hold drag ends with its finger lift. Re-grip only applies to
    // a physical-button drag; otherwise the synthetic left button can linger.
    private var tapDragActive = false
    private var tapDragCandidate = false
    private var tapDragProfileID: UInt32?
    private var tapDragStartTimer: Timer?

    func keyboardAction(_ id: UInt32, down: Bool) {
        guard synthesizesPointerEvents else { return }
        if id == 5 {
            if down {
                cancelTapSwipe(blockUntilLift: false)
                cancelPendingTap()
                pendingDragEnd?.invalidate()
                momentumTimer?.invalidate()
                cursorDecelerationTimer?.invalidate()
                cursorDecelerationTimer = nil
                keyboardDrag = true
                poster.beginDrag()
            } else if keyboardDrag {
                keyboardDrag = false
                poster.endDrag()
            }
        } else if down && !poster.dragging {
            poster.click(count: id == 4 ? 2 : 1)
        }
    }

    init(store: SettingsStore, poster: any GestureEventPosting = EventPoster(),
         clock: @escaping () -> Date = Date.init, inputMode: InputMode = .navigator,
         nativeDoubleClickInterval: @escaping () -> TimeInterval = { NSEvent.doubleClickInterval }) {
        self.nativeDoubleClickInterval = nativeDoubleClickInterval
        self.store = store
        self.poster = poster
        self.clock = clock
        self.inputMode = inputMode
    }

    func reset() {
        twoFingerNavigation = TwoFingerNavigationRecognizer()
        clearTapPairSwipe()
        clearSingleSwipe()
        singleSwipeBlocked = false
        cancelTapSwipe(blockUntilLift: false)
        keyboardDrag = false
        tapDragActive = false
        tapDragCandidate = false
        tapDragProfileID = nil
        momentumTimer?.invalidate()
        cursorDecelerationTimer?.invalidate()
        pendingDragEnd?.invalidate()
        pendingTapTimer?.invalidate()
        tapDragStartTimer?.invalidate()
        momentumTimer = nil
        cursorDecelerationTimer = nil
        pendingDragEnd = nil
        pendingDragEndAt = nil
        pendingTapTimer = nil
        tapDragStartTimer = nil
        pendingTap = nil
        previousContacts.removeAll()
        holdingTapMotion = false
        touchProfileID = nil
        if synthesizesPointerEvents { poster.endDrag() }
        scrolling = false
        physicalButtonDown = false
        touchHadPhysicalButton = false
        nativeContactBlocked = false
        resetNativeTap()
        lastTap = .distantPast
        lastTapProfileID = nil
        scrollVelocity = .zero
        scrollSpeedFilter = CursorVelocityFilter()
        cursorVelocity = .zero
        cursorFilter = CursorVelocityFilter()
        cursorTiming = CursorTiming()
        cursorGainFilter = CursorGainFilter()
        if synthesizesPointerEvents { store.cursorTelemetry.reset() }
    }

    // Switching input devices invalidates discrete gesture sequences, but is
    // not a new Navigator touch: preserve its cursor tail and scroll coasting.
    func cancelPendingActionsForSourceChange() {
        cancelPendingTap()
        cancelTapSwipe(blockUntilLift: false)
        cancelTapDragCandidate()
        lastTap = .distantPast
        lastTapProfileID = nil
    }

    func process(_ report: TrackpadReport, receivedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard store.settings.enabled else { reset(); return }
        if !synthesizesPointerEvents {
            let touching = report.contacts.filter(\.touching)
            // Three/four-finger macOS gestures and uncertain/palm contacts must
            // never degrade into one/two-finger custom actions on partial lift.
            if touching.count > 2 || touching.contains(where: { !$0.confident }) {
                reset()
                nativeContactBlocked = true
                return
            }
            if nativeContactBlocked {
                if touching.isEmpty { nativeContactBlocked = false }
                return
            }
        }
        if synthesizesPointerEvents {
            cursorInterval = cursorTiming.interval(scanTime: report.scanTime, receivedAt: receivedAt)
        }
        let now = clock()
        let current = report.contacts.filter { $0.touching && $0.confident }
        if !synthesizesPointerEvents { updateNativeTap(current, at: now) }
        let previousCount = previousContacts.values.filter(\.touching).count

        if tapDragCandidate, tapDragProfileID != store.activeProfileID { cancelTapDragCandidate() }

        handlePhysicalButton(report.buttonDown)

        if let candidate = tapPairSwipe {
            if report.contacts.contains(where: { $0.touching && !$0.confident }) ||
                tapPairConfiguration != activeGestures || !activeGestures.gestures.tapToClick ||
                pendingTap?.profileID != store.activeProfileID {
                cancelPendingTap()
            } else {
                let result = tapPairRecognizer.update(current, at: now)
                if let completion = result.completion {
                    clearTapPairSwipe()
                    if case .swipe(let direction) = completion,
                       candidate.action(for: direction) != .none {
                        cancelPendingTap()
                        dispatchTap(candidate.action(for: direction), shortcut: candidate[direction])
                    } else if let pending = pendingTap {
                        cancelPendingTap()
                        flushPendingTap(pending)
                    }
                }
                if result.consumed {
                    clearSingleSwipe()
                    cancelTapDragCandidate()
                    previousContacts.removeAll()
                    if !synthesizesPointerEvents && current.isEmpty { resetNativeTap() }
                    endCursorTelemetry()
                    return
                }
            }
        }

        if singleSwipe != nil {
            let invalidated = report.contacts.contains(where: { $0.touching && !$0.confident }) ||
                touchProfileID != store.activeProfileID || singleSwipeConfiguration != activeGestures ||
                (!current.isEmpty && !current.contains { previousContacts[$0.id] != nil })
            if current.count > 1 || invalidated {
                clearSingleSwipe()
                cancelPendingTap()
                cancelTapDragCandidate()
                // Navigator drains the touch so a cancelled swipe cannot turn
                // into a click or scroll. On an Apple trackpad a second finger
                // joining is the start of an ordinary two-finger touch (a
                // staggered pair tap or native scrolling), so it keeps running.
                singleSwipeBlocked = synthesizesPointerEvents || invalidated
            }
        }
        if singleSwipeBlocked {
            previousContacts.removeAll()
            if !report.contacts.contains(where: \.touching) {
                singleSwipeBlocked = false
                // The drained touch never reaches finishTouch; its landing
                // verdict must not carry over to the next Apple tap.
                if !synthesizesPointerEvents { resetNativeTap() }
            }
            return
        }
        if let candidate = singleSwipe, now.timeIntervalSince(touchStart) > candidate.resolvedFastDuration {
            expireSingleSwipe()
        }

        if deferredDoubleTap != nil && report.contacts.contains(where: { $0.touching && !$0.confident }) {
            cancelTapSwipe()
        }

        if let pending = pendingTap, pending.profileID != store.activeProfileID ||
            pending.configuration != activeGestures { cancelPendingTap() }
        if let deferred = deferredDoubleTap,
           deferred.profileID != store.activeProfileID || !activeGestures.gestures.tapToClick ||
            deferred.configuration != activeGestures {
            cancelTapSwipe()
        }
        let swipe = swipeRecognizer.update(current, at: now)
        if let completion = swipe.completion {
            switch completion {
            case .fallback: finishDeferredDoubleTap()
            case .tap:
                let deferred = deferredDoubleTap
                if let deferred, !deferred.isSingleTapSwipe, deferred.tripleAction == .none {
                    // No triple tap is assigned. Repeated plain clicks keep their
                    // third click; any other double tap just runs.
                    finishDeferredDoubleTap()
                    if deferred.fallback.contains(where: { !$0.precedingSingles.isEmpty && $0.action == .leftClick }) {
                        registerTap(fingerCount: deferred.fallback[0].fingerCount, at: now)
                    }
                    break
                }
                cancelTapSwipe()
                if let deferred, synthesizesPointerEvents || nativeTapIsValid(at: now) {
                    if deferred.isSingleTapSwipe {
                        // The follow-up was a second tap, not a swipe. Restore
                        // the first tap so normal double/triple arbitration runs.
                        pendingTap = deferred.fallback.first
                        registerTap(fingerCount: 2, at: now)
                    } else {
                        performTap(deferred.tripleAction, shortcut: deferred.tripleShortcut, at: now)
                    }
                } else if let deferred, deferred.isSingleTapSwipe {
                    // The second touch was no tap, but the first one was.
                    deferred.fallback.forEach(flushPendingTap)
                }
            case .cancelled: cancelTapSwipe()
            case .swipe(let direction):
                let settings = deferredDoubleTap?.settings
                cancelTapSwipe()
                if let settings { dispatchTap(settings.action(for: direction), shortcut: settings[direction]) }
            }
        }
        if swipe.consumed {
            previousContacts.removeAll()
            if !synthesizesPointerEvents && current.isEmpty { resetNativeTap() }
            momentumTimer?.invalidate(); momentumTimer = nil
            cursorDecelerationTimer?.invalidate(); cursorDecelerationTimer = nil
            cursorVelocity = .zero
            endCursorTelemetry()
            return
        }

        if previousCount == 0 && !current.isEmpty { beginTouch(current, at: now) }
        if current.count >= 2 {
            hadTwoFingers = true
            holdingTapMotion = false
            cancelTapDragCandidate()
        }
        if syntheticDragActive { twoFingerNavigation = TwoFingerNavigationRecognizer() }
        else {
            let settings = activeGestures.twoFingerSwipe
            let navigation = twoFingerNavigation.update(report, settings: settings, profileID: store.activeProfileID,
                scrollSlop: activeGestures.gestures.tapMaxMovement, at: now)
            if navigation.consumed {
                endCursorTelemetry()
                maximumMovement = max(maximumMovement, twoFingerNavigation.travel)
                previousContacts = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
                if !synthesizesPointerEvents && current.isEmpty { resetNativeTap() }
                if let direction = navigation.direction, let settings {
                    cancelPendingTap()
                    dispatchTap(settings.action(for: direction), shortcut: settings[direction])
                }
                return
            }
        }

        if current.isEmpty {
            endCursorTelemetry()
            if let deadline = pendingDragEndAt, now >= deadline {
                pendingDragEnd?.invalidate()
                pendingDragEnd = nil
                pendingDragEndAt = nil
                if synthesizesPointerEvents { poster.endDrag() }
            }
            if previousCount > 0 { finishTouch(at: now) }
            previousContacts.removeAll()
            if !synthesizesPointerEvents { resetNativeTap() }
            return
        }

        hadTwoFingers = hadTwoFingers || current.count >= 2
        if current.count >= 2 {
            holdingTapMotion = false
            cancelTapDragCandidate()
            endCursorTelemetry()
            handleScroll(current, at: now)
        } else if let finger = current.first {
            handleCursor(finger, at: now)
        }

        previousContacts = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
    }

    private func beginTouch(_ contacts: [FingerContact], at now: Date) {
        momentumTimer?.invalidate()
        momentumTimer = nil
        cursorDecelerationTimer?.invalidate()
        cursorDecelerationTimer = nil
        touchStart = now
        touchOrigin = centroid(contacts)
        touchProfileID = store.activeProfileID
        touchHadPhysicalButton = physicalButtonDown
        let taps = activeGestures
        let hasTapAction = taps.oneFingerTap != .none || (taps.oneFingerDoubleTap ?? .none) != .none ||
            (taps.oneFingerTripleTap ?? .none) != .none ||
            taps.doubleTapSwipe?.isConfigured == true || taps.singleTapSwipe?.isConfigured == true ||
            taps.oneFingerTapTwoFingerSwipe?.isConfigured == true
        holdingTapMotion = synthesizesPointerEvents && contacts.count == 1 && !syntheticDragActive &&
            hasTapAction && taps.gestures.tapToClick && taps.gestures.resolvedKeepCursorStillForTaps
        maximumMovement = 0
        hadTwoFingers = contacts.count >= 2
        scrolling = false
        scrollVelocity = .zero
        scrollSpeedFilter = CursorVelocityFilter()
        cursorVelocity = .zero
        cursorFilter = CursorVelocityFilter()
        cursorGainFilter = CursorGainFilter()

        if contacts.count == 1, !syntheticDragActive, taps.gestures.tapToClick,
           let settings = taps.singleTapSwipe, settings.isConfigured,
           let pending = pendingTap, pending.fingerCount == 1, pending.tapCount == 1,
           pending.profileID == store.activeProfileID,
           now.timeIntervalSince(pending.date) <= settings.resolvedWindow {
            singleSwipe = settings
            singleSwipeConfiguration = taps
            singleSwipeLast = touchOrigin
            // No click may escape while deciding between swipe, double tap, and drag.
            pendingTapTimer?.invalidate()
            pendingTapTimer = nil
            let timer = Timer(timeInterval: settings.resolvedFastDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.expireSingleSwipe() }
            }
            singleSwipeTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        if syntheticDragActive {
            pendingDragEnd?.invalidate()
            pendingDragEnd = nil
            pendingDragEndAt = nil
        } else if synthesizesPointerEvents, contacts.count == 1, activeGestures.gestures.tapToClick,
                  activeGestures.oneFingerTap == .leftClick,
                  activeDragging.touchAndHoldDrag {
            let pickupWindow = max(Self.tapDragPickupWindow, activeGestures.gestures.resolvedDoubleTapInterval)
            let followsCompletedClick = lastTapProfileID == store.activeProfileID &&
                now.timeIntervalSince(lastTap) <= pickupWindow
            let followsPendingLeftClick = pendingTap?.fingerCount == 1 &&
                pendingTap?.tapCount == 1 &&
                pendingTap?.profileID == store.activeProfileID &&
                pendingTap?.action == .leftClick &&
                now.timeIntervalSince(pendingTap?.date ?? .distantPast) <= pickupWindow
            if followsCompletedClick || followsPendingLeftClick {
                // Do not turn a normal tap-tap into a drag. The second touch
                // becomes a drag only when it is held or moved; a quick lift
                // continues through registerTap as the configured double tap.
                tapDragCandidate = true
                tapDragProfileID = store.activeProfileID
                tapDragStartTimer?.invalidate()
                let timer = Timer(timeInterval: singleSwipe?.resolvedFastDuration ?? Self.tapDragHoldDelay, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.startTapDrag() }
                }
                tapDragStartTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    private func handleCursor(_ finger: FingerContact, at now: Date) {
        guard !hadTwoFingers else { return }
        guard let previous = previousContacts[finger.id] else { return }
        let rawDX = finger.x - previous.x
        let rawDY = finger.y - previous.y
        let profile = store.activeProfile
        let magnitude = hypot(rawDX, rawDY)
        maximumMovement = max(maximumMovement, hypot(finger.x - touchOrigin.x, finger.y - touchOrigin.y))
        guard magnitude < Self.cursorJumpLimit(interval: cursorInterval) else {
            cursorVelocity = .zero
            cancelTapDragCandidate()
            if singleSwipe != nil {
                clearSingleSwipe()
                cancelPendingTap()
                singleSwipeBlocked = true
            }
            return
        }
        if singleSwipe != nil {
            singleSwipeLast = CGPoint(x: finger.x, y: finger.y)
            cursorVelocity = .zero
            return
        }
        guard synthesizesPointerEvents else {
            releasePendingTapIfTouchIsNotATap(at: now)
            cursorVelocity = .zero
            return
        }
        // The new touch has its own origin: landing elsewhere never moves the
        // cursor. Small report-by-report movements add up to a deliberate drag.
        let tapSettings = activeGestures.gestures
        let dragMovementThreshold = holdingTapMotion
            ? max(Self.tapDragMovementThreshold, tapSettings.tapMaxMovement.nextUp)
            : Self.tapDragMovementThreshold
        if tapDragCandidate, maximumMovement >= dragMovementThreshold {
            startTapDrag()
        }
        releasePendingTapIfTouchIsNotATap(at: now)
        guard touchProfileID != nil else { return } // The tap opened a HUD and reset this touch.
        if holdingTapMotion {
            let stillPotentialTap = touchProfileID == store.activeProfileID &&
                tapSettings.tapToClick && tapSettings.resolvedKeepCursorStillForTaps &&
                !syntheticDragActive && maximumMovement <= tapSettings.tapMaxMovement &&
                now.timeIntervalSince(touchStart) <= tapSettings.tapMaxDuration
            if stillPotentialTap {
                // Drop tap wobble rather than buffer it: replaying it on lift
                // or on movement recognition would move the click target.
                cursorVelocity = .zero
                return
            }
            holdingTapMotion = false
            cursorFilter = CursorVelocityFilter()
            cursorGainFilter = CursorGainFilter()
        }
        let curve = profile.resolvedCursorResponse
        let dt = cursorInterval
        let fingerSpeed = cursorFilter.update(dx: rawDX, dy: rawDY, dt: dt, smoothing: curve.smoothing)
        let targetGain = curve.gain(at: fingerSpeed)
        let scale = cursorGainFilter.update(target: targetGain, dt: dt, smoothing: curve.smoothing)
        let dx = rawDX * scale
        let dy = rawDY * scale
        poster.move(dx: dx, dy: dy)
        cursorVelocity = CGVector(dx: dx / dt, dy: dy / dt)
        store.cursorTelemetry.record(CursorSample(profileID: store.activeProfileID, speed: fingerSpeed, gain: scale, touching: true))
    }

    private func handleScroll(_ contacts: [FingerContact], at now: Date) {
        let matching = contacts.compactMap { current -> (FingerContact, FingerContact)? in
            guard let previous = previousContacts[current.id] else { return nil }
            return (current, previous)
        }
        guard !matching.isEmpty else { return }
        let rawDX = matching.map { $0.0.x - $0.1.x }.reduce(0, +) / Double(matching.count)
        let rawDY = matching.map { $0.0.y - $0.1.y }.reduce(0, +) / Double(matching.count)
        maximumMovement += hypot(rawDX, rawDY)
        guard maximumMovement > activeGestures.gestures.tapMaxMovement else { return }
        releasePendingTapIfTouchIsNotATap(at: now)
        guard synthesizesPointerEvents, touchProfileID != nil else { return }
        let profile = store.activeProfile
        // Both response modes must use capture timing. Processing-time gaps
        // shrink/expand when the UI is busy and distort acceleration/inertia.
        let dt = cursorInterval
        if scrollResponseSnapshot != profile.scrollResponse {
            scrollSpeedFilter = CursorVelocityFilter()
            scrollResponseSnapshot = profile.scrollResponse
        }
        let fingerSpeed = profile.scrollResponse == nil ? hypot(rawDX,rawDY)/dt :
            scrollSpeedFilter.update(dx:rawDX,dy:rawDY,dt:dt,smoothing:30)
        let gain = profile.scrollGain(at:fingerSpeed)
        let dx = rawDX * gain * (profile.invertScrollX ? -1 : 1)
        let dy = rawDY * gain * (profile.invertScrollY ? -1 : 1)
        poster.scroll(dx: dx, dy: dy)
        let instantaneous = CGVector(dx: dx / dt, dy: dy / dt)
        // A flick often slows just before lift-off. Blend the final samples so
        // the release retains the swipe's real intent instead of only its last
        // tiny movement.
        let sameDirection = scrollVelocity.dx * instantaneous.dx + scrollVelocity.dy * instantaneous.dy >= 0
        scrollVelocity = sameDirection
            ? CGVector(dx: scrollVelocity.dx * 0.35 + instantaneous.dx * 0.65,
                       dy: scrollVelocity.dy * 0.35 + instantaneous.dy * 0.65)
            : instantaneous
        scrolling = true
    }

    /// A tap waits only while the next touch could still complete a multi-tap.
    /// Once that touch moves or rests too long, run the tap at once: before the
    /// cursor or page moves, so a click lands where it was made.
    private func releasePendingTapIfTouchIsNotATap(at now: Date) {
        guard let pending = pendingTap, singleSwipe == nil, !tapDragCandidate else { return }
        let held = now.timeIntervalSince(touchStart)
        // The second finger of a fast tap-then-pair swipe may still be landing.
        if tapPairSwipe != nil, !hadTwoFingers, held <= 0.06 { return }
        let settings = activeGestures.gestures
        guard maximumMovement > settings.tapMaxMovement || held > settings.tapMaxDuration else { return }
        cancelPendingTap()
        flushPendingTap(pending)
    }

    private func finishTouch(at now: Date) {
        if let candidate = singleSwipe {
            let dx = singleSwipeLast.x - touchOrigin.x
            let dy = singleSwipeLast.y - touchOrigin.y
            clearSingleSwipe()
            if hypot(dx, dy) >= candidate.resolvedDistance {
                cancelPendingTap()
                cancelTapDragCandidate()
                holdingTapMotion = false
                cursorVelocity = .zero
                lastTap = .distantPast
                lastTapProfileID = nil
                if let direction = SwipeDirection.classify(dx: dx, dy: dy, assigned: candidate) {
                    dispatchTap(candidate.action(for: direction), shortcut: candidate[direction])
                }
                return
            }
            // A short second contact remains a normal double tap. A failed
            // swipe must not leave an unscheduled first tap in memory.
            if maximumMovement > activeGestures.gestures.tapMaxMovement ||
                now.timeIntervalSince(touchStart) > activeGestures.gestures.tapMaxDuration {
                if let pending = pendingTap { flushPendingTap(pending) }
                cancelPendingTap()
            }
        }
        let gestures = activeGestures.gestures
        let duration = now.timeIntervalSince(touchStart)
        let isTap = gestures.tapToClick && touchProfileID == store.activeProfileID &&
            (synthesizesPointerEvents || !touchHadPhysicalButton) &&
            duration <= gestures.tapMaxDuration && maximumMovement <= gestures.tapMaxMovement &&
            (synthesizesPointerEvents || nativeTapIsValid(at: now) || nativeSingleTapIsValid())
        holdingTapMotion = false

        // A quick second tap is still a double tap, not a drag.
        cancelTapDragCandidate()

        if scrolling {
            if store.activeProfile.kineticScroll { startMomentum() }
            scrolling = false
            if !syntheticDragActive { return }
        }

        if !hadTwoFingers && !syntheticDragActive && synthesizesPointerEvents {
            if isTap { cursorVelocity = .zero }
            else { startCursorDeceleration() }
        }

        if syntheticDragActive {
            if tapDragActive {
                tapDragActive = false
                pendingDragEnd?.invalidate()
                pendingDragEnd = nil
                pendingDragEndAt = nil
                poster.endDrag()
                return
            }
            guard !physicalButtonDown && !keyboardDrag else { return }
            let dragging = activeDragging
            if dragging.dragRegrip {
                pendingDragEnd?.invalidate()
                pendingDragEndAt = now.addingTimeInterval(dragging.dragRegripWindow)
                let timer = Timer(timeInterval: dragging.dragRegripWindow, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.pendingDragEnd = nil
                        self?.pendingDragEndAt = nil
                        self?.poster.endDrag()
                    }
                }
                // Dragging Rota's own window or slider runs a tracking loop that
                // only this mouse-up can end.
                pendingDragEnd = timer
                RunLoop.main.add(timer, forMode: .common)
            } else {
                pendingDragEndAt = nil
                poster.endDrag()
            }
            return
        }

        guard isTap else { return }
        registerTap(fingerCount: hadTwoFingers ? 2 : 1, at: now)
    }

    private func registerTap(fingerCount: Int, at now: Date) {
        let active = activeGestures
        // On an Apple trackpad a one-finger tap is macOS's own click, and its
        // double/triple rhythms are native double clicks. The tap is remembered
        // only so a quick follow-up swipe can fire the layer's tap-then-swipe
        // bindings; the tap's own actions never run and nothing is deferred.
        let nativeSingleFinger = !synthesizesPointerEvents && fingerCount == 1
        let doubleTapInterval = active.gestures.resolvedDoubleTapInterval
        let action = nativeSingleFinger ? .none : fingerCount == 2 ? active.twoFingerTap : active.oneFingerTap
        let shortcut = nativeSingleFinger ? nil : fingerCount == 2 ? active.twoFingerShortcut : active.oneFingerShortcut
        let doubleAction = nativeSingleFinger ? .none : fingerCount == 2 ? (active.twoFingerDoubleTap ?? .none) : (active.oneFingerDoubleTap ?? .none)
        let doubleShortcut = fingerCount == 2 ? active.twoFingerDoubleShortcut : active.oneFingerDoubleShortcut
        let tripleAction = nativeSingleFinger ? .none : (fingerCount == 2 ? active.twoFingerTripleTap : active.oneFingerTripleTap) ?? .none
        let tripleShortcut = fingerCount == 2 ? active.twoFingerTripleShortcut : active.oneFingerTripleShortcut
        let firstInterval = tripleAction == .none ? doubleTapInterval : active.gestures.resolvedTripleTapFirstInterval
        let secondInterval = active.gestures.resolvedTripleTapSecondInterval
        let swipeSettings = (fingerCount == 2 ? active.twoFingerDoubleTapSwipe : active.doubleTapSwipe) ?? DoubleTapSwipeSettings()
        let singleSettings = fingerCount == 2 ? active.twoFingerSingleTapSwipe : active.singleTapSwipe
        let pairSettings = fingerCount == 1 ? active.oneFingerTapTwoFingerSwipe : nil
        let canSwipe = !nativeSingleFinger && swipeSettings.isConfigured
        let canSingleSwipe = singleSettings?.isConfigured == true
        let canPairSwipe = pairSettings?.isConfigured == true

        if let pendingTap {
            if pendingTap.fingerCount == fingerCount, now.timeIntervalSince(pendingTap.date) <= (pendingTap.tapCount == 2 ? secondInterval : firstInterval) {
                clearTapPairSwipe()
                pendingTapTimer?.invalidate()
                self.pendingTap = nil
                pendingTapTimer = nil
                if pendingTap.tapCount == 2 {
                    performTap(tripleAction, shortcut: tripleShortcut, at: now)
                    return
                }
                var second = PendingTap(profileID: store.activeProfileID, fingerCount: fingerCount,
                    action: doubleAction == .none ? action : doubleAction,
                    shortcut: doubleAction == .none ? shortcut : doubleShortcut, date: now, tapCount: 2)
                if doubleAction == .none { second.precedingSingles = [pendingTap] }
                if canSwipe {
                    deferredDoubleTap = DeferredDoubleTap(profileID: store.activeProfileID, settings: swipeSettings,
                        fallback: [second], tripleAction: tripleAction, tripleShortcut: tripleShortcut,
                        configuration: active)
                    lastTap = .distantPast
                    swipeRecognizer.arm(at: now, settings: swipeSettings,
                        tripleTapDuration: active.gestures.tapMaxDuration,
                        tripleTapRadius: active.gestures.tapMaxMovement,
                        tripleTapInterval: tripleAction == .none ? 0 : secondInterval,
                        fingerCount: fingerCount, tapCountsFromLanding: tripleAction == .none)
                    let wait = tripleAction == .none ? swipeSettings.resolvedWindow : max(swipeSettings.resolvedWindow, secondInterval)
                    let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            if self.swipeRecognizer.expire(at: self.clock()) { self.finishDeferredDoubleTap() }
                        }
                    }
                    swipeTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                    return
                }
                if tripleAction != .none {
                    lastTap = .distantPast
                    schedulePendingTap(second, interval: secondInterval)
                    return
                }
                flushPendingTap(second)
                return
            }
            pendingTapTimer?.invalidate()
            flushPendingTap(pendingTap)
            self.pendingTap = nil
            pendingTapTimer = nil
        }

        // Left, double-left and triple-left clicks are one native click stream:
        // the poster counts quick repeats itself, so nothing needs to wait.
        let nativeClickRhythm = synthesizesPointerEvents && action == .leftClick &&
            (doubleAction == .none || doubleAction == .doubleLeftClick) &&
            (tripleAction == .none || tripleAction == .tripleLeftClick) &&
            active.gestures.resolvedKeepCursorStillForTaps &&
            max(firstInterval, tripleAction == .none ? 0 : secondInterval) <= nativeDoubleClickInterval()
        let hasMultiTap = (doubleAction != .none || tripleAction != .none) && !nativeClickRhythm
        guard hasMultiTap || canSwipe || canSingleSwipe || canPairSwipe else {
            performTap(action, shortcut: shortcut, at: now)
            return
        }
        if fingerCount == 2, canSingleSwipe, let singleSettings {
            var first = PendingTap(profileID: store.activeProfileID, fingerCount: 2,
                action: action, shortcut: shortcut, date: now)
            first.configuration = active
            deferredDoubleTap = DeferredDoubleTap(profileID: store.activeProfileID, settings: singleSettings,
                fallback: [first], tripleAction: .none, tripleShortcut: nil, configuration: active,
                isSingleTapSwipe: true)
            lastTap = .distantPast
            // With no multi-tap to tell apart, only the swipe window counts.
            let tapWait = hasMultiTap || canSwipe ? firstInterval : 0
            swipeRecognizer.arm(at: now, settings: singleSettings,
                tripleTapDuration: active.gestures.tapMaxDuration, tripleTapRadius: active.gestures.tapMaxMovement,
                tripleTapInterval: tapWait, fingerCount: 2,
                maximumDuration: singleSettings.resolvedFastDuration, tapCountsFromLanding: true)
            let timer = Timer(timeInterval: max(singleSettings.resolvedWindow, tapWait), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.swipeRecognizer.expire(at: self.clock()) { self.finishDeferredDoubleTap() }
                }
            }
            swipeTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        let firstTapWait = hasMultiTap || canSwipe ? firstInterval : 0
        let wait = max(firstTapWait, canSingleSwipe ? singleSettings!.resolvedWindow : 0,
            canPairSwipe ? pairSettings!.resolvedWindow : 0)
        schedulePendingTap(PendingTap(profileID: store.activeProfileID, fingerCount: fingerCount,
            action: action, shortcut: shortcut, date: now), interval: wait)
        if canPairSwipe, let pairSettings {
            tapPairSwipe = pairSettings
            tapPairConfiguration = active
            tapPairRecognizer.arm(at: now, settings: pairSettings, tapDuration: nil,
                tapRadius: 0, tapInterval: 0, maximumDuration: pairSettings.resolvedFastDuration,
                onlyStartWithPair: true)
        }
    }

    private func flushPendingTap(_ pending: PendingTap) {
        for tap in pending.precedingSingles + [pending] {
            performTap(tap.action, shortcut: tap.shortcut, at: tap.date)
        }
    }

    private func schedulePendingTap(_ pending: PendingTap, interval: TimeInterval) {
        var captured = pending
        captured.configuration = activeGestures
        pendingTap = captured
        // Common modes: a tap must not stall while a menu or window is tracking.
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let pending = self.pendingTap else { return }
                self.pendingTap = nil
                self.pendingTapTimer = nil
                self.clearTapPairSwipe()
                if self.store.settings.enabled, pending.profileID == self.store.activeProfileID,
                   pending.configuration == self.activeGestures, self.activeGestures.gestures.tapToClick {
                    self.flushPendingTap(pending)
                }
            }
        }
        pendingTapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func performTap(_ action: TapAction, shortcut: RecordedShortcut?, at date: Date) {
        dispatchTap(action, shortcut: shortcut)
        // Only a real single-finger click may arm tap-hold dragging.
        let armsSyntheticDrag = synthesizesPointerEvents && action == .leftClick
        lastTap = armsSyntheticDrag ? date : .distantPast
        lastTapProfileID = armsSyntheticDrag ? store.activeProfileID : nil
    }

    private func dispatchTap(_ action: TapAction, shortcut: RecordedShortcut?) {
        guard action != .none else { return }
        if action == .shortcut, let shortcut, shortcut.isActionReference {
            guard shortcut.isValidExplorerShortcut else { return }
            if let assigned = shortcut.assignedAction {
                reset()
                onBindingAction?(assigned)
            } else if let id = shortcut.hudLayerID {
                reset()
                onHUDLayer?(id)
            } else if let id = shortcut.macroID,
                      let macro = store.settings.resolvedHotkeyDictionary.first(where: { $0.id == id }) {
                poster.performMacro(macro)
            }
            return
        }
        if action == .appExplorer || action == .windowManager {
            reset() // Stop all cursor/scroll momentum and queued taps before the HUD opens.
            if action == .windowManager { onWindowManager?() }
            else { onAppExplorer?() }
        } else if synthesizesPointerEvents || [.shortcut, .optionF19, .enter].contains(action) {
            // Apple's native trackpad owns every pointer event in native-actions
            // mode. Keyboard actions cross the poster boundary; mouse actions
            // stay native.
            poster.performTap(action, shortcut: shortcut)
        }
    }

    private func cancelPendingTap() {
        pendingTapTimer?.invalidate()
        pendingTapTimer = nil
        pendingTap = nil
        clearTapPairSwipe()
    }

    private func clearTapPairSwipe() {
        tapPairSwipe = nil
        tapPairConfiguration = nil
        tapPairRecognizer = TwoFingerTapSwipeRecognizer()
    }

    private func cancelTapSwipe(blockUntilLift: Bool = true) {
        clearSingleSwipe()
        swipeTimer?.invalidate()
        swipeTimer = nil
        deferredDoubleTap = nil
        if blockUntilLift { swipeRecognizer.cancel() }
        else { swipeRecognizer = DoubleTapSwipeRecognizer() }
    }

    private func finishDeferredDoubleTap() {
        let deferred = deferredDoubleTap
        cancelTapSwipe()
        guard let deferred, deferred.profileID == store.activeProfileID,
              activeGestures.gestures.tapToClick,
              store.settings.enabled, activeGestures == deferred.configuration else { return }
        for tap in deferred.fallback { flushPendingTap(tap) }
    }

    private func cancelTapDragCandidate() {
        tapDragCandidate = false
        tapDragProfileID = nil
        tapDragStartTimer?.invalidate()
        tapDragStartTimer = nil
    }

    private func startTapDrag() {
        guard synthesizesPointerEvents else {
            cancelTapDragCandidate()
            return
        }
        // The second contact belongs to quick-swipe recognition until its
        // deadline. Never post mouse-down and then reinterpret it as a swipe.
        if singleSwipe != nil { return }
        guard tapDragCandidate, !syntheticDragActive else { return }
        guard tapDragProfileID == store.activeProfileID, !hadTwoFingers,
              store.settings.enabled, activeGestures.gestures.tapToClick,
              activeDragging.touchAndHoldDrag,
              activeGestures.oneFingerTap == .leftClick else {
            cancelTapDragCandidate()
            return
        }
        cancelTapDragCandidate()
        lastTap = .distantPast
        lastTapProfileID = nil
        pendingTapTimer?.invalidate()
        pendingTapTimer = nil
        pendingTap = nil
        tapDragActive = true
        holdingTapMotion = false
        poster.beginDrag()
    }

    private func handlePhysicalButton(_ down: Bool) {
        guard down != physicalButtonDown else { return }
        physicalButtonDown = down
        if down {
            touchHadPhysicalButton = true
            cancelTapSwipe(blockUntilLift: false)
            cancelPendingTap()
            cancelTapDragCandidate()
            cursorDecelerationTimer?.invalidate()
            cursorDecelerationTimer = nil
            if synthesizesPointerEvents { poster.beginDrag() }
        } else if synthesizesPointerEvents { poster.endDrag() }
    }

    private func clearSingleSwipe() {
        singleSwipeTimer?.invalidate()
        singleSwipeTimer = nil
        singleSwipe = nil
        singleSwipeConfiguration = nil
    }

    private func expireSingleSwipe() {
        guard singleSwipe != nil else { return }
        let valid = store.settings.enabled && touchProfileID == store.activeProfileID &&
            singleSwipeConfiguration == activeGestures
        clearSingleSwipe()
        if valid {
            startTapDrag()
            if let pending = pendingTap { flushPendingTap(pending); cancelPendingTap() }
        } else {
            cancelPendingTap()
            cancelTapDragCandidate()
            singleSwipeBlocked = true
        }
    }

    private func startMomentum() {
        guard synthesizesPointerEvents else { return }
        momentumTimer?.invalidate()
        // The hardware reports short, high-frequency coordinate deltas. A
        // modest boost turns a deliberate flick into visible page coasting.
        var velocity = CGVector(dx: scrollVelocity.dx * 2.2, dy: scrollVelocity.dy * 2.2)
        let initialSpeed = hypot(velocity.dx, velocity.dy)
        // End the exponential tail after it reaches 1.5% of the release
        // velocity. A literal coefficient of 1 is intentionally unbounded.
        let terminalSpeed = initialSpeed * 0.015
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard self.synthesizesPointerEvents else {
                    timer.invalidate(); self.momentumTimer = nil; return
                }
                let decay = self.store.activeProfile.kineticDecay
                if self.store.activeProfile.scrollResponse?.sanitized.fastMultiplier == 0 {
                    timer.invalidate(); self.momentumTimer = nil; return
                }
                let delta = CGVector(dx: velocity.dx / 60.0, dy: velocity.dy / 60.0)
                let glidesContinuously = decay >= 0.999_999
                if (!glidesContinuously && hypot(velocity.dx, velocity.dy) <= terminalSpeed) || decay <= 0 {
                    timer.invalidate()
                    self.momentumTimer = nil
                    return
                }
                self.poster.scroll(dx: delta.dx, dy: delta.dy, momentum: true)
                velocity.dx *= decay
                velocity.dy *= decay
            }
        }
    }

    private func startCursorDeceleration() {
        guard synthesizesPointerEvents else { return }
        cursorDecelerationTimer?.invalidate()
        cursorDecelerationTimer = nil
        let curve = store.activeProfile.resolvedCursorResponse
        let duration = curve.releaseDuration(at: cursorFilter.speed)
        let velocity = cursorVelocity
        guard duration > 0, hypot(velocity.dx, velocity.dy) > 0 else { return }
        let started = ProcessInfo.processInfo.systemUptime
        var previousElapsed = 0.0
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard self.synthesizesPointerEvents else {
                    timer.invalidate(); self.cursorDecelerationTimer = nil; return
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                let integral = curve.releaseIntegral(from: previousElapsed, to: elapsed, duration: duration)
                self.poster.move(dx: velocity.dx * integral, dy: velocity.dy * integral)
                previousElapsed = elapsed
                if elapsed >= duration {
                    timer.invalidate()
                    self.cursorDecelerationTimer = nil
                }
            }
        }
        cursorDecelerationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func endCursorTelemetry() {
        if synthesizesPointerEvents { store.cursorTelemetry.endTouch() }
    }

    private func resetNativeTap() {
        nativeFirstLanding = nil
        nativeTapOrigins.removeAll()
        nativePairIDs.removeAll()
        nativeTapRejected = false
    }

    private func updateNativeTap(_ contacts: [FingerContact], at now: Date) {
        guard !contacts.isEmpty else { return } // Keep the verdict through finishTouch.
        guard !nativeTapRejected else { return }
        if nativeFirstLanding == nil { nativeFirstLanding = now }
        guard let first = nativeFirstLanding,
              now.timeIntervalSince(first) <= Self.nativeTapDuration,
              contacts.count <= 2 else { nativeTapRejected = true; return }

        for contact in contacts {
            let position = CGPoint(x: contact.x, y: contact.y)
            if let origin = nativeTapOrigins[contact.id] {
                if hypot(position.x - origin.x, position.y - origin.y) > Self.nativeFingerMaxTravel {
                    nativeTapRejected = true
                    return
                }
            } else {
                guard nativeTapOrigins.count < 2,
                      nativeTapOrigins.isEmpty || contacts.contains(where: { nativeTapOrigins[$0.id] != nil }),
                      now.timeIntervalSince(first) <= Self.nativeLandingWindow else {
                    nativeTapRejected = true
                    return
                }
                nativeTapOrigins[contact.id] = position
            }
        }
        if nativeTapOrigins.count == 2 {
            let ids = Set(nativeTapOrigins.keys)
            guard nativePairIDs.isEmpty || nativePairIDs == ids,
                  contacts.allSatisfy({ ids.contains($0.id) }) else {
                nativeTapRejected = true
                return
            }
            if contacts.count == 2 { nativePairIDs = ids }
            if contacts.count == 2,
               hypot(contacts[0].x - contacts[1].x, contacts[0].y - contacts[1].y) > Self.nativePairMaxSeparation {
                nativeTapRejected = true
            }
        }
    }

    private func nativeTapIsValid(at now: Date) -> Bool {
        guard !nativeTapRejected, nativePairIDs.count == 2, let first = nativeFirstLanding else { return false }
        return now.timeIntervalSince(first) <= Self.nativeTapDuration
    }

    /// A one-finger Apple tap is the single contact that landed and lifted
    /// without any other finger. Its duration and travel use the layer's tap
    /// calibration, the same limits Navigator applies, rather than the stricter
    /// close-pair rules.
    private func nativeSingleTapIsValid() -> Bool {
        guard !hadTwoFingers, nativePairIDs.isEmpty, nativeTapOrigins.count == 1,
              let origin = nativeTapOrigins.keys.first else { return false }
        return previousContacts.count == 1 && previousContacts[origin] != nil
    }

    /// True while an Apple one-finger tap waits for its tap-then-swipe follow-up.
    /// macOS "Tap to click" echoes that tap as a native left click after lift;
    /// the click is the tap's expected side effect, not a competing gesture.
    var awaitsNativeSingleTapFollowUp: Bool {
        !synthesizesPointerEvents && pendingTap?.fingerCount == 1 && pendingTap?.tapCount == 1
    }

    /// True while a lone Apple contact that still qualifies as a one-finger tap
    /// is resting. macOS "Tap to click" may post that tap's click before the
    /// lift frame reaches the engine, so the click alone is not a cancellation.
    var nativeSingleTapInProgress: Bool {
        guard !synthesizesPointerEvents, nativeSingleTapIsValid() else { return false }
        let gestures = activeGestures.gestures
        return gestures.tapToClick && touchProfileID == store.activeProfileID &&
            maximumMovement <= gestures.tapMaxMovement &&
            clock().timeIntervalSince(touchStart) <= gestures.tapMaxDuration
    }

    private func centroid(_ contacts: [FingerContact]) -> CGPoint {
        guard !contacts.isEmpty else { return .zero }
        return CGPoint(
            x: contacts.map(\.x).reduce(0, +) / Double(contacts.count),
            y: contacts.map(\.y).reduce(0, +) / Double(contacts.count)
        )
    }
}
