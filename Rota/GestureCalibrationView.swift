import SwiftUI

struct TapCalibrationSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var hid: NavigatorHIDManager
    @Binding var device: GestureDevice

    @State private var beforeReset: TapCalibrationSettings?
    private var timings: TapCalibrationSettings { store.tapCalibration(for: device) }

    var body: some View {
        RotaCard("Learn my timing", systemImage: "stopwatch",
                 subtitle: hid.canCalibrate(device: device)
                    ? "Pick a gesture and do it \(GestureCalibrationRecorder.requiredSampleCount) times. Works for every layer in \(store.activeConfigurationName)."
                    : "Connect and enable the \(device.title) to practice. You can still set timing under Advanced.",
                 accessory: {
            HStack(spacing: RotaTokens.Space.xs) {
                if let beforeReset, timings == TapCalibrationSettings() {
                    Button("Undo") { store.updateTapCalibration(beforeReset, for: device); self.beforeReset = nil }
                        .accessibilityLabel("Undo timing reset")
                }
                Button("Reset") {
                    beforeReset = timings
                    store.updateTapCalibration(TapCalibrationSettings(), for: device)
                }
                .disabled(timings == TapCalibrationSettings())
                .help("Forget learned timing for the \(device.title)").accessibilityLabel("Reset learned timing")
            }
            .buttonStyle(.rotaGhost).controlSize(.small)
        }) {
            HStack {
                calibrate("Double tap…", mode: .doubleTap)
                calibrate("Triple tap…", mode: .tripleTap)
                calibrate("Tap + swipe…", mode: .singleTapSwipe)
                calibrate("Double tap + swipe…", mode: .doubleTapSwipe)
            }
        }
    }

    private func calibrate(_ title: String, mode: GestureCalibrationMode) -> some View {
        Button(title) { hid.beginCalibration(profileID: store.defaultProfileID, mode: mode, device: device) }
            .disabled(!hid.canCalibrate(device: device))
    }
}

/// Manual millisecond control over everything practice can learn.
struct TapTimingAdjustments: View {
    @ObservedObject var store: SettingsStore
    let device: GestureDevice

    private var reference: ProfileGestures { store.gestures(for: store.defaultProfileID, device: device) }

    var body: some View {
        VStack(spacing: 10) {
            timing("Double-tap delay", key: \.doubleTapInterval, fallback: reference.gestures.resolvedDoubleTapInterval, range: 50...600)
            timing("Triple tap · first gap", key: \.tripleTapFirstInterval, fallback: reference.gestures.resolvedTripleTapFirstInterval, range: 50...600)
            timing("Triple tap · second gap", key: \.tripleTapSecondInterval, fallback: reference.gestures.resolvedTripleTapSecondInterval, range: 50...600)
            timing("Tap + swipe · window", key: \.singleSwipeWindow, fallback: (reference.singleTapSwipe ?? .singleTapDefaults).resolvedWindow, range: 100...800)
            timing("Tap + swipe · duration", key: \.singleSwipeDuration, fallback: (reference.singleTapSwipe ?? .singleTapDefaults).resolvedFastDuration, range: 60...300)
            timing("Double tap + swipe · window", key: \.doubleSwipeWindow, fallback: (reference.doubleTapSwipe ?? DoubleTapSwipeSettings()).resolvedWindow, range: 100...800)
        }
    }

