import SwiftUI

struct CalibrationSettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var hid: NavigatorHIDManager

    @State private var device: GestureDevice
    /// Closed by default: its controls are most of this pane's layout cost.
    @AppStorage("settings.calibrationAdvancedExpanded") private var showAdvanced = false
    private var layerID: UInt32 { store.defaultProfileID }

    init(store: SettingsStore, hid: NavigatorHIDManager, initialDevice: GestureDevice = .apple) {
        self.store = store
        self.hid = hid
        _device = State(initialValue: initialDevice)
    }

    private var undoScope: String { "\(device.rawValue)/\(store.activeConfigurationID)" }

    private var separatesAppleActions: Bool {
        device == .apple && !store.settings.resolvedDevices.shareTapActions
    }

    private var needsCustomization: Bool {
        separatesAppleActions && store.settings.devices?.appleLayerGestures?[layerID] == nil
    }

    private var editableGestures: ProfileGestures {
        if separatesAppleActions {
            return store.settings.devices?.appleLayerGestures?[layerID]
                ?? store.settings.effectiveGestures(for: layerID)
        }
        return store.settings.gestures(for: layerID)
    }

    private var gestureBinding: Binding<ProfileGestures> {
        Binding(get: { editableGestures }, set: { updateGestures($0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Tap calibration").font(.system(size: 24, weight: .semibold))
                Spacer()
                RotaSegmented("Trackpad", selection: $device, values: GestureDevice.allCases) { $0.title }
            }

            // Undo belongs to the device and profile it changed.
            TapCalibrationSettingsView(store: store, hid: hid, device: $device).id(undoScope)

            if needsCustomization {
                inheritedCard
            } else {
                swipeSensitivityCard.id(undoScope)
            }

            RotaDisclosure("Advanced", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 18) {
                    RotaCard("Timing", systemImage: "timer") { TapTimingAdjustments(store: store, device: device) }
                    if !needsCustomization {
                        tapRecognitionCard
                        swipeRecognitionCard
                    }
                }
                .padding(.top, 10)
            }
        }
        .font(.system(size: 12))
    }

    private var inheritedCard: some View {
        RotaCard("Swipe sensitivity", systemImage: "hand.draw",
                 subtitle: "Apple trackpads use the shared tap and swipe settings.") {
            Button("Customize for Apple trackpads") { enableCustomization() }
                .help("Starts from the current values. Assigned actions stay the same.")
        }
    }

    private var swipeSensitivityCard: some View {
        RotaCard {
            TuningPresetBar(title: "Swipe sensitivity", value: gestureBinding, presets: ProfileGestures.swipeSensitivityPresets,
                resetHelp: "Return every tap + swipe to its default distance and timing") { $0.resettingSwipeRecognition() }
            SwipeDistancePreview(distances: editableGestures.swipeDistances, scale: hid.distanceScale)
        }
    }

    private var tapRecognitionCard: some View {
        RotaCard("Taps", systemImage: "hand.tap", subtitle: "Every one- and two-finger tap.", accessory: {
            let defaults = editableGestures.resettingTapRecognition()
            Button("Reset") { updateGestures(defaults) }
                .buttonStyle(.rotaGhost).controlSize(.small)
                .disabled(defaults == editableGestures).accessibilityLabel("Reset tap recognition")
        }) {
            tapImpactSpeed
            Toggle("Keep cursor still while tapping", isOn: Binding(get: {
                editableGestures.gestures.resolvedKeepCursorStillForTaps
            }, set: { enabled in
                var value = editableGestures
                value.gestures.keepCursorStillForTaps = enabled
                updateGestures(value)
            }))
            TrackpadDistanceControl(
                title: "Tap movement radius",
                units: gesture(\.tapMaxMovement),
                scale: hid.distanceScale,
                range: 0...ProfileMaximum.tapMovement,
                explanation: "The most a finger can move and still count as a tap."
            )
        }
    }

    private var swipeRecognitionCard: some View {
        RotaCard("Each tap + swipe", systemImage: "hand.draw") {
            LayerSwipeRecognitionEditor(gestures: gestureBinding, distanceScale: hid.distanceScale)
        }
    }

    private var tapImpactSpeed: some View {
        let milliseconds = Binding<Double>(get: {
            editableGestures.gestures.tapMaxDuration * 1_000
        }, set: { value in
            guard value.isFinite else { return }
            var profile = editableGestures
            profile.gestures.tapMaxDuration = min(1_000, max(0, value.rounded())) / 1_000
            updateGestures(profile)
        })
        return VStack(alignment: .leading, spacing: 4) {
            Text("Tap length").foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Slider(
                    value: milliseconds,
                    in: 0...min(1_000, max(10, store.settings.sliderBaseline(for: layerID).tapImpactSpeed * 2_000))
                )
                .accessibilityLabel("Tap length in milliseconds")
                TextField("Milliseconds", value: milliseconds, format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 58)
                    .accessibilityLabel("Tap length in milliseconds")
                Text("ms").foregroundStyle(.secondary)
            }
            Text("The longest a finger can stay down and still count as a tap.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func gesture(_ key: WritableKeyPath<GestureSettings, Double>) -> Binding<Double> {
        Binding(get: { editableGestures.gestures[keyPath: key] }, set: { value in
            var profile = editableGestures
            profile.gestures[keyPath: key] = value
            updateGestures(profile)
        })
    }

    private func updateGestures(_ value: ProfileGestures) {
        if separatesAppleActions {
            store.updateAppleGestures(value, for: layerID)
        } else {
            store.updateGestures(value, for: layerID)
        }
    }

    private func enableCustomization() {
        let inherited = store.settings.effectiveGestures(for: layerID)
        store.updateAppleGestures(inherited, for: layerID)
    }
}

/// How far a swipe must travel, drawn against the longest distance allowed.
private struct SwipeDistancePreview: View {
    let distances: ClosedRange<Double>
    let scale: TrackpadDistanceScale?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        func text(_ units: Double) -> String {
            (scale?.millimeters(from: units) ?? units).formatted(.number.precision(.fractionLength(scale == nil ? 0 : 1)))
        }
        let unit = scale == nil ? "units" : "mm"
        return distances.lowerBound == distances.upperBound
            ? "Swipe at least \(text(distances.lowerBound)) \(unit)"
            : "Swipe at least \(text(distances.lowerBound))–\(text(distances.upperBound)) \(unit), depending on the gesture"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let length = distances.upperBound / 240 * proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(RotaTokens.subtleFill)
                    Capsule().fill(RotaTokens.accent.opacity(0.3)).frame(width: length)
                    Circle().fill(RotaTokens.accent).frame(width: 14, height: 14).offset(x: length - 14)
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: length)
            }
            .frame(height: 14)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}
