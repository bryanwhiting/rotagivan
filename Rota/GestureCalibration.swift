import Foundation

enum GestureCalibrationMode: String, CaseIterable {
    case doubleTap
    case tripleTap
    case doubleTapSwipe
    case singleTapSwipe
}

struct GestureCalibrationSample: Equatable {
    let doubleTapInterval: Double
    let swipeWindow: Double?
    var swipeDuration: Double? = nil
    var secondTapInterval: Double? = nil
}

/// Why an attempt did not count, in words that say what to do differently.
enum GestureCalibrationRejection: Equatable {
    case heldTooLong(limit: Double), movedDuringTap, tooSlow(limit: Double), swipeTooSlow(limit: Double)
    case swipeTooShort, unclearDirection, extraFinger, buttonPressed, unclearTouch, tooSoon

    var message: String {
        func ms(_ seconds: Double) -> String { "\(Int((seconds * 1_000).rounded())) ms" }
        switch self {
        case .heldTooLong(let limit): return "Finger down too long. Lift within \(ms(limit))."
        case .movedDuringTap: return "Finger moved during the tap. Tap in one spot."
        case .tooSlow(let limit): return "Too long between touches. Continue within \(ms(limit))."
        case .swipeTooSlow(let limit): return "Swipe too slow. Swipe and lift within \(ms(limit))."
        case .swipeTooShort: return "Swipe too short. Move farther before lifting."
        case .unclearDirection: return "Direction unclear. Swipe straight or on a clear diagonal."
        case .extraFinger: return "More than one finger touched. Use one finger."
        case .buttonPressed: return "The trackpad was clicked. Tap lightly."
        case .unclearTouch: return "The touch was unclear. Use one fingertip."
        case .tooSoon: return "Started too soon. Pause between tries."
        }
    }
}

/// Turns a few attempts into a limit the next attempt will fit inside. The
/// median alone would reject half of the user's own gestures, so leave room for
/// their spread. Median and MAD keep one hesitant attempt from stretching it.
enum GestureCalibrationThreshold {
    static let tapInterval = 0.05...0.6
    static let swipeWindow = 0.1...0.8
    static let swipeDuration = 0.06...0.3

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Whole milliseconds, inside the range the gesture engine supports.
    static func limit(for values: [Double], in range: ClosedRange<Double>) -> Double? {
        guard let typical = median(values), let deviation = median(values.map { abs($0 - typical) }) else { return nil }
        let roomy = typical + max(typical * 0.3, 3 * 1.4826 * deviation)
        let limit = min(roomy, typical * 1.8)
        return min(range.upperBound * 1_000, max(range.lowerBound * 1_000, (limit * 1_000).rounded())) / 1_000
    }
}

/// A deterministic, side-effect-free recorder for gesture calibration.
///
/// Reports and timestamps are supplied by the caller so calibration can use the
/// same HID stream as the gesture engine without timers or saved gesture values.
struct GestureCalibrationRecorder {
    static let requiredSampleCount = 5
    private static let quietDuration = 0.7
    // The longest gaps the engine can be set to. A slower attempt could never be
    // recognized, so it must not count toward the result.
    private static let doubleTapTrainingWindow = GestureCalibrationThreshold.tapInterval.upperBound
    private static let swipeTrainingWindow = GestureCalibrationThreshold.swipeWindow.upperBound
    private static let swipeMaxDuration = 0.7
    private static let sensorJumpDistance = 400.0

    private struct ActiveContact {
        let id: UInt8
        let startedAt: TimeInterval
        let originX: Double
        let originY: Double
        var lastX: Double
        var lastY: Double
        var maximumMovement: Double
    }

    private enum Phase {
        case quiet(since: TimeInterval?)
        case ready
        case tapping(number: Int, firstLift: TimeInterval?, contact: ActiveContact)
        case waitingForSecondTap(firstLift: TimeInterval)
        case waitingForThirdTap(secondLift: TimeInterval)
        case waitingForSwipe(secondLift: TimeInterval, doubleTapInterval: Double)
        case swiping(secondLift: TimeInterval, doubleTapInterval: Double, contact: ActiveContact)
    }