    private func timing(_ title: String, key: WritableKeyPath<TapCalibrationSettings, Double?>,
                        fallback: Double, range: ClosedRange<Double>) -> some View {
        let milliseconds = Binding<Double>(get: {
            (store.tapCalibration(for: device)[keyPath: key] ?? fallback) * 1_000
        }, set: { value in
            guard value.isFinite else { return }
            var timings = store.tapCalibration(for: device)
            timings[keyPath: key] = min(range.upperBound, max(range.lowerBound, value.rounded())) / 1_000
            store.updateTapCalibration(timings, for: device)
        })
        return HStack {
            Text(title).frame(width: 205, alignment: .leading)
            // No step: macOS draws a tick for each one, and hundreds take seconds to lay out.
            Slider(value: milliseconds, in: range).accessibilityLabel(title)
            TextField("ms", value: milliseconds, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder).frame(width: 60).accessibilityLabel("\(title) in milliseconds")
            Text("ms").foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class GestureCalibrationSession: ObservableObject, Identifiable {
    let id = UUID()
    let profileID: UInt32
    let profileName: String
    let mode: GestureCalibrationMode
    let device: GestureDevice

    @Published private(set) var sampleCount: Int
    @Published private(set) var instruction: String
    @Published private(set) var isComplete: Bool
    @Published private(set) var rejection: GestureCalibrationRejection?
    @Published private(set) var cancellationReason: String?

    var samples: [GestureCalibrationSample] { recorder.samples }
    var medianDoubleTapInterval: Double? { recorder.medianDoubleTapInterval }
    var medianSwipeWindow: Double? { recorder.medianSwipeWindow }
    var medianSwipeDuration: Double? { recorder.medianSwipeDuration }
    var medianSecondTapInterval: Double? { recorder.medianSecondTapInterval }
    func timings(updating saved: TapCalibrationSettings) -> TapCalibrationSettings? { recorder.timings(updating: saved) }

    private var recorder: GestureCalibrationRecorder

    init(profileID: UInt32, profileName: String, mode: GestureCalibrationMode, gestures: ProfileGestures, device: GestureDevice = .navigator) {
        self.profileID = profileID
        self.profileName = profileName
        self.mode = mode
        self.device = device

        let recorder = GestureCalibrationRecorder(
            mode: mode,
            tapMaxDuration: gestures.gestures.tapMaxDuration,
            tapMaxMovement: gestures.gestures.tapMaxMovement,
            swipeDistance: (mode == .singleTapSwipe ? (gestures.singleTapSwipe ?? .singleTapDefaults) : (gestures.doubleTapSwipe ?? DoubleTapSwipeSettings())).resolvedDistance
        )
        self.recorder = recorder
        sampleCount = recorder.samples.count
        instruction = recorder.instruction
        isComplete = recorder.isComplete
    }

    func process(_ report: TrackpadReport, at time: TimeInterval) {
        guard cancellationReason == nil, !isComplete else { return }
        recorder.process(report, at: time)
        publishRecorderChanges()
    }

    func tick(at time: TimeInterval) {
        guard cancellationReason == nil, !isComplete else { return }
        recorder.tick(at: time)
        publishRecorderChanges()
    }

    func cancel(reason: String) {
        guard cancellationReason != reason else { return }
        cancellationReason = reason
    }

    private func publishRecorderChanges() {
        let nextSampleCount = recorder.samples.count
        if sampleCount != nextSampleCount { sampleCount = nextSampleCount }
        if instruction != recorder.instruction { instruction = recorder.instruction }
        if rejection != recorder.rejection { rejection = recorder.rejection }
        if isComplete != recorder.isComplete { isComplete = recorder.isComplete }
    }
}

struct GestureCalibrationView: View {
    @ObservedObject var session: GestureCalibrationSession
    let onApply: () -> Void
    let onCancel: () -> Void

    private let requiredSampleCount = GestureCalibrationRecorder.requiredSampleCount

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            if !session.isComplete || session.cancellationReason != nil {
                instructionCard
            }
            progress
            timings
            result
            Spacer(minLength: 0)
            Divider()
            footer
        }
        .padding(24)
        .frame(width: 520, height: 540)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: [.doubleTap, .tripleTap].contains(session.mode) ? "hand.tap" : "hand.draw")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.teal)
                .frame(width: 34, height: 34)
                .background(Color.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                Text("\(session.device.title) · All layers in \(session.profileName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusLabel
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        if session.cancellationReason != nil {
            Label("Stopped", systemImage: "xmark.circle.fill")
                .foregroundStyle(.secondary)
        } else if session.isComplete {
            Label("Ready", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            Label("Capturing", systemImage: "record.circle")
                .foregroundStyle(.teal)
        }
    }

    private var instructionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.instruction)
                .font(.system(size: 15, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Text(gestureDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Always present, so a rejected try never shifts the layout.
            Label(session.rejection.map { "Not counted. \($0.message)" } ?? "Use one finger on the \(session.device.title).",
                  systemImage: session.rejection == nil ? "hand.point.up.left" : "exclamationmark.triangle.fill")
                .font(.caption.weight(session.rejection == nil ? .regular : .semibold))
                .foregroundStyle(session.rejection == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: session.rejection) { _, rejection in
                    if let rejection { AccessibilityNotification.Announcement("Not counted. \(rejection.message)").post() }
                }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(session.isComplete ? "All tries counted" : "Tries counted")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(min(session.sampleCount, requiredSampleCount)) / \(requiredSampleCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(min(session.sampleCount, requiredSampleCount)), total: Double(requiredSampleCount))
                .tint(session.isComplete ? .green : .teal)
                .accessibilityLabel("Calibration progress")
                .accessibilityValue("\(min(session.sampleCount, requiredSampleCount)) of \(requiredSampleCount) tries")
        }
    }

    private var timings: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Try").frame(width: 58, alignment: .leading)
                Text(session.mode == .singleTapSwipe ? "Swipe duration" : session.mode == .tripleTap ? "Tap 1 → 2" : "Tap interval").frame(maxWidth: .infinity, alignment: .trailing)
                if session.mode != .doubleTap {
                    Text(session.mode == .tripleTap ? "Tap 2 → 3" : "Swipe window").frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(session.samples.enumerated()), id: \.offset) { index, sample in
                        HStack {
                            Text("\(index + 1)").frame(width: 58, alignment: .leading)
                            Text(milliseconds(session.mode == .singleTapSwipe ? (sample.swipeDuration ?? 0) : sample.doubleTapInterval))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            if session.mode != .doubleTap {
                                Text((session.mode == .tripleTap ? sample.secondTapInterval : sample.swipeWindow).map(milliseconds) ?? "—")
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 5)
                        if index < session.samples.count - 1 { Divider() }
                    }
                }
            }
            .frame(height: 132)
            .padding(.horizontal, 10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
        }
    }

