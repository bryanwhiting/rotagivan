import Foundation

@main
struct CursorResponseTests {
    static func close(_ a: Double, _ b: Double, _ message: String, tolerance: Double = 0.000001) {
        precondition(abs(a-b) < tolerance, "\(message): \(a) != \(b)")
    }

    static func main() throws {
        var handTuned = CursorResponse.balanced
        handTuned.smoothing = 62; handTuned.fastRelease = 0.19; handTuned.fineGain = 0.5
        precondition(!CursorResponse.presets.contains { $0.matches(handTuned) }, "Hand tuning shows as Custom")
        for (index, preset) in CursorResponse.presets.enumerated() {
            let curve = preset.apply(handTuned)
            precondition(curve == curve.sanitized && curve.smoothing == 62 && curve.fastRelease == 0.19,
                "\(preset.name) is in range and keeps smoothing and falloff")
            precondition(CursorResponse.presets.indices.filter { CursorResponse.presets[$0].matches(curve) } == [index])
        }
        precondition(CursorResponse.presets[1].matches(.balanced), "Reset lands on Medium")
        handTuned.fastGain = handTuned.fineGain
        precondition(CursorResponse.presets[3].matches(handTuned), "Any constant speed is Linear")
        let speedScale = SettingsScale.cursorGain
        close(speedScale.value(for: 0), 0, "Speed zero remains stopped")
        close(speedScale.value(for: 100), CursorResponse.maximumGain, "Top speed unchanged")
        close(speedScale.value(for: -10), 0, "Speed below range clamps")
        close(speedScale.value(for: 110), CursorResponse.maximumGain, "Speed above range clamps")
        close(speedScale.value(for: .nan), 0, "Invalid scale input stays finite")
        close(speedScale.value(for: .infinity), CursorResponse.maximumGain, "Infinite scale input clamps")
        close(speedScale.percentage(for: .nan), 0, "Invalid gain stays finite")
        close(speedScale.percentage(for: .infinity), 100, "Infinite gain clamps")
        var previousGain = -1.0
        for tick in 0...1000 {
            let percent = Double(tick) / 10
            let gain = speedScale.value(for: percent)
            precondition(gain > previousGain, "Precision taper must stay strictly increasing")
            close(speedScale.percentage(for: gain), percent, "Decimal control roundtrip", tolerance: 1e-10)
            previousGain = gain
        }
        let lowStep = speedScale.value(for: 12) - speedScale.value(for: 10)
        let highStep = speedScale.value(for: 92) - speedScale.value(for: 90)
        precondition(lowStep < highStep / 20, "Low speeds get much finer increments than high speeds")
        precondition(lowStep < CursorResponse.maximumGain * 0.02 / 8, "10 to 12 is over eight times finer than before")
        // Re-label the user's saved gains without modifying their response.
        for savedGain in [0, 0.18, 0.3249357476635514, 0.336, 1.15, 1.813945007911339, CursorResponse.maximumGain] {
            let percent = speedScale.percentage(for: savedGain)
            close(speedScale.value(for: percent), savedGain, "Existing physical gain preserved", tolerance: 1e-12)
        }
        let oldTen = CursorResponse.maximumGain * 0.10
        let preservedPosition = speedScale.percentage(for: oldTen)
        precondition(speedScale.value(for: preservedPosition + 2) - oldTen < CursorResponse.maximumGain * 0.02 * 0.51)
        precondition(speedScale.value(for: 46.1) != speedScale.value(for: 46), "Decimal entries are not quantized away")
        var preservedCurve = CursorResponse.balanced
        preservedCurve.fineGain = 0.3249357476635514
        preservedCurve.fastGain = 1.813945007911339
        let preservedBytes = try JSONEncoder().encode(preservedCurve)
        _ = speedScale.percentage(for: preservedCurve.fineGain)
        _ = speedScale.percentage(for: preservedCurve.fastGain)
        let decodedPreservedCurve = try JSONDecoder().decode(CursorResponse.self, from: preservedBytes)
        precondition(decodedPreservedCurve == preservedCurve)
        print("Passed precision speed scale: true zero, unchanged maximum, decimal roundtrips, finer low-speed steps, and saved-gain preservation.")

        let legacyJSON = """
        {"cursorSpeed":0.48,"cursorAcceleration":1.16,"scrollMultiplier":2.16,"invertScrollX":false,"invertScrollY":false,"kineticScroll":true,"kineticDecay":0.94,"fineCursorSpeed":0.18,"cursorSpeedTransition":2400}
        """
        let old = try JSONDecoder().decode(MotionProfile.self, from: Data(legacyJSON.utf8))
        precondition(old.cursorResponse == nil)
        close(old.resolvedCursorResponse.gain(at: 0), 0.18, "Legacy Fine retained")
        close(old.resolvedCursorResponse.gain(at: 100_000), 0.48 * 1.16, "Legacy peak gain retained")
        var saved = old
        saved.cursorResponse = .balanced
        let restored = try JSONDecoder().decode(MotionProfile.self, from: JSONEncoder().encode(saved))
        precondition(restored == saved)
        var copy = MotionProfile.precision
        let scroll = copy.scrollMultiplier
        copy.copyCursorSettings(from: saved)
        precondition(copy.resolvedCursorResponse == saved.resolvedCursorResponse && copy.scrollMultiplier == scroll)
        copy.cursorResponse!.setEndpoint(fast: true, gain: 2)
        precondition(copy.cursorResponse != saved.cursorResponse)
        print("Passed legacy migration, independent profile copy, and curve persistence.")

        let nodesJSON = """
        {"points":[{"x":0,"gain":0.11},{"x":0.36,"gain":0.17},{"x":0.74,"gain":1.07},{"x":1,"gain":1.78}],"inputRange":3065,"smoothing":62,"fineRelease":0.09,"fastRelease":0,"releaseShape":50}
        """
        let migrated = try JSONDecoder().decode(CursorResponse.self, from: Data(nodesJSON.utf8))
        close(migrated.fineGain, 0.11, "Node Fine gain retained")
        close(migrated.fastGain, 1.78, "Node Fast gain retained")
        close(migrated.transitionCenter, (0.36 + (0.945-0.17)/0.9*0.38)*3065, "Old halfway speed retained")
        close(migrated.smoothing, 62, "Smoothing retained")
        close(migrated.fineRelease, 0.09, "Fine release retained")
        close(migrated.fastRelease, 0, "Fast release retained")
        close(migrated.releaseShape, 50, "Release shape retained")
        let encoded = try JSONEncoder().encode(migrated)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("points"))
        let decoded = try JSONDecoder().decode(CursorResponse.self, from: encoded)
        precondition(decoded == migrated)
        print("Passed old-node migration and parameter-only persistence.")