    let mode: GestureCalibrationMode
    let tapMaxDuration: Double
    let tapMaxMovement: Double
    let swipeDistance: Double

    private(set) var samples: [GestureCalibrationSample] = []
    private(set) var instruction: String
    /// Stays set until an attempt counts, so there is time to read it.
    private(set) var rejection: GestureCalibrationRejection?
    private var phase: Phase = .quiet(since: nil)
    private var firstTripleInterval: Double?

    var isComplete: Bool { samples.count == Self.requiredSampleCount }

    var medianDoubleTapInterval: Double? { GestureCalibrationThreshold.median(samples.map(\.doubleTapInterval)) }
    var medianSwipeWindow: Double? { GestureCalibrationThreshold.median(samples.compactMap(\.swipeWindow)) }
    var medianSwipeDuration: Double? { GestureCalibrationThreshold.median(samples.compactMap(\.swipeDuration)) }
    var medianSecondTapInterval: Double? { GestureCalibrationThreshold.median(samples.compactMap(\.secondTapInterval)) }

    /// The learned limits for this gesture, on top of the other saved timings.
    func timings(updating saved: TapCalibrationSettings) -> TapCalibrationSettings? {
        guard isComplete else { return nil }
        typealias Threshold = GestureCalibrationThreshold
        var result = saved
        let interval = Threshold.limit(for: samples.map(\.doubleTapInterval), in: Threshold.tapInterval)
        let window = Threshold.limit(for: samples.compactMap(\.swipeWindow), in: Threshold.swipeWindow)
        switch mode {
        case .doubleTap:
            result.doubleTapInterval = interval
        case .tripleTap:
            result.tripleTapFirstInterval = interval
            result.tripleTapSecondInterval = Threshold.limit(for: samples.compactMap(\.secondTapInterval), in: Threshold.tapInterval)
        case .singleTapSwipe:
            result.singleSwipeWindow = window
            result.singleSwipeDuration = Threshold.limit(for: samples.compactMap(\.swipeDuration), in: Threshold.swipeDuration)
        case .doubleTapSwipe:
            result.doubleTapInterval = interval
            result.doubleSwipeWindow = window
        }
        return result
    }

    private var maximumSwipeDuration: Double {
        mode == .singleTapSwipe ? GestureCalibrationThreshold.swipeDuration.upperBound : Self.swipeMaxDuration
    }

    init(mode: GestureCalibrationMode, tapMaxDuration: Double, tapMaxMovement: Double, swipeDistance: Double) {
        self.mode = mode
        self.tapMaxDuration = tapMaxDuration
        self.tapMaxMovement = tapMaxMovement
        self.swipeDistance = swipeDistance
        instruction = "Lift all fingers and pause to begin calibration."
    }

