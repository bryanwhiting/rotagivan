import SwiftUI

/// Plain presets with Undo and Reset. Used by every tuning card, so they all
/// work the same way.
struct TuningPresetBar<Value: Equatable>: View {
    let title: String
    @Binding var value: Value
    let presets: [TuningPreset<Value>]
    var resetHelp = "Return to the default"
    let reset: (Value) -> Value
    @State private var change: (before: Value, after: Value)?

    private var current: Int? { presets.firstIndex { $0.matches(value) } }

    var body: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.s) {
            HStack(spacing: RotaTokens.Space.xs) {
                Text(title).font(.system(size: 12, weight: .semibold))
                if current == nil { Text("Custom").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                // Any later edit makes the saved copy out of date, so Undo goes away.
                if let change, change.after == value {
                    Button("Undo") { value = change.before; self.change = nil }
                        .accessibilityLabel("Undo \(title.lowercased()) change")
                }
                Button("Reset") { apply(reset) }
                    .disabled(reset(value) == value)
                    .help(resetHelp).accessibilityLabel("Reset \(title.lowercased())")
            }
            .buttonStyle(.rotaGhost).controlSize(.small)
            RotaSegmented(title, selection: Binding(get: { current }, set: { index in
                if let index { apply(presets[index].apply) }
            }), options: presets.indices.map { RotaOption(presets[$0].name, value: Optional($0)) }, fill: true)
                .controlSize(.small)
            Text(current.map { presets[$0].help } ?? "Your current tuning. Pick a preset to replace it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func apply(_ edit: (Value) -> Value) {
        let before = value, after = edit(before)
        guard after != before else { return }
        value = after
        change = (before, after)
    }
}

/// An audio-style transfer-curve editor. All paths are sampled from the exact
/// functions used by GestureEngine; the graph is never a decorative preview.
struct MotionCurveEditor: View {
    @Binding var curve: CursorResponse
    let telemetry: CursorTelemetry
    let profileID: UInt32
    var isActive: Bool
    @State private var showLivePreview = true
    @State private var showRelease = false
    @State private var fastRelease = false
    @State private var releaseDrag: Int?
    @AppStorage("settings.pointerFineTuneExpanded") private var showFineTune = false
    private let inset: CGFloat = 12
    private let plotHeight: CGFloat = 170
    private var c: CursorResponse { curve.sanitized }

    init(curve: Binding<CursorResponse>, telemetry: CursorTelemetry, profileID: UInt32, isActive: Bool) {
        _curve = curve
        self.telemetry = telemetry
        self.profileID = profileID
        self.isActive = isActive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TuningPresetBar(title: "Speed", value: Binding(get: { c }, set: { curve = $0 }), presets: CursorResponse.presets,
                resetHelp: "Return to Medium, with default smoothing and no falloff") { _ in .balanced }
            responseGraph
            HStack {
                Text("Slow").foregroundStyle(.teal)
                Spacer()
                Text("Finger speed →").foregroundStyle(.secondary)
                Spacer()
                Text("Fast").foregroundStyle(.orange)
            }.font(.system(size: 10, weight: .medium))
            HStack {
                Text(!showLivePreview ? "Live preview paused" : isActive ? "Move one finger on Navigator to try it" : "Activate this layer to try it")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("Live", isOn: $showLivePreview).toggleStyle(.rotaSwitch).controlSize(.mini)
                    .font(.caption).help("Show one-finger Navigator motion on the curve. Turning this off does not change the cursor.")
            }
            if c.fineGain == 0 {
                Label(c.fastGain == 0 ? "The cursor will not move: both speeds are zero."
                    : "Slow speed is zero, so slow movements may barely move the cursor.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            RotaDisclosure("Fine-tune", isExpanded: $showFineTune) { fineTuning.padding(.top, 8) }
        }
        .frame(width: 290)
    }

    private var fineTuning: some View {
        VStack(alignment: .leading, spacing: 10) {
            parameter("Slow speed", value: endpoint(fast: false), fractionDigits: 1)
                .help("Cursor speed for very slow movement. Cannot exceed Fast speed.")
            parameter("Fast speed", value: endpoint(fast: true), fractionDigits: 1)
                .help("Cursor speed for quick movement. Cannot fall below Slow speed.")
            parameter("Speeds up at", value: center)
                .help("Halfway between Slow and Fast: \(Int(c.transitionCenter.rounded())) finger units per second. Higher keeps fine control for longer.")
            parameter("Blend width", value: setting(\.transitionWidth,
                minimum: CursorResponse.minimumWidth, maximum: CursorResponse.maximumWidth))
                .help("Higher changes speed more gradually. The shaded band on the graph marks the middle 80% of the change.")
            parameter("Smoothing", value: setting(\.smoothing))
                .help("Higher feels softer but responds more slowly.")
            RotaDisclosure("Falloff after lift", isExpanded: $showRelease) {
                VStack(alignment: .leading, spacing: 10) {
                    RotaSegmented("Falloff motion", selection: $fastRelease,
                        options: [RotaOption("Slow", value: false), RotaOption("Fast", value: true)], fill: true)
                    releaseGraph
                    HStack {
                        Text("Lift · 0 ms")
                        Spacer()
                        Text("Stop · 450 ms")
                    }.font(.caption2).foregroundStyle(.secondary)
                    parameter("\(fastRelease ? "Fast" : "Slow") tail", value: setting(fastRelease ? \.fastRelease : \.fineRelease, maximum: CursorResponse.maximumRelease))
                    parameter("Stop shape", value: setting(\.releaseShape))
                    Text("Drag the end to set stop time and the middle to bend the curve. A tail of 0 stops at once.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 8)
            }
        }
    }

    private var responseGraph: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035))
                let low = c.transitionCenter * exp(-1.2815515655 * c.transitionWidth)
                let high = c.transitionCenter * exp(1.2815515655 * c.transitionWidth)
                let left = inset + min(1, low / c.inputRange) * (size.width - 2*inset)
                let right = inset + min(1, high / c.inputRange) * (size.width - 2*inset)
                Rectangle().fill(Color.teal.opacity(0.07))
                    .frame(width: max(0, right-left), height: size.height - 2*inset)
                    .position(x: (left+right)/2, y: size.height/2)
                grid(size: size)
                Path { path in
                    let x = inset + c.transitionCenter / c.inputRange * (size.width - 2*inset)
                    path.move(to: CGPoint(x: x, y: inset))
                    path.addLine(to: CGPoint(x: x, y: size.height-inset))
                }.stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                Path { path in
                    for i in 0...160 {
                        let x = Double(i) / 160
                        let point = position(x: x, gain: c.gain(at: x * c.inputRange), size: size)
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }.stroke(LinearGradient(colors: [.teal, .orange], startPoint: .leading, endPoint: .trailing), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                if isActive && showLivePreview {
                    LiveCursorOverlay(telemetry: telemetry, profileID: profileID, inputRange: c.inputRange, size: size, inset: inset)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cursor speed curve. Pick a preset above or open Fine-tune below.")
        }.frame(height: plotHeight)
    }

    private func position(x: Double, gain: Double, size: CGSize) -> CGPoint {
        CGPoint(x: inset + x * (size.width - 2*inset),
                y: inset + (1 - sqrt(min(1, max(0, gain / CursorResponse.maximumGain)))) * (size.height - 2*inset))
    }

    private func grid(size: CGSize) -> some View {
        Path { path in
            for i in 0...4 {
                let x = inset + Double(i) / 4 * (size.width - 2*inset)
                path.move(to: CGPoint(x: x, y: inset))
                path.addLine(to: CGPoint(x: x, y: size.height-inset))
            }
            for gain in [0.0, 0.1, 0.25, 0.5, 1.0] {
                let y = position(x: 0, gain: gain * CursorResponse.maximumGain, size: size).y
                path.move(to: CGPoint(x: inset, y: y))
                path.addLine(to: CGPoint(x: size.width-inset, y: y))
            }
        }.stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
    }

    private var releaseGraph: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let duration = fastRelease ? c.fastRelease : c.fineRelease
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035))
                ForEach(0..<2) { index in
                    let time = index == 0 ? c.fineRelease : c.fastRelease
                    Path { path in
                        path.move(to: CGPoint(x: inset, y: inset))
                        for i in 0...120 {
                            let elapsed = Double(i) / 120 * CursorResponse.maximumRelease
                            path.addLine(to: releasePosition(elapsed: elapsed, level: c.releaseLevel(elapsed: elapsed, duration: time), size: size))
                        }
                    }.stroke(index == 0 ? Color.teal : Color.orange,
                             style: StrokeStyle(lineWidth: (index == 1) == fastRelease ? 2.5 : 1, dash: (index == 1) == fastRelease ? [] : [3, 3]))
                }
                ForEach(0..<2) { index in
                    let elapsed = index == 0 ? duration / 2 : duration
                    Circle().fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(Circle().stroke(fastRelease ? Color.orange : Color.teal, lineWidth: 2))
                        .frame(width: 10, height: 10)
                        .position(releasePosition(elapsed: elapsed, level: c.releaseLevel(elapsed: elapsed, duration: duration), size: size))
                }
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    if releaseDrag == nil {
                        let middle = releasePosition(elapsed: duration / 2, level: c.releaseLevel(elapsed: duration / 2, duration: duration), size: size)
                        let end = releasePosition(elapsed: duration, level: 0, size: size)
                        releaseDrag = hypot(event.startLocation.x-middle.x, event.startLocation.y-middle.y) < hypot(event.startLocation.x-end.x, event.startLocation.y-end.y) ? 0 : 1
                    }
                    var value = c
                    if releaseDrag == 1 {
                        let seconds = min(1, max(0, (event.location.x-inset) / (size.width-2*inset))) * CursorResponse.maximumRelease
                        if fastRelease { value.fastRelease = seconds } else { value.fineRelease = seconds }
                    } else {
                        let level = min(0.5, max(1.0/32, 1 - (event.location.y-inset)/(size.height-2*inset)))
                        value.releaseShape = (Darwin.log(Double(level)) / Darwin.log(0.5) - 1) * 25
                    }
                    curve = value.sanitized
                }.onEnded { _ in releaseDrag = nil })
                .accessibilityLabel("Falloff envelope. Edit using the tail and stop shape controls below.")
        }.frame(height: 100)
    }

    private func releasePosition(elapsed: Double, level: Double, size: CGSize) -> CGPoint {
        CGPoint(x: inset + elapsed / CursorResponse.maximumRelease * (size.width-2*inset),
                y: inset + (1-level) * (size.height-2*inset))
    }

    private func parameter(_ title: String, value: Binding<Double>, fractionDigits: Int = 0) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11)).frame(width: 105, alignment: .leading)
            Slider(value: value, in: 0...100).tint(.teal).accessibilityLabel(title)
            TextField(title, value: value, format: .number.precision(.fractionLength(fractionDigits)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .monospacedDigit().frame(width: 52).accessibilityLabel(title + " value")
        }
    }

    private func endpoint(fast: Bool) -> Binding<Double> {
        Binding(get: { SettingsScale.cursorGain.percentage(for: fast ? c.fastGain : c.fineGain) }, set: { percent in
            guard percent.isFinite else { return }
            var value = c
            value.setEndpoint(fast: fast, gain: SettingsScale.cursorGain.value(for: percent))
            curve = value
        })
    }

    private var center: Binding<Double> {
        Binding(get: { c.centerPercent }, set: { percent in
            var value = c
            value.centerPercent = percent
            curve = value
        })
    }

    private func setting(_ key: WritableKeyPath<CursorResponse, Double>, minimum: Double = 0, maximum: Double = 100) -> Binding<Double> {
        Binding(get: { (c[keyPath: key] - minimum) / (maximum - minimum) * 100 }, set: { percent in
            var value = c
            value[keyPath: key] = minimum + min(100, max(0, percent)) / 100 * (maximum-minimum)
            curve = value.sanitized
        })
    }

}

