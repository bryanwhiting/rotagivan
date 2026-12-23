import Foundation
import CoreGraphics

private final class PairPoster: GestureEventPosting {
    var dragging = false
    var taps: [(TapAction, RecordedShortcut?)] = []
    var moves = 0
    var scrolls = 0
    var drags = 0
    func performTap(_ action: TapAction, shortcut: RecordedShortcut?) { taps.append((action, shortcut)) }
    func click(button: CGMouseButton, count: Int) {}
    func move(dx: Double, dy: Double) { if dx != 0 || dy != 0 { moves += 1 } }
    func scroll(dx: Double, dy: Double, momentum: Bool) { scrolls += 1 }
    func beginDrag() { dragging = true; drags += 1 }
    func endDrag() { dragging = false }
}

@MainActor private final class PairFixture {
    let suite = "Rota.PairSwipeTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let store: SettingsStore
    let poster = PairPoster()
    var now = Date(timeIntervalSince1970: 1000)
    var engine: GestureEngine!
    init(single: Bool, double: Bool) {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "migration.rota.v1")
        store = SettingsStore(defaults: defaults)
        store.settings.defaultProfileID = 1
        store.setActiveProfile(1)
        store.foregroundBundleID = "com.apple.finder"
        var taps = store.settings.gestures(for: 1)
        taps.gestures.tapToClick = true
        taps.gestures.tapMaxDuration = 0.25
        taps.gestures.tapMaxMovement = 30
        taps.gestures.doubleTapInterval = 0.3
        taps.gestures.tripleTapFirstInterval = 0.3
        taps.gestures.tripleTapSecondInterval = 0.3
        taps.twoFingerTap = .enter
        taps.twoFingerDoubleTap = .rightClick
        taps.twoFingerTripleTap = TapAction.none
        taps.twoFingerSwipe = nil
        taps.twoFingerSingleTapSwipe = Self.settings(single: true, enabled: single)
        taps.twoFingerDoubleTapSwipe = Self.settings(single: false, enabled: double)
        store.updateGestures(taps, for: 1)
        engine = GestureEngine(store: store, poster: poster, clock: { [unowned self] in now })
    }
    static func settings(single: Bool, enabled: Bool) -> DoubleTapSwipeSettings {
        var result = single ? DoubleTapSwipeSettings.singleTapDefaults : DoubleTapSwipeSettings()
        result.enabled = enabled
        for (i, direction) in SwipeDirection.allCases.enumerated() {
            result[direction] = RecordedShortcut(keyCode: UInt16((single ? 18 : 40) + i), modifiers: 0, keyLabel: direction.title)
        }
        return result
    }
    func send(_ t: Double, dx: Double = 0, dy: Double = 0, count: Int = 2, replacement: Bool = false, confident: Bool = true) {
        now = Date(timeIntervalSince1970: 1000 + t)
        let contacts = (0..<count).map { i in
            FingerContact(id: UInt8(i + (replacement ? 4 : 0)), x: 500 + Double(i) * 200 + dx,
                y: 500 + dy, touching: true, confident: confident)
        }
        engine.process(TrackpadReport(contacts: contacts, buttonDown: false, scanTime: 0), receivedAt: 1000 + t)
    }
    func frame(_ t: Double, _ points: [(Double, Double)] = []) {
        now = Date(timeIntervalSince1970: 1000 + t)
        engine.process(TrackpadReport(contacts: points.enumerated().map {
            FingerContact(id: UInt8($0.offset), x: $0.element.0, y: $0.element.1, touching: true, confident: true)
        }, buttonDown: false, scanTime: UInt16(Int(t * 10_000) % 65_536)), receivedAt: 1000 + t)
    }
    var shortcuts: Int { poster.taps.filter { $0.0 == .shortcut }.count }
    /// Left/right two-finger navigation, as in the built-in browser rule.
    func enableNavigation() {
        var taps = store.activeGestures
        var swipe = DoubleTapSwipeSettings(enabled: true)
        swipe.left = RecordedShortcut(keyCode: 33, modifiers: 0, keyLabel: "[")
        swipe.right = RecordedShortcut(keyCode: 30, modifiers: 0, keyLabel: "]")
        taps.twoFingerSwipe = swipe
        store.updateGestures(taps, for: 1)
    }
    /// Plays 8 ms reports along `path` (centroid travel) and returns the time of the first scroll.
    func play(from start: Double = 0, _ path: [(Double, Double)]) -> Double? {
        var first: Double?
        for (i, d) in path.enumerated() {
            let t = Double(i) * 0.008
            frame(start + t, [(500 + d.0, 500 + d.1), (700 + d.0, 500 + d.1)])
            if first == nil, poster.scrolls > 0 { first = t }
        }
        frame(start + Double(path.count) * 0.008)
        return first
    }
    func tap(_ t: Double) { send(t); send(t + 0.03, count: 0) }
    func finish() { engine.reset(); defaults.removePersistentDomain(forName: suite) }
}