    mutating func process(_ report: TrackpadReport, at now: TimeInterval) {
        guard !isComplete else { return }

        let touching = report.contacts.filter(\.touching)
        let invalidInput: GestureCalibrationRejection? = report.buttonDown ? .buttonPressed
            : touching.count > 1 ? .extraFinger
            : touching.contains(where: { !$0.confident }) ? .unclearTouch : nil

        switch phase {
        case .quiet(let since):
            guard !report.buttonDown else {
                phase = .quiet(since: nil)
                return
            }
            if touching.isEmpty {
                guard let since else {
                    phase = .quiet(since: now)
                    return
                }
                if now - since >= Self.quietDuration {
                    phase = .ready
                    setReadyInstruction()
                }
                return
            }
            guard let since,
                  now - since >= Self.quietDuration,
                  touching.count == 1,
                  let finger = touching.first,
                  finger.confident else {
                if since != nil, rejection == nil { rejection = .tooSoon }
                phase = .quiet(since: nil)
                return
            }
            phase = .tapping(number: 1, firstLift: nil, contact: makeContact(finger, at: now))
            setTapInstruction(number: 1)

        case .ready:
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else { return }
            phase = .tapping(number: 1, firstLift: nil, contact: makeContact(finger, at: now))
            setTapInstruction(number: 1)

        case .tapping(let number, let firstLift, var contact):
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else {
                finishTap(number: number, firstLift: firstLift, contact: contact, at: now)
                return
            }
            guard now - contact.startedAt <= tapMaxDuration else {
                reject(.heldTooLong(limit: tapMaxDuration), at: now, alreadyLifted: false)
                return
            }
            guard finger.id == contact.id,
                  distance(fromX: contact.lastX, y: contact.lastY, toX: finger.x, y: finger.y) < Self.sensorJumpDistance else {
                reject(.unclearTouch, at: now, alreadyLifted: false)
                return
            }
            contact.lastX = finger.x
            contact.lastY = finger.y
            contact.maximumMovement = max(
                contact.maximumMovement,
                distance(fromX: contact.originX, y: contact.originY, toX: finger.x, y: finger.y)
            )
            guard contact.maximumMovement <= tapMaxMovement else {
                reject(.movedDuringTap, at: now, alreadyLifted: false)
                return
            }
            phase = .tapping(number: number, firstLift: firstLift, contact: contact)

        case .waitingForSecondTap(let firstLift):
            guard now - firstLift <= Self.doubleTapTrainingWindow else {
                reject(.tooSlow(limit: Self.doubleTapTrainingWindow), at: now, alreadyLifted: touching.isEmpty)
                return
            }
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else { return }
            phase = .tapping(number: 2, firstLift: firstLift, contact: makeContact(finger, at: now))
            setTapInstruction(number: 2)

        case .waitingForThirdTap(let secondLift):
            guard now - secondLift <= Self.doubleTapTrainingWindow else {
                reject(.tooSlow(limit: Self.doubleTapTrainingWindow), at: now, alreadyLifted: touching.isEmpty)
                return
            }
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else { return }
            phase = .tapping(number: 3, firstLift: secondLift, contact: makeContact(finger, at: now))
            setTapInstruction(number: 3)

        case let .waitingForSwipe(secondLift, doubleTapInterval):
            guard now - secondLift <= Self.swipeTrainingWindow else {
                reject(.tooSlow(limit: Self.swipeTrainingWindow), at: now, alreadyLifted: touching.isEmpty)
                return
            }
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else { return }
            phase = .swiping(
                secondLift: secondLift,
                doubleTapInterval: doubleTapInterval,
                contact: makeContact(finger, at: now)
            )
            setSwipeInstruction()

        case .swiping(let secondLift, let doubleTapInterval, var contact):
            if let invalidInput {
                reject(invalidInput, at: now, alreadyLifted: touching.isEmpty)
                return
            }
            guard let finger = touching.first else {
                finishSwipe(secondLift: secondLift, doubleTapInterval: doubleTapInterval, contact: contact, at: now)
                return
            }
            guard now - contact.startedAt <= maximumSwipeDuration else {
                reject(.swipeTooSlow(limit: maximumSwipeDuration), at: now, alreadyLifted: false)
                return
            }
            guard finger.id == contact.id,
                  distance(fromX: contact.lastX, y: contact.lastY, toX: finger.x, y: finger.y) < Self.sensorJumpDistance else {
                reject(.unclearTouch, at: now, alreadyLifted: false)
                return
            }
            contact.lastX = finger.x
            contact.lastY = finger.y
            phase = .swiping(secondLift: secondLift, doubleTapInterval: doubleTapInterval, contact: contact)
        }
    }