/// Only this subtree refreshes for telemetry. It performs no curve sampling,
/// settings writes, or layout of the profile controls. No stale-sample queue.
struct LiveCursorOverlay: View {
    let telemetry: CursorTelemetry
    let profileID: UInt32
    let inputRange: Double
    let size: CGSize
    let inset: CGFloat
    @State private var sample = CursorSample()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if sample.touching && sample.profileID == profileID {
                let point = CGPoint(
                    x: inset + min(1, max(0, sample.speed / inputRange)) * (size.width - 2*inset),
                    y: inset + (1 - sqrt(min(1, max(0, sample.gain / CursorResponse.maximumGain)))) * (size.height - 2*inset))
                Path { path in
                    path.move(to: CGPoint(x: point.x, y: size.height - inset))
                    path.addLine(to: point)
                }.stroke(Color.teal.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Circle().fill(Color.teal.opacity(0.2)).frame(width: 19, height: 19).position(point)
                Circle().fill(Color.teal).frame(width: 6, height: 6).position(point)
                Text("Input \(Int((sample.speed / inputRange * 100).rounded()))% · Sensitivity \(SettingsScale.cursorGain.percentage(for: sample.gain), format: .number.precision(.fractionLength(1)))")
                    .font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(12)
            }
        }
        .frame(width: size.width, height: size.height)
        // A publisher constructed in a View value can restart on every parent
        // update, starving its first tick. This task belongs to the mounted
        // overlay identity, not to each transient View value. Removing the
        // overlay (Live off / inactive layer / closed settings) cancels it.
        .task(id: ObjectIdentifier(telemetry)) { @MainActor in
            sample = telemetry.latest
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 50_000_000) }
                catch { return }
                let latest = telemetry.latest
                if sample != latest { sample = latest }
            }
        }
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}