        for center in [100.0, 700, 1_500, 4_000] {
            for width in [0.35, 0.75, 1.25] {
                var c = CursorResponse.balanced
                c.transitionCenter = center
                c.transitionWidth = width
                close(c.blend(at: 0), 0, "CDF starts at zero")
                close(c.blend(at: center), 0.5, "Center gives half gain")
                close(c.blend(at: center * exp(-width)), 0.158655253931, "Lower sigma quantile")
                close(c.blend(at: center * exp(width)), 0.841344746069, "Upper sigma quantile")
                var previous = -1.0
                for i in 0...2_000 {
                    let speed = Double(i) * 20
                    let gain = c.gain(at: speed)
                    precondition(gain.isFinite && gain >= previous - 1e-12 && gain <= c.fastGain)
                    previous = gain
                    // Continuous first derivative, including the midpoint.
                    let h = 0.001
                    if speed > h {
                        close((c.gain(at: speed)-c.gain(at: speed-h))/h,
                            (c.gain(at: speed+h)-c.gain(at: speed))/h,
                            "Continuous slope", tolerance: 0.00001)
                    }
                }
                close(c.gain(at: .infinity), c.fastGain, "Fast is asymptotic upper bound")
                precondition(c.gain(at: .nan).isFinite)
            }
        }
        print("Passed distribution quantiles, monotonicity, boundedness and slope continuity.")