    mutating func tick(at now: TimeInterval) {
        guard !isComplete else { return }

        switch phase {
        case .quiet(let since):
            if let since, now - since >= Self.quietDuration {
                phase = .ready
                setReadyInstruction()
            }
        case .tapping(_, _, let contact):
            if now - contact.startedAt > tapMaxDuration {
                reject(.heldTooLong(limit: tapMaxDuration), at: now, alreadyLifted: false)
            }
        case .waitingForSecondTap(let firstLift):
            if now - firstLift > Self.doubleTapTrainingWindow {
                reject(.tooSlow(limit: Self.doubleTapTrainingWindow), at: now, alreadyLifted: true)
            }
        case .waitingForThirdTap(let secondLift):
            if now - secondLift > Self.doubleTapTrainingWindow {
                reject(.tooSlow(limit: Self.doubleTapTrainingWindow), at: now, alreadyLifted: true)
            }
        case .waitingForSwipe(let secondLift, _):
            if now - secondLift > Self.swipeTrainingWindow {
                reject(.tooSlow(limit: Self.swipeTrainingWindow), at: now, alreadyLifted: true)
            }
        case .swiping(_, _, let contact):
            if now - contact.startedAt > maximumSwipeDuration {
                reject(.swipeTooSlow(limit: maximumSwipeDuration), at: now, alreadyLifted: false)
            }
        case .ready:
            break
        }
    }

    private mutating func finishTap(
        number: Int,
        firstLift: TimeInterval?,
        contact: ActiveContact,
        at now: TimeInterval
    ) {
        // Movement is rejected as it happens, so only the time can fail here.
        guard now - contact.startedAt <= tapMaxDuration else {
            reject(.heldTooLong(limit: tapMaxDuration), at: now, alreadyLifted: true)
            return
        }

        if number == 1 {
            firstTripleInterval = nil
            if mode == .singleTapSwipe {
                phase = .waitingForSwipe(secondLift: now, doubleTapInterval: 0)
                instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): swipe quickly, then lift (under 300 ms)."
                return
            }
            phase = .waitingForSecondTap(firstLift: now)
            instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): complete the second tap."
            return
        }

        guard let firstLift else { return }
        let doubleTapInterval = now - firstLift
        guard doubleTapInterval <= Self.doubleTapTrainingWindow else {
            reject(.tooSlow(limit: Self.doubleTapTrainingWindow), at: now, alreadyLifted: true)
            return
        }
        if mode == .tripleTap {
            if number == 2 {
                firstTripleInterval = doubleTapInterval
                phase = .waitingForThirdTap(secondLift: now)
                instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): complete the third tap."
            } else if let firstTripleInterval {
                accept(GestureCalibrationSample(doubleTapInterval: firstTripleInterval, swipeWindow: nil,
                    secondTapInterval: doubleTapInterval), at: now)
            }
        } else if mode == .doubleTap {
            accept(GestureCalibrationSample(doubleTapInterval: doubleTapInterval, swipeWindow: nil), at: now)
        } else {
            phase = .waitingForSwipe(secondLift: now, doubleTapInterval: doubleTapInterval)
            instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): begin the swipe."
        }
    }

    private mutating func finishSwipe(
        secondLift: TimeInterval,
        doubleTapInterval: Double,
        contact: ActiveContact,
        at now: TimeInterval
    ) {
        guard now - contact.startedAt <= maximumSwipeDuration else {
            reject(.swipeTooSlow(limit: maximumSwipeDuration), at: now, alreadyLifted: true)
            return
        }
        let dx = contact.lastX - contact.originX
        let dy = contact.lastY - contact.originY
        guard hypot(dx, dy) >= swipeDistance else {
            reject(.swipeTooShort, at: now, alreadyLifted: true)
            return
        }
        guard SwipeDirection.classify(dx: dx, dy: dy) != nil else {
            reject(.unclearDirection, at: now, alreadyLifted: true)
            return
        }
        accept(GestureCalibrationSample(
            doubleTapInterval: doubleTapInterval,
            swipeWindow: contact.startedAt - secondLift,
            swipeDuration: now - contact.startedAt
        ), at: now)
    }

    private mutating func accept(_ sample: GestureCalibrationSample, at now: TimeInterval) {
        samples.append(sample)
        rejection = nil
        if isComplete {
            instruction = "Calibration complete."
        } else {
            phase = .quiet(since: now)
            instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): lift all fingers and pause."
        }
    }

    private mutating func reject(_ reason: GestureCalibrationRejection, at now: TimeInterval, alreadyLifted: Bool) {
        rejection = reason
        firstTripleInterval = nil
        phase = .quiet(since: alreadyLifted ? now : nil)
        instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): lift all fingers and pause."
    }

    private mutating func setReadyInstruction() {
        instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): \(mode == .singleTapSwipe ? "tap once, then swipe quickly and lift." : mode == .tripleTap ? "tap three times." : "tap twice.")"
    }

    private mutating func setTapInstruction(number: Int) {
        instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): tap \(number) of \(mode == .singleTapSwipe ? 1 : mode == .tripleTap ? 3 : 2)."
    }

    private mutating func setSwipeInstruction() {
        instruction = "Try \(trialNumber) of \(Self.requiredSampleCount): swipe horizontally, vertically, or diagonally, then lift."
    }

    private var trialNumber: Int { min(samples.count + 1, Self.requiredSampleCount) }

    private func makeContact(_ finger: FingerContact, at now: TimeInterval) -> ActiveContact {
        ActiveContact(
            id: finger.id,
            startedAt: now,
            originX: finger.x,
            originY: finger.y,
            lastX: finger.x,
            lastY: finger.y,
            maximumMovement: 0
        )
    }

    private func distance(fromX x1: Double, y y1: Double, toX x2: Double, y y2: Double) -> Double {
        hypot(x2 - x1, y2 - y1)
    }
}

