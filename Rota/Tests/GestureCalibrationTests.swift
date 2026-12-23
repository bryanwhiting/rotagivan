import Foundation

@main
struct GestureCalibrationTests {
    private static let epsilon = 0.000_000_1

    static func main() {
        testDoubleTapMedianAndTiming()
        testTripleTap()
        testSingleTapSwipe()
        testSwipeMedianAndTiming()
        testRejectedTapInputsAndRecovery()
        testRejectedSwipeInputs()
        testInitialLiftContinuousContactAndInstructions()
        testTimeoutTicks()
        testLearnedLimits()
        testRejectionReasons()
        testSwipeSensitivity()
        print("Passed gesture calibration medians, timing, rejection, quiet-gap, timeout, and completion checks.")
    }

    private static func testLearnedLimits() {
        typealias T = GestureCalibrationThreshold
        // Every try that taught the limit must fit it. The median missed the slower half.
        let natural = [0.15, 0.21, 0.17, 0.19, 0.18]
        let limit = T.limit(for: natural, in: T.tapInterval)!
        precondition(natural.allSatisfy { $0 <= limit } && natural.filter { $0 <= T.median(natural)! }.count == 3)
        // One hesitant try must not stretch it: compare with the same tries without it.
        let hesitant = T.limit(for: [0.15, 0.55, 0.17, 0.19, 0.18], in: T.tapInterval)!
        precondition(hesitant < 0.30, "One slow try gave \(hesitant)")
        // Identical tries still get room, and results stay whole ms inside the engine's range.
        precondition(close(T.limit(for: Array(repeating: 0.2, count: 5), in: T.tapInterval), 0.26))
        precondition(T.limit(for: Array(repeating: 0.59, count: 5), in: T.tapInterval) == 0.6)
        precondition(T.limit(for: Array(repeating: 0.01, count: 5), in: T.tapInterval) == 0.05)
        precondition(T.limit(for: [], in: T.tapInterval) == nil)
        // A repeatable stand-in for real use: people whose timing varies by about 15%.
        var state: UInt64 = 42
        func uniform() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 11) + 0.5) / Double(1 << 53)
        }
        func gap() -> Double { 0.18 * exp(0.15 * sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform())) }
        var recognized = 0, oldRule = 0
        for _ in 0..<1_000 {
            let tries = (0..<5).map { _ in gap() }
            let learned = T.limit(for: tries, in: T.tapInterval)!, median = T.median(tries)!
            for _ in 0..<20 { let next = gap(); if next <= learned { recognized += 1 }; if next <= median { oldRule += 1 } }
        }
        precondition(recognized > 18_600 && oldRule < 11_000, "Recognized \(recognized), median rule \(oldRule) of 20000")
        print("Learned limits from 5 tries: \(recognized / 200)% of later gestures fit; the median alone fits \(oldRule / 200)%.")
    }

    private static func testRejectionReasons() {
        func reason(_ mode: GestureCalibrationMode = .doubleTap,
                    _ attempt: (inout GestureCalibrationRecorder) -> Void) -> GestureCalibrationRejection? {
            var recorder = makeRecorder(mode)
            arm(&recorder, at: 0)
            attempt(&recorder)
            precondition(recorder.samples.isEmpty)
            let result = recorder.rejection
            recorder.process(emptyReport, at: 5); recorder.tick(at: 6)
            precondition(recorder.rejection == result, "The reason stays readable while preparing the next try")
            if mode == .doubleTap {
                performDoubleTap(&recorder, start: 6.1, interval: 0.2)
                precondition(recorder.samples.count == 1 && recorder.rejection == nil, "A good try clears it")
            }
            return result
        }
        func touch(_ r: inout GestureCalibrationRecorder, _ t: Double, x: Double = 500, y: Double = 500) {
            r.process(report([(0, x, y, true)]), at: t)
        }
        precondition(reason { touch(&$0, 1); $0.tick(at: 1.3) } == .heldTooLong(limit: 0.2))
        precondition(reason { touch(&$0, 1); touch(&$0, 1.02, x: 520) } == .movedDuringTap)
        precondition(reason { $0.process(report([(0, 500, 500, true), (1, 600, 500, true)]), at: 1) } == .extraFinger)
        precondition(reason { $0.process(report([(0, 500, 500, true)], buttonDown: true), at: 1) } == .buttonPressed)
        precondition(reason { $0.process(report([(0, 500, 500, false)]), at: 1) } == .unclearTouch)
        // 0.7 s apart is slower than the engine's longest setting, so it can never be learned.
        precondition(reason { performDoubleTap(&$0, start: 1, interval: 0.7) } == .tooSlow(limit: 0.6))
        precondition(reason { touch(&$0, 1); $0.process(emptyReport, at: 1.04); $0.tick(at: 1.7) } == .tooSlow(limit: 0.6))
        precondition(reason(.doubleTapSwipe) { performSwipe(&$0, start: 1, interval: 0.2, window: 0.25, dx: 30) } == .swipeTooShort)
        precondition(reason(.doubleTapSwipe) { performSwipe(&$0, start: 1, interval: 0.2, window: 0.25, dx: 100, dy: 41.421356) } == .unclearDirection)
        precondition(reason(.doubleTapSwipe) { performSwipe(&$0, start: 1, interval: 0.2, window: 0.9) } == .tooSlow(limit: 0.8))
        precondition(reason(.singleTapSwipe) {
            touch(&$0, 1); $0.process(emptyReport, at: 1.04); touch(&$0, 1.1); $0.tick(at: 1.45)
        } == .swipeTooSlow(limit: 0.3))
        var early = makeRecorder(.doubleTap)
        early.process(emptyReport, at: 0)
        touch(&early, 0.2)
        precondition(early.rejection == .tooSoon)
        print("Rejected tries name their cause, keep it until a good try, and never count.")
    }

    private static func testSwipeSensitivity() {
        let shortcut = RecordedShortcut(keyCode: 64, modifiers: 0, keyLabel: "F17")
        var gestures = ProfileGestures(gestures: GestureSettings(), oneFingerTap: .leftClick, twoFingerTap: .enter)
        let presets = ProfileGestures.swipeSensitivityPresets
        func current(_ value: ProfileGestures) -> [String] { presets.filter { $0.matches(value) }.map(\.name) }
        precondition(current(gestures) == ["Medium"] && presets[1].apply(gestures) == gestures, "Defaults are Medium, unwritten")
        gestures.doubleTapSwipe = DoubleTapSwipeSettings(enabled: true, swipeWindow: 0.5, swipeDistance: 77, left: shortcut)
        precondition(current(gestures).isEmpty && gestures.swipeDistances == 60...77, "Mixed distances are Custom")
        for (preset, distance) in zip(presets, [100.0, 60, 35]) {
            let tuned = preset.apply(gestures)
            precondition(current(tuned) == [preset.name] && tuned.swipeDistances == distance...distance)
            precondition(tuned.doubleTapSwipe?.left == shortcut && tuned.doubleTapSwipe?.enabled == true && tuned.doubleTapSwipe?.swipeWindow == 0.5)
            precondition(tuned.twoFingerSingleTapSwipe?.enabled != true, "Sensitivity never turns a gesture on")
        }
        let reset = gestures.resettingSwipeRecognition()
        precondition(reset.doubleTapSwipe == DoubleTapSwipeSettings(enabled: true, left: shortcut) && current(reset) == ["Medium"])
        gestures.gestures.tapMaxDuration = 0.4; gestures.gestures.tapMaxMovement = 90
        precondition(gestures.resettingTapRecognition().gestures == GestureSettings())
        print("Swipe sensitivity presets cover every family and keep actions, timing and enablement.")
    }

    private static func testTripleTap() {
        var recorder = makeRecorder(.tripleTap)
        arm(&recorder, at: 0)
        for index in 0..<5 {
            let start = 1.0 + Double(index) * 3
            let first = 0.10 + Double(index) * 0.01
            let second = 0.20 + Double(index) * 0.01
            let secondLift = performDoubleTap(&recorder, start: start, interval: first)
            precondition(recorder.samples.count == index, "Two taps cannot complete a triple-tap attempt")
            recorder.process(report([(0, 800, 800, true)]), at: secondLift + second - 0.03)
            recorder.process(emptyReport, at: secondLift + second)
            precondition(recorder.samples.count == index + 1)
        }
        precondition(recorder.isComplete)
        precondition(close(recorder.medianDoubleTapInterval, 0.12))
        precondition(close(recorder.medianSecondTapInterval, 0.22))
        let learned = recorder.timings(updating: TapCalibrationSettings(doubleTapInterval: 0.4))!
        precondition(close(learned.tripleTapFirstInterval, 0.164) && close(learned.tripleTapSecondInterval, 0.286))
        precondition(learned.doubleTapInterval == 0.4, "Triple-tap practice leaves the double-tap limit alone")
        precondition(recorder.medianSwipeWindow == nil)
        for invalid in 0..<3 {
            var rejected = makeRecorder(.tripleTap)
            arm(&rejected, at: 0)
            let lift = performDoubleTap(&rejected, start: 1, interval: 0.15)
            if invalid == 0 { rejected.tick(at: lift + 1.6) }
            else {
                rejected.process(report([(0,500,500,true)]), at: lift + 0.1)
                if invalid == 1 { rejected.tick(at: lift + 0.4) }
                else { rejected.process(report([(0,600,500,true)]), at: lift + 0.15) }
                rejected.process(emptyReport, at: lift + 0.45)
            }
            precondition(rejected.samples.isEmpty, "Reject timed-out, held or moving third taps")
        }
        print("Triple calibration passed: independent gaps, no partial samples, timeout/hold/movement rejection.")
    }

    private static func testDoubleTapMedianAndTiming() {
        var recorder = makeRecorder(.doubleTap)
        arm(&recorder, at: 0)
        let intervals = [0.20, 0.11, 0.18, 0.12, 0.17]
        var start = 1.0

        for interval in intervals {
            let end = performDoubleTap(&recorder, start: start, interval: interval)
            if !recorder.isComplete {
                recorder.tick(at: end + 0.71)
            }
            start = end + 0.8
        }

        precondition(recorder.isComplete)
        precondition(recorder.samples.count == 5)
        precondition(close(recorder.medianDoubleTapInterval, 0.17))
        precondition(recorder.medianSwipeWindow == nil)
        for (sample, expected) in zip(recorder.samples, intervals) {
            precondition(close(sample.doubleTapInterval, expected))
            precondition(sample.swipeWindow == nil)
        }

        let completedSamples = recorder.samples
        let completedInstruction = recorder.instruction
        _ = performDoubleTap(&recorder, start: start, interval: 0.3)
        recorder.tick(at: start + 10)
        precondition(recorder.samples == completedSamples)
        precondition(recorder.instruction == completedInstruction)
    }

    private static func testSingleTapSwipe() {
        var recorder = makeRecorder(.singleTapSwipe)
        arm(&recorder, at: 0)
        for index in 0..<5 {
            let t = 1.0 + Double(index) * 2
            let gap = 0.10 + Double(index) * 0.01
            let duration = 0.08 + Double(index) * 0.01
            recorder.process(report([(0,500,500,true)]), at: t)
            recorder.process(emptyReport, at: t + 0.03)
            let start = t + 0.03 + gap
            recorder.process(report([(0,800,800,true)]), at: start)
            recorder.process(report([(0,900,800,true)]), at: start + 0.04)
            recorder.process(emptyReport, at: start + duration)
            precondition(recorder.samples.count == index + 1)
        }
        precondition(recorder.isComplete && close(recorder.medianSwipeWindow, 0.12))
        precondition(close(recorder.medianSwipeDuration, 0.10))
        for invalid in 0..<4 {
            var rejected = makeRecorder(.singleTapSwipe)
            arm(&rejected, at: 0)
            rejected.process(report([(0,500,500,true)]), at: 1)
            rejected.process(emptyReport, at: 1.03)
            rejected.process(report([(0,500,500,true)]), at: 1.10)
            let x: Double = invalid == 1 ? 510 : (invalid == 2 ? 1100 : 600)
            rejected.process(report([(0,x,500,invalid != 3)]), at: 1.14)
            rejected.process(emptyReport, at: invalid == 0 ? 1.5 : 1.2)
            precondition(rejected.samples.isEmpty, "Reject slow holds, undersized swipes, jumps, and uncertain contacts")
        }
    }

    private static func testSwipeMedianAndTiming() {
        var recorder = makeRecorder(.doubleTapSwipe)
        arm(&recorder, at: 0)
        let intervals = [0.14, 0.22, 0.16, 0.20, 0.18]
        let windows = [0.30, 0.21, 0.29, 0.22, 0.28]
        let vectors: [(Double, Double)] = [
            (80, 0), (80, 80), (0, 80), (-80, 80),
            (-80, 0), (-80, -80), (0, -80), (80, -80),
            (80, 0), (80, 80),
        ]
        var start = 1.0

        for index in intervals.indices {
            let end = performSwipe(&recorder, start: start, interval: intervals[index], window: windows[index],
                dx: vectors[index].0, dy: vectors[index].1)
            if !recorder.isComplete {
                recorder.tick(at: end + 0.71)
            }
            start = end + 0.8
        }

        precondition(recorder.isComplete)
        precondition(close(recorder.medianDoubleTapInterval, 0.18))
        precondition(close(recorder.medianSwipeWindow, 0.28))
        for index in recorder.samples.indices {
            precondition(close(recorder.samples[index].doubleTapInterval, intervals[index]))
            precondition(close(recorder.samples[index].swipeWindow, windows[index]))
        }
    }

    private static func testRejectedTapInputsAndRecovery() {
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true), (1, 520, 500, true)]), at: time)
            return (time + 0.01, true)
        }
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, false)]), at: time)
            return (time + 0.01, true)
        }
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true)], buttonDown: true), at: time)
            return (time + 0.01, true)
        }
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true)]), at: time)
            recorder.process(report([(0, 520, 500, true)]), at: time + 0.02)
            return (time + 0.03, true)
        }
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true)]), at: time)
            recorder.process(report([(0, 900, 500, true)]), at: time + 0.02)
            return (time + 0.03, true)
        }
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true)]), at: time)
            recorder.tick(at: time + 0.21)
            return (time + 0.22, true)
        }

        // A held second contact is invalid, not a completed double tap.
        assertRejectedTapAttempt { recorder, time in
            recorder.process(report([(0, 500, 500, true)]), at: time)
            recorder.process(emptyReport, at: time + 0.04)
            recorder.process(report([(0, 500, 500, true)]), at: time + 0.10)
            recorder.tick(at: time + 0.31)
            return (time + 0.32, true)
        }
    }

    private static func testRejectedSwipeInputs() {
        // Short motion does not qualify as a swipe.
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 530, 500, true)]), at: secondLift + 0.24)
            recorder.process(emptyReport, at: secondLift + 0.27)
            return (secondLift + 0.27, false)
        }

        // A sector boundary, sensor jump, multifinger, unconfident, and button input reject.
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 600, 541.421356, true)]), at: secondLift + 0.24)
            recorder.process(emptyReport, at: secondLift + 0.27)
            return (secondLift + 0.27, false)
        }
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 900, 500, true)]), at: secondLift + 0.24)
            return (secondLift + 0.25, true)
        }
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 570, 500, true), (1, 550, 520, true)]), at: secondLift + 0.24)
            return (secondLift + 0.25, true)
        }
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 570, 500, false)]), at: secondLift + 0.24)
            return (secondLift + 0.25, true)
        }
        assertRejectedSwipeAttempt { recorder, time in
            let secondLift = performDoubleTapLeadIn(&recorder, start: time, interval: 0.16)
            recorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
            recorder.process(report([(0, 570, 500, true)], buttonDown: true), at: secondLift + 0.24)
            return (secondLift + 0.25, true)
        }
    }

    private static func testInitialLiftContinuousContactAndInstructions() {
        var recorder = makeRecorder(.doubleTap)
        recorder.process(report([(0, 500, 500, true)]), at: 0)
        recorder.process(report([(0, 500, 500, true)]), at: 1.0)
        recorder.process(emptyReport, at: 1.1)
        recorder.process(report([(0, 500, 500, true)]), at: 1.7) // Only 0.6 seconds quiet.
        recorder.process(emptyReport, at: 1.71)
        precondition(recorder.samples.isEmpty)

        recorder.tick(at: 2.42)
        recorder.process(report([(0, 500, 500, true)]), at: 2.5)
        let tapInstruction = recorder.instruction
        recorder.process(report([(0, 503, 500, true)]), at: 2.52)
        precondition(recorder.instruction == tapInstruction)
        recorder.process(emptyReport, at: 2.54)
        recorder.process(report([(0, 500, 500, true)]), at: 2.62)
        recorder.process(emptyReport, at: 2.70)
        precondition(recorder.samples.count == 1)

        var swipeRecorder = makeRecorder(.doubleTapSwipe)
        arm(&swipeRecorder, at: 0)
        let secondLift = performDoubleTapLeadIn(&swipeRecorder, start: 1, interval: 0.15)
        swipeRecorder.process(report([(0, 500, 500, true)]), at: secondLift + 0.2)
        let swipeInstruction = swipeRecorder.instruction
        precondition(swipeInstruction.contains("horizontally, vertically, or diagonally"))
        swipeRecorder.process(report([(0, 570, 500, true)]), at: secondLift + 0.25)
        precondition(swipeRecorder.instruction == swipeInstruction)
    }

    private static func testTimeoutTicks() {
        var doubleRecorder = makeRecorder(.doubleTap)
        arm(&doubleRecorder, at: 0)
        doubleRecorder.process(report([(0, 500, 500, true)]), at: 1)
        doubleRecorder.process(emptyReport, at: 1.04)
        doubleRecorder.tick(at: 2.55)
        precondition(doubleRecorder.samples.isEmpty)
        doubleRecorder.tick(at: 3.26)
        _ = performDoubleTap(&doubleRecorder, start: 3.3, interval: 0.2)
        precondition(doubleRecorder.samples.count == 1)

        var swipeRecorder = makeRecorder(.doubleTapSwipe)
        arm(&swipeRecorder, at: 0)
        let secondLift = performDoubleTapLeadIn(&swipeRecorder, start: 1, interval: 0.2)
        swipeRecorder.tick(at: secondLift + 1.51)
        precondition(swipeRecorder.samples.isEmpty)

        // Once the third contact begins, its own 0.7-second deadline is timed.
        swipeRecorder.tick(at: secondLift + 2.22)
        let recoveredSecondLift = performDoubleTapLeadIn(&swipeRecorder, start: secondLift + 2.3, interval: 0.2)
        swipeRecorder.process(report([(0, 500, 500, true)]), at: recoveredSecondLift + 0.2)
        swipeRecorder.tick(at: recoveredSecondLift + 0.91)
        swipeRecorder.process(emptyReport, at: recoveredSecondLift + 0.92)
        precondition(swipeRecorder.samples.isEmpty)
    }

    private static func assertRejectedTapAttempt(
        _ attempt: (inout GestureCalibrationRecorder, Double) -> (time: Double, needsLift: Bool)
    ) {
        var recorder = makeRecorder(.doubleTap)
        arm(&recorder, at: 0)
        let outcome = attempt(&recorder, 1)
        precondition(recorder.samples.isEmpty)
        if outcome.needsLift {
            recorder.process(emptyReport, at: outcome.time)
        }
        recorder.tick(at: outcome.time + 0.71)
        _ = performDoubleTap(&recorder, start: outcome.time + 0.8, interval: 0.2)
        precondition(recorder.samples.count == 1)
    }

    private static func assertRejectedSwipeAttempt(
        _ attempt: (inout GestureCalibrationRecorder, Double) -> (time: Double, needsLift: Bool)
    ) {
        var recorder = makeRecorder(.doubleTapSwipe)
        arm(&recorder, at: 0)
        let outcome = attempt(&recorder, 1)
        precondition(recorder.samples.isEmpty)
        if outcome.needsLift {
            recorder.process(emptyReport, at: outcome.time)
        }
        recorder.tick(at: outcome.time + 0.71)
        _ = performSwipe(&recorder, start: outcome.time + 0.8, interval: 0.2, window: 0.25)
        precondition(recorder.samples.count == 1)
    }

    private static func makeRecorder(_ mode: GestureCalibrationMode) -> GestureCalibrationRecorder {
        GestureCalibrationRecorder(mode: mode, tapMaxDuration: 0.2, tapMaxMovement: 12, swipeDistance: 60)
    }

    private static func arm(_ recorder: inout GestureCalibrationRecorder, at time: Double) {
        recorder.process(emptyReport, at: time)
        recorder.tick(at: time + 0.7)
    }

    @discardableResult
    private static func performDoubleTap(
        _ recorder: inout GestureCalibrationRecorder,
        start: Double,
        interval: Double
    ) -> Double {
        let secondLift = performDoubleTapLeadIn(&recorder, start: start, interval: interval)
        return secondLift
    }

    @discardableResult
    private static func performDoubleTapLeadIn(
        _ recorder: inout GestureCalibrationRecorder,
        start: Double,
        interval: Double
    ) -> Double {
        let firstLift = start + 0.04
        let secondLift = firstLift + interval
        recorder.process(report([(0, 500, 500, true)]), at: start)
        recorder.process(emptyReport, at: firstLift)
        recorder.process(report([(0, 500, 500, true)]), at: secondLift - 0.04)
        recorder.process(emptyReport, at: secondLift)
        return secondLift
    }

    @discardableResult
    private static func performSwipe(
        _ recorder: inout GestureCalibrationRecorder,
        start: Double,
        interval: Double,
        window: Double,
        dx: Double = 80,
        dy: Double = 0
    ) -> Double {
        let secondLift = performDoubleTapLeadIn(&recorder, start: start, interval: interval)
        let swipeStart = secondLift + window
        recorder.process(report([(0, 500, 500, true)]), at: swipeStart)
        recorder.process(report([(0, 500 + dx, 500 + dy, true)]), at: swipeStart + 0.05)
        recorder.process(emptyReport, at: swipeStart + 0.08)
        return swipeStart + 0.08
    }

    private static var emptyReport: TrackpadReport {
        TrackpadReport(contacts: [], buttonDown: false, scanTime: 0)
    }

    private static func report(
        _ contacts: [(id: UInt8, x: Double, y: Double, confident: Bool)],
        buttonDown: Bool = false
    ) -> TrackpadReport {
        TrackpadReport(
            contacts: contacts.map {
                FingerContact(id: $0.id, x: $0.x, y: $0.y, touching: true, confident: $0.confident)
            },
            buttonDown: buttonDown,
            scanTime: 0
        )
    }

    private static func close(_ actual: Double?, _ expected: Double) -> Bool {
        guard let actual else { return false }
        return abs(actual - expected) < epsilon
    }
}