        let base = CursorResponse.balanced
        var tuned = base
        tuned.transitionCenter *= 2
        precondition(tuned.gain(at: base.transitionCenter) < base.gain(at: base.transitionCenter))
        tuned = base
        tuned.transitionWidth = CursorResponse.maximumWidth
        let h = 1.0
        let baseSlope = base.gain(at: base.transitionCenter+h) - base.gain(at: base.transitionCenter-h)
        let broadSlope = tuned.gain(at: tuned.transitionCenter+h) - tuned.gain(at: tuned.transitionCenter-h)
        precondition(broadSlope < baseSlope * 0.7)
        tuned.setEndpoint(fast: true, gain: 2)
        close(tuned.fineGain, base.fineGain, "Fast adjustment preserves Fine")
        tuned.setEndpoint(fast: false, gain: 0.05)
        close(tuned.fastGain, 2, "Fine adjustment preserves Fast")
        for percent in [0.0, 25, 50, 75, 100] {
            tuned.centerPercent = percent
            close(tuned.centerPercent, percent, "Center control roundtrip")
        }
        tuned.fineGain = 0; tuned.fastGain = 0
        for speed in [0.0, 100, 4_000, 1e6] { close(tuned.gain(at: speed), 0, "Zero means no motion") }
        tuned.fineGain = 0.5; tuned.fastGain = 0.5
        for speed in [0.0, 100, 4_000, 1e6] { close(tuned.gain(at: speed), 0.5, "Equal endpoints disable acceleration") }
        tuned.transitionWidth = 0
        precondition(tuned.sanitized.transitionWidth == CursorResponse.minimumWidth)
        print("Passed independent controls, broader transition, zero gain and constant gain.")

        let c = CursorResponse.balanced
        for duration in [0.0, 0.01, 0.2, 0.45] {
            close(c.releaseLevel(elapsed: duration, duration: duration), 0, "Release stops at deadline")
            close(c.releaseLevel(elapsed: duration+1, duration: duration), 0, "Release stays stopped")
            let total = c.releaseIntegral(from: 0, to: 1, duration: duration)
            var partitioned = 0.0
            for i in 0..<137 {
                partitioned += c.releaseIntegral(from: Double(i)/137, to: Double(i+1)/137, duration: duration)
            }
            close(total, partitioned, "Timer batching does not change distance")
        }
        print("Passed release deadlines and frame-rate-independent release distance.")

        var timing = CursorTiming()
        _ = timing.interval(scanTime: 65_500, receivedAt: 1)
        close(timing.interval(scanTime: 44, receivedAt: 1.001), 0.008, "Scan-time rollover")
        close(timing.interval(scanTime: 124, receivedAt: 1.002), 0.008, "Queued callback timing")
        close(timing.interval(scanTime: 124, receivedAt: 1.010), 0.008, "Stalled scan fallback")
        var filters = [CursorVelocityFilter(), CursorVelocityFilter()]
        _ = filters[0].update(dx: 0, dy: 0, dt: 0.008, smoothing: 40)
        _ = filters[1].update(dx: 0, dy: 0, dt: 0.016, smoothing: 40)
        for _ in 0..<20 { _ = filters[0].update(dx: 8, dy: 0, dt: 0.008, smoothing: 40) }
        for _ in 0..<10 { _ = filters[1].update(dx: 16, dy: 0, dt: 0.016, smoothing: 40) }
        close(filters[0].speed, filters[1].speed, "Filter is sample-rate independent")
        for _ in 0..<20 { _ = filters[0].update(dx: 0, dy: 0, dt: 0.008, smoothing: 40) }
        precondition(filters[0].speed < 1)
        print("Passed hardware timing, sample-rate invariance, and stationary-speed decay.")
    }
}