extension ProfileGestures {
    /// Every tap + swipe family, with the settings it uses before it is edited.
    private static let swipeFamilies: [(key: WritableKeyPath<Self, DoubleTapSwipeSettings?>, fallback: DoubleTapSwipeSettings)] = [
        (\.singleTapSwipe, .singleTapDefaults), (\.oneFingerTapTwoFingerSwipe, .singleTapDefaults),
        (\.doubleTapSwipe, DoubleTapSwipeSettings()), (\.twoFingerSingleTapSwipe, .singleTapDefaults),
        (\.twoFingerDoubleTapSwipe, DoubleTapSwipeSettings()),
    ]

    /// Sensitivity is how far a finger must travel before a swipe counts.
    static let swipeSensitivityPresets: [TuningPreset<Self>] = [
        TuningPreset(name: "Low", help: "Needs a long swipe. Fewest accidental swipes.") { $0.withSwipeDistance(100) },
        TuningPreset(name: "Medium", help: "Suits most hands.") { $0.withSwipeDistance(60) },
        TuningPreset(name: "High", help: "A short flick is enough.") { $0.withSwipeDistance(35) },
    ]

    /// The shortest and longest swipe any family currently asks for.
    var swipeDistances: ClosedRange<Double> {
        let distances = Self.swipeFamilies.map { (self[keyPath: $0.key] ?? $0.fallback).resolvedDistance }
        return distances.min()!...distances.max()!
    }

    private func withSwipeDistance(_ distance: Double) -> Self {
        var result = self
        for family in Self.swipeFamilies {
            var settings = self[keyPath: family.key] ?? family.fallback
            guard settings.swipeDistance != distance else { continue }
            settings.swipeDistance = distance
            result[keyPath: family.key] = settings
        }
        return result
    }

    /// Default distance and timing for every family. Assigned actions stay.
    func resettingSwipeRecognition() -> Self {
        var result = self
        for family in Self.swipeFamilies {
            guard var settings = self[keyPath: family.key] else { continue }
            settings.swipeDistance = family.fallback.swipeDistance
            settings.swipeWindow = family.fallback.swipeWindow
            settings.fastSwipeDuration = family.fallback.fastSwipeDuration
            result[keyPath: family.key] = settings
        }
        return result
    }

    func resettingTapRecognition() -> Self {
        let defaults = GestureSettings()
        var result = self
        result.gestures.tapMaxDuration = defaults.tapMaxDuration
        result.gestures.tapMaxMovement = defaults.tapMaxMovement
        result.gestures.keepCursorStillForTaps = defaults.keepCursorStillForTaps
        return result
    }
}