    @ViewBuilder
    private var result: some View {
        if let reason = session.cancellationReason {
            VStack(alignment: .leading, spacing: 5) {
                Label(reason, systemImage: "exclamationmark.circle")
                Text("The trackpad works normally again. Cancel to close.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else if let learned = session.timings(updating: TapCalibrationSettings()) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Your new limits").font(.system(size: 12, weight: .semibold))
                if session.mode == .tripleTap {
                    resultLine("Tap 1 → 2", typical: session.medianDoubleTapInterval, limit: learned.tripleTapFirstInterval)
                    resultLine("Tap 2 → 3", typical: session.medianSecondTapInterval, limit: learned.tripleTapSecondInterval)
                } else {
                    resultLine("Between taps", typical: session.medianDoubleTapInterval, limit: learned.doubleTapInterval)
                    resultLine("Swipe time", typical: session.medianSwipeDuration, limit: learned.singleSwipeDuration)
                    resultLine("Pause before swipe", typical: session.medianSwipeWindow,
                               limit: learned.singleSwipeWindow ?? learned.doubleSwipeWindow)
                }
                Text("Limits leave room for your slower tries. Apply saves them for every layer; actions stay the same.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(footerGuidance)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Apply", action: onApply)
                .keyboardShortcut(.defaultAction).buttonStyle(.rotaPrimary)
                .disabled(!session.isComplete || session.cancellationReason != nil)
        }
    }

    private var title: String {
        switch session.mode {
        case .doubleTap: return "Calibrate double tap"
        case .tripleTap: return "Calibrate triple tap"
        case .doubleTapSwipe: return "Calibrate double tap + swipe"
        case .singleTapSwipe: return "Calibrate tap + quick swipe"
        }
    }

    private var gestureDescription: String {
        switch session.mode {
        case .doubleTap: return "Tap twice at your natural pace, then pause."
        case .tripleTap: return "Tap three times at your natural pace, then pause."
        case .doubleTapSwipe: return "Tap twice, then touch and swipe in any direction. Lift and pause."
        case .singleTapSwipe: return "Tap once, then quickly swipe in any direction. Lift and pause."
        }
    }

    @ViewBuilder
    private func resultLine(_ label: String, typical: Double?, limit: Double?) -> some View {
        if let typical, let limit {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text("Usually \(milliseconds(typical))").foregroundStyle(.secondary)
                Text("Limit \(milliseconds(limit))").fontWeight(.semibold)
            }
            .monospacedDigit()
            .font(.system(size: 12))
            .accessibilityElement(children: .combine)
        }
    }

    private func milliseconds(_ seconds: Double) -> String {
        "\(Int((seconds * 1_000).rounded())) ms"
    }

    private var footerGuidance: String {
        if session.cancellationReason != nil { return "Press Escape to close." }
        if session.isComplete { return "Press Return to apply or Escape to cancel." }
        return "The pointer is paused while you practice. Press Escape to stop."
    }
}