@main struct TwoFingerTapSwipeTests {
    @MainActor private static func check(single: Bool = true, double: Bool = true, _ body: (PairFixture) throws -> Void) rethrows {
        let f = PairFixture(single: single, double: double)
        defer { f.finish() }
        try body(f)
    }
    @MainActor static func main() throws {
        let vectors: [(SwipeDirection, Double, Double)] = [
            (.up, 0, -100), (.down, 0, 100), (.left, -100, 0), (.right, 100, 0),
            (.topLeft, -100, -100), (.topRight, 100, -100), (.bottomLeft, -100, 100), (.bottomRight, 100, 100)
        ]
        for single in [false, true] {
            for (direction, dx, dy) in vectors {
                check { f in
                    f.tap(0)
                    if !single { f.tap(0.10) }
                    f.send(0.20, count: 1) // Fingers land on adjacent reports.
                    f.send(0.21)
                    f.send(0.25, dx: dx, dy: dy)
                    f.send(0.27, dx: dx, dy: dy, count: 1)
                    precondition(f.poster.taps.isEmpty, "Wait for both fingers to lift")
                    f.send(0.29, count: 0)
                    let settings = single ? f.store.activeGestures.twoFingerSingleTapSwipe! : f.store.activeGestures.twoFingerDoubleTapSwipe!
                    precondition(f.poster.taps.count == 1 && f.poster.taps[0].1 == settings[direction], "Correct two-finger direction and tap count")
                    f.send(1, count: 0)
                    precondition(f.poster.taps.count == 1 && f.poster.scrolls == 0 && f.poster.moves == 0 && f.poster.drags == 0)
                }
            }
        }
        // Each gesture also works when the other variant is disabled.
        for single in [false, true] {
            check(single: single, double: !single) { f in
                f.tap(0); if !single { f.tap(0.1) }
                f.send(0.2); f.send(0.24, dx: 100); f.send(0.27, count: 0)
                precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .shortcut)
            }
        }
        check { f in
            f.tap(0); f.send(1, count: 0)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .enter, "Lone tap fallback")
        }
        check { f in
            f.tap(0); f.tap(0.1); f.send(1, count: 0)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .rightClick, "Double tap fallback")
        }
        check(single: true, double: false) { f in
            f.tap(0); f.tap(0.1)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .rightClick)
        }
        check(single: true, double: false) { f in
            f.tap(0); f.send(0.1); f.send(0.3, count: 0)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .rightClick, "Stationary second tap uses tap duration, not quick-swipe duration")
        }
        check { f in
            f.store.foregroundBundleID = "com.google.Chrome"
            f.tap(0); f.send(0.1); f.send(0.14, dx: 100); f.send(0.17, count: 0)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].1 == f.store.activeGestures.twoFingerSingleTapSwipe!.right,
                "Tap/swipe takes precedence over plain Chrome navigation")
        }
        check { f in
            f.send(0, count: 1); f.send(0.01); f.send(0.025, count: 1); f.send(0.03, count: 0)
            f.send(0.1); f.send(0.14, dy: 100); f.send(0.17, count: 0)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .shortcut, "Staggered initial tap")
        }
        check { f in
            f.tap(0)
            f.now = Date(timeIntervalSince1970: 1001)
            RunLoop.main.run(until: Date().addingTimeInterval(0.85))
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .enter, "Idle timer releases the tap without a HID report")
        }
        check { f in
            var taps = f.store.activeGestures; taps.twoFingerTripleTap = .tripleLeftClick
            f.store.updateGestures(taps, for: 1)
            f.tap(0); f.tap(0.1); f.tap(0.2)
            precondition(f.poster.taps.count == 1 && f.poster.taps[0].0 == .tripleLeftClick, "Triple tap is not swallowed")
        }
        for scenario in 0..<7 {
            check { f in
                f.tap(0); f.send(0.10)
                switch scenario {
                case 0: f.send(0.4, dy: 100) // Too slow for quick swipe.
                case 1: f.send(0.12, dx: 100, count: 3)
                case 2: f.send(0.12, dx: 100, replacement: true)
                case 3: f.send(0.12, dx: 100, confident: false)
                case 4: f.engine.reset()
                case 5: f.store.settings.enabled = false
                default:
                    var taps = f.store.settings.gestures(for: 1)
                    taps.twoFingerSingleTapSwipe!.swipeDistance = 150
                    f.store.updateGestures(taps, for: 1)
                }
                f.send(0.45, count: 0); f.send(1, count: 0)
                precondition(f.poster.taps.isEmpty && f.poster.scrolls == 0 && f.poster.drags == 0, "Invalid sequence must cancel, not leak a tap or scroll")
            }
        }
        check { f in
            f.send(0); f.send(0.04, dy: 50); f.send(0.08, dy: 100); f.send(0.1, count: 0)
            precondition(f.poster.scrolls > 0 && f.poster.taps.isEmpty, "Ordinary two-finger scrolling remains available")
        }
        check { f in
            var opens = 0
            f.engine.onAppExplorer = { opens += 1 }
            var taps = f.store.activeGestures
            taps.twoFingerSingleTapSwipe!.setAction(.appExplorer, for: .down)
            f.store.updateGestures(taps, for: 1)
            f.tap(0); f.send(0.1); f.send(0.14, dy: 100); f.send(0.17, count: 0); f.send(1, count: 0)
            precondition(opens == 1 && f.poster.taps.isEmpty)
        }
        try check { f in
            let original = f.store.settings.gestures(for: 1)
            let inherited = f.store.settings.effectiveGestures(for: 2)
            precondition(inherited.twoFingerSingleTapSwipe == original.twoFingerSingleTapSwipe)
            precondition(inherited.twoFingerDoubleTapSwipe == original.twoFingerDoubleTapSwipe)
            let restored = try JSONDecoder().decode(ProfileGestures.self, from: JSONEncoder().encode(original))
            precondition(restored == original)
            let rule = AppGestureOverride(bundleID: "test", name: "Test", bindings: [
                AppGestureBinding(trigger: .twoSingleDown, action: .appExplorer),
                AppGestureBinding(trigger: .twoDoubleTopLeft, action: .shortcut, shortcut: original.twoFingerDoubleTapSwipe!.left)
            ])
            let overridden = rule.applying(to: original)
            precondition(overridden.twoFingerSingleTapSwipe!.action(for: .down) == .appExplorer)
            precondition(overridden.twoFingerDoubleTapSwipe!.topLeft == original.twoFingerDoubleTapSwipe!.left)
        }
        print("Two-finger tap/swipe passed: all eight directions, both tap counts, staggered contacts, tap fallbacks, cancellation, ordinary scrolling, App Explorer, overrides, inheritance and persistence.")
        checkLatencyAndAccuracy()
    }

    @MainActor private static func checkLatencyAndAccuracy() {
        // Sensor noise and landing roll, repeatable between runs.
        var seed: UInt64 = 42
        func noise(_ size: Double) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 33) / Double(UInt32.max >> 1) * 2 - 1) * size
        }
        func path(_ frames: Int, speed: Double, degrees: Double, roll: (Double, Double) = (0, 0)) -> [(Double, Double)] {
            let r = degrees * .pi / 180
            return (0..<frames).map { i in
                let settle = min(1, Double(i) / 3), move = Double(max(0, i - 3)) * speed
                return (roll.0 * settle + cos(r) * move + (i == 0 ? 0 : noise(1.5)),
                        roll.1 * settle + sin(r) * move + (i == 0 ? 0 : noise(1.5)))
            }
        }

        check(single: false, double: false) { f in
            f.enableNavigation()
            let first = f.play((0..<40).map { (0, Double($0) * 10) })
            precondition(first == 0.032, "Straight scrolling starts on the first report past the tap radius")
        }
        check(single: false, double: false) { f in
            f.enableNavigation()
            let first = f.play([(0, 0), (7, 0), (14, 1)] + (1..<45).map { (14, 1 + Double($0) * 10) })
            precondition(first != nil && first! <= 0.05, "A sideways landing must not hold back a vertical scroll")
        }
        var swipes = 0, falseSwipes = 0, missedScrolls = 0, scrolls = 0
        for trial in 0..<120 {
            check(single: false, double: false) { f in
                f.enableNavigation()
                let left = trial % 2 == 0
                _ = f.play(path(20, speed: [8, 12, 18][trial % 3], degrees: (left ? 180 : 0) + noise(15), roll: (noise(9), noise(16))))
                if f.poster.taps.count == 1, f.poster.taps[0].1?.keyCode == (left ? 33 : 30) { swipes += 1 }
            }
            check(single: false, double: false) { f in
                f.enableNavigation()
                scrolls += 1
                let first = f.play(path(45, speed: [3, 6, 12, 20][trial % 4], degrees: (trial % 2 == 0 ? 90 : 270) + noise(20), roll: (noise(16), noise(9))))
                falseSwipes += f.shortcuts
                if first == nil { missedScrolls += 1 }
            }
        }
        print("Two-finger navigation: \(swipes)/120 swipes, \(falseSwipes)/\(scrolls) scrolls misread, \(missedScrolls) scrolls lost.")
        precondition(swipes == 120 && falseSwipes == 0 && missedScrolls == 0, "\(swipes) swipes, \(falseSwipes) misread, \(missedScrolls) lost")

        // Slow sideways scrolling and pinching stay native, alone or after a tap.
        for afterTap in [false, true] {
            check(single: afterTap, double: afterTap) { f in
                f.enableNavigation()
                if afterTap { f.tap(0) }
                _ = f.play(from: 0.1, path(80, speed: 1.5, degrees: 0))
                precondition(f.shortcuts == 0, "Slow horizontal scrolling is not a swipe")
            }
            for axis in stride(from: 0.0, to: 180, by: 30) {
                for speed in [-9.0, -4, 4, 9] {
                    for drift in [-3.0, 0, 3] {
                        check(single: afterTap, double: afterTap) { f in
                            f.enableNavigation()
                            if afterTap { f.tap(0) }
                            let r = axis * .pi / 180
                            for i in 0..<18 {
                                let spread = 200 + Double(i) * speed, x = 900 + Double(i) * drift
                                f.frame(0.1 + Double(i) * 0.008, [
                                    (x + cos(r) * spread + noise(1.5), 900 + sin(r) * spread + noise(1.5)),
                                    (x - cos(r) * spread + noise(1.5), 900 - sin(r) * spread + noise(1.5))])
                            }
                            f.frame(0.25)
                            precondition(f.shortcuts == 0, "Pinching never fires a swipe")
                        }
                    }
                }
            }
        }

        // With no multi-tap assigned, only the swipe window delays the tap.
        check(single: true, double: false) { f in
            var taps = f.store.activeGestures
            taps.twoFingerDoubleTap = TapAction.none
            taps.gestures.doubleTapInterval = 0.6
            f.store.updateGestures(taps, for: 1)
            f.tap(0)
            f.now = Date(timeIntervalSince1970: 1000.3)
            let began = Date()
            while f.poster.taps.isEmpty, Date().timeIntervalSince(began) < 1 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            let waited = Date().timeIntervalSince(began)
            print("Two-finger tap with only a swipe assigned ran after \(Int(waited * 1000)) ms.")
            precondition(f.poster.taps.map { $0.0 } == [.enter] && waited < 0.55, "Wait for the 200 ms swipe window, not the 600 ms multi-tap one")
        }
        check(single: true, double: false) { f in
            var taps = f.store.activeGestures
            taps.twoFingerDoubleTap = TapAction.none
            f.store.updateGestures(taps, for: 1)
            f.tap(0); f.send(0.20); f.send(0.26, count: 0)
            precondition(f.poster.taps.map { $0.0 } == [.enter, .enter], "A second tap landing in the window is not swallowed")
        }
        for single in [false, true] {
            check(single: single, double: !single) { f in
                f.tap(0); if !single { f.tap(0.1) }
                for i in 0..<20 { f.frame(0.2 + Double(i) * 0.008, [(500 + Double(i) * 6, 500)]) }
                f.frame(0.37)
                precondition(f.poster.taps.map { $0.0 } == [single ? .enter : .rightClick] && f.poster.moves > 0,
                    "Moving the pointer after a two-finger tap keeps the tap and the cursor")
            }
        }
        print("Two-finger latency and accuracy passed: scroll start, landing roll, slow scrolling, pinching, tap wait and pointer hand-back.")
    }
}
