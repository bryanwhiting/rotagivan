import AppKit
import AVFoundation
import SwiftUI


/// A bounded in-memory PCM buffer; never writes microphone audio to disk.
final class VoiceAudioBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pcm = Data()
    private var speechAt: TimeInterval?
    private let now: @Sendable () -> TimeInterval
    private var failed = false
    private var failureReason = VoiceAudioBuffer.conversionFailure
    static let conversionFailure = "Microphone audio conversion failed. Please try again."
    static let deviceLost = "The microphone was disconnected or changed. Check it, then retry."
    private let maximumBytes: Int
    private var levels = [Double](repeating: 0, count: 48)
    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, maximumBytes: Int = VoiceAudioBuffer.maximumBytes) { self.now = now; self.maximumBytes = maximumBytes }
    func waveform() -> [Double] {
        lock.lock(); defer { lock.unlock() }; return levels
    }
    static let maximumBytes = 16_000 * 2 * 12
    func append(_ data: Data, rms: Double) {
        lock.lock(); defer { lock.unlock() }
        pcm.append(data.prefix(max(0, maximumBytes - pcm.count)))
        let level = rms.isFinite ? max(0, min(1, rms)) : 0
        levels.append(min(1, sqrt(level) * 2.5)); levels.removeFirst()
        if level > 0.008 { speechAt = now() }
    }
    func fail(_ reason: String = VoiceAudioBuffer.conversionFailure) { lock.lock(); failed = true; failureReason = reason; lock.unlock() }
    var failureMessage: String { lock.lock(); defer { lock.unlock() }; return failureReason }
    func snapshot() -> (Data, TimeInterval?, Bool) {
        lock.lock(); defer { lock.unlock() }
        return (pcm, speechAt, failed)
    }
    func clear() { lock.lock(); pcm.removeAll(); levels = Array(repeating: 0, count: 48); speechAt = nil; failed = false; lock.unlock() }
    static func wav(_ pcm: Data) -> Data {
        var result = Data()
        func text(_ value: String) { result.append(contentsOf: value.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { result.append(contentsOf: $0) }
        }
        text("RIFF"); number(UInt32(36 + pcm.count)); text("WAVEfmt ")
        number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(16_000)); number(UInt32(32_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(pcm.count)); result.append(pcm)
        return result
    }
}

@MainActor protocol VoiceAudioCapturing: AnyObject {
    var buffer: VoiceAudioBuffer { get }
    /// One line set by `start()` when the chosen microphone could not be used
    /// and capture fell back to the system default; `nil` otherwise.
    var inputDeviceNotice: String? { get }
    func start() throws
    func stop()
}
extension VoiceAudioCapturing {
    var inputDeviceNotice: String? { nil }
}

@MainActor final class VoiceMicrophone: VoiceAudioCapturing {
    let buffer: VoiceAudioBuffer
    private let sampleRate: Double
    private(set) var inputDeviceNotice: String?
    init(sampleRate: Int = 16000) {
        self.sampleRate = Double(sampleRate)
        self.buffer = VoiceAudioBuffer(maximumBytes: sampleRate * 2 * 12)
    }
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    func start() throws {
        let sampleRate = sampleRate
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // The input format depends on the device, so select it first.
        inputDeviceNotice = VoiceInputDevices.apply(to: engine)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw VoiceError.message("No usable microphone is available.")
        }
        let buffer = buffer
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { samples, _ in
            let capacity = AVAudioFrameCount(Double(samples.frameLength) * sampleRate / format.sampleRate) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { buffer.fail(); return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true; state.pointee = .haveData; return samples
            }
            guard status != .error, error == nil, let floats = output.floatChannelData?[0] else { buffer.fail(); return }
            var pcm = Data(capacity: Int(output.frameLength) * 2)
            var energy = 0.0
            for index in 0..<Int(output.frameLength) {
                let sample = floats[index].isFinite ? max(-1, min(1, floats[index])) : 0
                energy += Double(sample * sample)
                var integer = Int16(sample * 32767).littleEndian
                withUnsafeBytes(of: &integer) { pcm.append(contentsOf: $0) }
            }
            buffer.append(pcm, rms: sqrt(energy / Double(max(1, output.frameLength))))
        }
        do { engine.prepare(); try engine.start(); self.engine = engine }
        catch { input.removeTap(onBus: 0); throw VoiceError.message("Could not start the microphone. Check macOS Sound settings.") }
        // Unplugging or switching the device stops the engine silently. Say so
        // at once instead of waiting out the no-speech limit.
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil) { [weak self] _ in
            // Posted on the engine's own queue, where the engine must not be released.
            Task { @MainActor in
                if self?.engine?.isRunning == false { buffer.fail(VoiceAudioBuffer.deviceLost) }
            }
        }
    }
    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        engine = nil
    }
}

/// Shared across new controller sessions: UI cancellation never frees a
/// transport slot before its admitted work has actually returned.
@MainActor final class VoicePipelineAdmission {
    static let shared = VoicePipelineAdmission()
    private var owner: UUID?
    var occupied: Bool { owner != nil }
    func acquire(_ id: UUID) -> Bool {
        guard owner == nil else { return false }; owner = id; return true
    }
    func release(_ id: UUID) { if owner == id { owner = nil } }
}

@MainActor final class VoiceSession: ObservableObject {
    enum Phase: Equatable { case preparing, listening, matching, ready, failed, cancelled }
    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var transcript = ""
    @Published private(set) var decision: VoiceDecision?
    @Published private(set) var message = "Preparing microphone…"
    @Published private(set) var waveform = [Double](repeating: 0, count: 48)
    var onFinalMatch: (() -> Void)?
    var onPrivateEditorChanged: ((Bool) -> Void)?
    var noteDictation: NoteDictationSession?
    private var deliveredFinal = false
    @Published var selected: ExplorerSlot = .up
    /// Set by the controller before results arrive. While `autoSelecting`, the
    /// top final match runs after a short countdown unless the user steers away.
    var autoSelect = false
    @Published private(set) var autoSelecting = false
    private var microphone: VoiceAudioCapturing?
    var microphoneAdmission = VoiceMicrophoneAdmission.shared
    private var microphoneLease: UUID?
    private var cloudRegistration: UUID?
    private var requestingMicrophonePermission = false
    private func releaseMicrophoneIfSafe() {
        guard !requestingMicrophonePermission, let id = microphoneLease else { return }
        microphoneAdmission.release(id); microphoneLease = nil
    }
    var makeMicrophone: () -> VoiceAudioCapturing = { VoiceMicrophone() }
    private var timer: Timer?
    private var preparation: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var workerID: UUID?
    private struct Upload {
        let id = UUID()
        let wav: Data
        let final: Bool
        /// Set when speech had already paused: the upload then holds everything
        /// said up to that moment, and answers for the final audio if nothing follows.
        var pausedAfter: TimeInterval?
    }
    private var queued: Upload?
    private var current: Upload?
    private var pausedAfter: TimeInterval?
    private var pausedDecision: (speechAt: TimeInterval, decision: VoiceDecision)?
    private var promotedID: UUID?
    private var finalUpload: Upload?
    /// Silence that ends a command, and the shorter pause that starts matching it.
    static let endpointSilence: TimeInterval = 0.85
    static let pauseSilence: TimeInterval = 0.3
    private var generation = UUID()
    private var started: TimeInterval = 0
    private var sentAt = -TimeInterval.infinity
    private var finalDeadline: TimeInterval?
    private var finalPending = false
    private var classified: (transcript: String, decision: VoiceDecision)?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var automaticTicks = true
    var finalMatchingBudget: TimeInterval = 15
    var pipelineAdmission = VoicePipelineAdmission.shared
    /// The controller verifies its captured catalog/app scope at response
    /// boundaries, never in the waveform timer or during rendering.
    var isCatalogCurrent: ([VoiceRegisteredAction]) -> Bool = { _ in true }
    private var cloud: VoiceCloudServing?
    private var catalog: [VoiceRegisteredAction] = []
    // UI-only local note. It is never read by action classification.
    var noteStore = TemporaryIntentionStore.shared
    deinit {
        // Preparation/worker tasks hold self until their actual await drains.
        // A dropped idle/listening/ready session has no such owner; clean up
        // resources without resurrecting a deinitializing session.
        let mic = microphone, service = cloud, gate = microphoneAdmission
        let lease = microphoneLease, registration = cloudRegistration
        let inputTimer = timer, preparing = preparation, running = operation
        Task { @MainActor in
            preparing?.cancel(); running?.cancel(); inputTimer?.invalidate()
            mic?.stop(); mic?.buffer.clear(); service?.close()
            if let lease { gate.release(lease) }
            if let registration { gate.endCloud(registration) }
        }
    }
    func registerCloudSession() {
        if cloudRegistration == nil {
            let id = UUID()
            guard microphoneAdmission.registerCloud(id, cancel: { [weak self] in self?.cancel() }) else {
                fail(VoiceError.message("The note editor is open. Close it before starting action voice. Nothing was run.")); return
            }
            cloudRegistration = id
        }
    }
    var makeCloud: () async throws -> VoiceCloudServing = {
        let key = try await OpenRouterCredential.loadAsync()
        try Task.checkCancellation()
        return OpenRouterVoiceCloud(key: key)
    }
    var requestPermission: () async -> Bool = {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
    var selectedMatch: VoiceMatch? {
        guard phase == .ready, let decision, !decision.noMatch,
              let index = [ExplorerSlot.up, .right, .down].firstIndex(of: selected),
              index < decision.matches.count else { return nil }
        return decision.matches[index]
    }
    func start(catalog: [VoiceRegisteredAction]) {
        cancel()
        guard worker == nil, !pipelineAdmission.occupied else {
            fail(VoiceError.message("Previous voice request is still stopping. Please retry when it finishes. Nothing was run.")); return
        }
        generation = UUID()
        let token = generation
        self.catalog = catalog
        let microphoneID = UUID()
        guard microphoneAdmission.acquireCloud(microphoneID, cancel: { [weak self] in self?.cancel() }) else {
            fail(VoiceError.message("The note editor or another microphone session is active. Close the note editor and retry. Nothing was run.")); return
        }
        microphoneLease = microphoneID; cloudRegistration = microphoneID
        deliveredFinal = false
        resetUploads()
        transcript = ""; decision = nil; selected = .up
        phase = .preparing; message = "Preparing voice credentials…"
        preparation = Task { [weak self] in
            guard let self else { return }
            defer {
                if token != self.generation || self.microphone == nil {
                    self.microphoneAdmission.release(microphoneID)
                    if self.microphoneLease == microphoneID { self.microphoneLease = nil }
                }
            }
            do {
                let preparedCloud = try await self.makeCloud()
                guard token == self.generation, !Task.isCancelled else {
                    preparedCloud.close()
                    return
                }
                self.cloud = preparedCloud
                self.message = "Preparing microphone…"
                self.requestingMicrophonePermission = true
                let allowed = await self.requestPermission()
                self.requestingMicrophonePermission = false
                guard token == self.generation, !Task.isCancelled else { return }
                guard allowed else { throw VoiceError.message("Microphone access is off. Enable Rota in System Settings → Privacy & Security → Microphone, then try again.") }
                let mic = self.makeMicrophone()
                try mic.start()
                self.microphone = mic
                self.started = self.now(); self.sentAt = -.infinity
                self.phase = .listening
                self.message = (mic.inputDeviceNotice.map { "\($0) " } ?? "") + "Listening… say an action · tap the center to finish"
                guard self.automaticTicks else { return }
                let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            } catch { if token == self.generation { self.fail(error) } }
        }
    }
    func tick() {
        if phase == .matching {
            checkMatchingDeadline()
            return
        }
        guard phase == .listening, let microphone else { return }
        waveform = microphone.buffer.waveform()
        let (pcm, speechAt, failed) = microphone.buffer.snapshot()
        if failed { fail(VoiceError.message(microphone.buffer.failureMessage)); return }
        let elapsed = now() - started
        if elapsed >= 12 || (speechAt != nil && now() - speechAt! > Self.endpointSilence && elapsed > 0.8) {
            finishListening(); return
        }
        if speechAt == nil && elapsed > 5 { fail(VoiceError.message("No speech heard. Tap the center to retry.")); return }
        guard let speechAt else { return }
        if now() - speechAt >= Self.pauseSilence && elapsed > 0.5 {
            guard pausedAfter != speechAt else { return } // All speech is already uploaded.
            pausedAfter = speechAt; sentAt = now()
            // Probably the whole command: it outranks an older, shorter preview.
            if worker != nil { operation?.cancel(); cloud?.cancelRequests() }
            enqueue(Upload(wav: VoiceAudioBuffer.wav(pcm), final: false, pausedAfter: speechAt))
        } else if elapsed > 0.7 && now() - sentAt >= 1.2 {
            sentAt = now(); enqueue(Upload(wav: VoiceAudioBuffer.wav(pcm), final: false))
        }
    }
    private func checkMatchingDeadline() {
        if phase == .matching, let deadline = finalDeadline, now() >= deadline {
            fail(VoiceError.message("Voice matching timed out. Tap the center to retry. Nothing was run."))
        }
    }
    func finishListening() {
        guard phase == .listening, let microphone else { return }
        microphone.stop()
        let (pcm, speechAt, failed) = microphone.buffer.snapshot()
        microphone.buffer.clear(); self.microphone = nil
        releaseMicrophoneIfSafe()
        guard !failed, let speechAt, !pcm.isEmpty else {
            fail(VoiceError.message(failed ? microphone.buffer.failureMessage : "No speech heard. Tap the center to retry.")); return
        }
        phase = .matching; message = "Transcribing your speech…"
        finalPending = true
        finalDeadline = now() + max(0, finalMatchingBudget)
        let final = Upload(wav: VoiceAudioBuffer.wav(pcm), final: true)
        // Nothing was said since the pause upload, so its answer is the final one.
        if worker == nil, let pausedDecision, pausedDecision.speechAt == speechAt {
            guard isCatalogCurrent(catalog) else { fail(Self.catalogChanged); return }
            receive(pausedDecision.decision, final: true); return
        }
        if let current, current.pausedAfter == speechAt {
            promotedID = current.id; finalUpload = final // Kept in case that upload fails.
            message = "Matching your command…"
            tick(); return
        }
        // Priority starts with final audio, not after the final STT response.
        operation?.cancel(); cloud?.cancelRequests()
        enqueue(final)
        tick()
    }
    private static let catalogChanged = VoiceError.message("The available actions or active application changed. Please try again. Nothing was run.")
    private func resetUploads() {
        queued = nil; current = nil; finalDeadline = nil; finalPending = false; classified = nil
        pausedAfter = nil; pausedDecision = nil; promotedID = nil; finalUpload = nil
    }
    private func enqueue(_ upload: Upload) {
        queued = upload // Coalesce snapshots; at most one network pipeline.
        guard worker == nil else { return }
        let id = UUID()
        let admission = pipelineAdmission
        guard admission.acquire(id) else {
            fail(VoiceError.message("Previous voice request is still stopping. Please retry when it finishes. Nothing was run.")); return
        }
        let token = generation
        workerID = id
        worker = Task { [weak self] in
            guard let self else { admission.release(id); return }
            var finalResult: VoiceDecision?
            defer {
                admission.release(id)
                if self.workerID == id { self.worker = nil; self.workerID = nil; self.operation = nil }
                // Final callbacks may open a brand-new voice session. Only
                // publish after the actual operation has drained and released.
                if let finalResult, token == self.generation { self.receive(finalResult, final: true) }
            }
            while token == self.generation, let upload = self.queued, let cloud = self.cloud {
                self.queued = nil; self.current = upload
                // A pause upload can become the final one while it is running.
                @MainActor func isFinal() -> Bool { upload.final || self.promotedID == upload.id }
                var completedDecision: VoiceDecision?
                var completedTranscript: String?
                let operation = Task { @MainActor in
                  do {
                    self.message = isFinal() ? "Transcribing your speech…" : "Listening · transcribing a preview…"
                    let text = try await cloud.transcribe(upload.wav)
                    guard token == self.generation, !Task.isCancelled else { return }
                    guard !self.finalPending || isFinal() else { return }
                    self.checkMatchingDeadline()
                    guard token == self.generation, !Task.isCancelled, !self.finalPending || isFinal() else { return }
                    guard self.isCatalogCurrent(self.catalog) else { self.fail(Self.catalogChanged); return }
                    if !text.isEmpty, self.transcript != text { self.transcript = text }
                    guard !text.isEmpty else {
                        if upload.final { throw VoiceError.message("No speech recognized. Tap the center to retry.") }
                        return
                    }
                    completedTranscript = text
                    // Same words, same catalog: the answer is already known.
                    if let classified = self.classified, classified.transcript == text { completedDecision = classified.decision; return }
                    if let local = VoiceLocalMatcher.match(text, catalog: self.catalog) { completedDecision = local; return }
                    self.message = isFinal() ? "Jev is ranking your available actions…" : "Listening · Jev is ranking a preview…"
                    let decision = try await cloud.classify(text, catalog: self.catalog)
                    guard token == self.generation, !Task.isCancelled else { return }
                    guard !self.finalPending || isFinal() else { return }
                    self.checkMatchingDeadline()
                    guard token == self.generation, !Task.isCancelled, !self.finalPending || isFinal() else { return }
                    completedDecision = decision
                  } catch {
                    guard token == self.generation, !Task.isCancelled else { return }
                    if upload.final { self.fail(error); return }
                    // A transient partial failure may recover on the final request.
                    if !self.finalPending { self.message = "Preview unavailable · still listening. Tap the center to finish and retry matching." }
                  }
                }
                self.operation = operation
                // Cancellation requests do not release admission: a transport
                // which ignores cancellation must drain before another starts.
                await operation.value
                if self.workerID == id { self.operation = nil; self.current = nil }
                self.checkMatchingDeadline()
                guard token == self.generation else { return }
                if let decision = completedDecision, let transcript = completedTranscript {
                    guard self.isCatalogCurrent(self.catalog) else { self.fail(Self.catalogChanged); return }
                    if isFinal() { finalResult = decision; return }
                    if !self.finalPending {
                        self.classified = (transcript, decision)
                        if let speechAt = upload.pausedAfter { self.pausedDecision = (speechAt, decision) }
                        self.receive(decision, final: false)
                    }
                } else if self.promotedID == upload.id {
                    // The early upload failed; the complete recording gets its own try.
                    self.promotedID = nil; self.queued = self.finalUpload; self.finalUpload = nil
                }
            }
        }
    }
    func receive(_ decision: VoiceDecision, final: Bool) {
        guard phase != .cancelled && phase != .failed, !deliveredFinal else { return }
        guard final || (!finalPending && phase != .matching) else { return }
        self.decision = decision
        if final {
            deliveredFinal = true
            finalDeadline = nil; timer?.invalidate(); timer = nil
            phase = .ready
            selected = decision.noMatch ? .left : .up
            autoSelecting = autoSelect && !decision.noMatch && selectedMatch != nil
            message = decision.noMatch ? "No confident match · nothing will run. Swipe left to cancel."
                : autoSelecting ? "Running “\(selectedMatch!.record.title)” · swipe left or Esc to cancel"
                : "Swipe to an action and lift to run · swipe left to cancel"
            if !decision.noMatch, selectedMatch != nil { onFinalMatch?() }
        } else {
            message = "Preview · finish speaking to choose"
        }
    }
    func select(_ direction: ExplorerSlot) {
        guard [.up, .right, .down, .left].contains(direction) else { return }
        if autoSelecting, direction != selected {
            autoSelecting = false; message = "Swipe to an action and lift to run · swipe left to cancel"
        }
        selected = direction
    }
    func fail(_ error: Error) {
        generation = UUID(); preparation?.cancel(); preparation = nil
        microphone?.stop(); microphone?.buffer.clear(); microphone = nil
        releaseMicrophoneIfSafe()
        if let id = cloudRegistration { microphoneAdmission.endCloud(id); cloudRegistration = nil }
        timer?.invalidate(); timer = nil
        operation?.cancel(); resetUploads()
        cloud?.close(); cloud = nil
        waveform = Array(repeating: 0, count: 48)
        decision = nil; phase = .failed; autoSelecting = false
        message = VoiceError.describe(error, fallback: "Voice service unavailable. Check your connection, then retry.")
        if error is URLError { message += " Nothing was run." }
    }
    func cancel() {
        generation = UUID()
        preparation?.cancel(); preparation = nil
        operation?.cancel(); resetUploads()
        microphone?.stop(); microphone?.buffer.clear(); microphone = nil
        releaseMicrophoneIfSafe()
        if let id = cloudRegistration { microphoneAdmission.endCloud(id); cloudRegistration = nil }
        timer?.invalidate(); timer = nil
        cloud?.close(); cloud = nil
        waveform = Array(repeating: 0, count: 48)
        phase = .cancelled; decision = nil; transcript = ""; catalog = []; autoSelecting = false
    }
}

/// A fixed four-sector layer: changing speech and status never moves the wheel.
/// Pending choices are readouts, not unavailable content: keep their text
/// legible while the Button's disabled state still blocks execution and AX presses.
private struct VoiceCandidateButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct VoiceHUDView: View {
    @ObservedObject var session: VoiceSession
    let theme: ExplorerTheme
    var onExit: () -> Void
    var onRetry: () -> Void
    var onConfirm: () -> Void
    var forceReduceTransparency = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var opaque: Bool { forceReduceTransparency || reduceTransparency }
    private var centerTitle: String {
        switch session.phase {
        case .listening: return "Finish"
        case .ready: return session.selected == .left ? "Ignore" : "Run"
        case .failed, .cancelled: return "Retry"
        case .preparing, .matching: return "Wait"
        }
    }
    private var canConfirm: Bool {
        session.phase == .ready && (session.selected == .left || session.selectedMatch != nil)
    }
    private var centerEnabled: Bool {
        session.phase == .listening || session.phase == .failed || session.phase == .cancelled || canConfirm
    }
    private struct WheelState: Equatable {
        var phase: VoiceSession.Phase
        var selected: ExplorerSlot
        var theme: ExplorerTheme
        var opaque: Bool
        var matches: [String]
        var noMatch: Bool
        var autoSelecting: Bool
    }
    private var wheelState: WheelState {
        WheelState(phase: session.phase, selected: session.selected, theme: theme, opaque: opaque,
            matches: session.decision?.matches.map { "\($0.id)|\($0.record.title)|\($0.probability)" } ?? [],
            noMatch: session.decision?.noMatch ?? true, autoSelecting: session.autoSelecting)
    }
    var body: some View {
        ZStack {
            ExplorerStableWheel(state: wheelState, content: wheel).equatable().offset(y: -10)
            VStack(spacing: 0) {
                header.frame(height: 72).background { floatingReadoutSurface }
                Spacer(minLength: 0)
                footer.frame(width: 418, height: 60).background { floatingReadoutSurface }
            }.padding(26)
        }
        .frame(width: 470, height: 520)
        .background(ExplorerHUDBackdrop(theme: theme, forceReduceTransparency: forceReduceTransparency))
        .tint(theme.accent)
        .environment(\.colorScheme, theme.isHUD ? .dark : colorScheme)
    }
    @ViewBuilder private var floatingReadoutSurface: some View {
        if theme.isFloating {
            RoundedRectangle(cornerRadius: 10).fill(theme.surface.opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.accent.opacity(0.2), lineWidth: 0.7))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Label(session.phase == .listening ? "Listening" : session.transcript.isEmpty ? "Voice" : "Heard",
                    systemImage: session.phase == .listening ? "mic.fill" : "waveform")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.accent)
                HStack(spacing: 1.5) {
                    ForEach(0..<48, id: \.self) { index in
                        Capsule().fill(theme.accent.opacity(0.85))
                            .frame(width: 2, height: max(2, min(12, (session.waveform.indices.contains(index) ? session.waveform[index] : 0) * 12)))
                    }
                }.frame(height: 12).opacity(session.phase == .listening ? 1 : 0).accessibilityElement(children: .ignore)
                    .accessibilityLabel(session.phase == .listening ? "Microphone audio activity" : "Microphone idle")
                Spacer(minLength: 0)
                TemporaryIntentionControl(store: session.noteStore, compact: true,
                    speech: session.noteDictation,
                    admission: session.microphoneAdmission,
                    onPresent: { session.onPrivateEditorChanged?(true) },
                    onDismiss: { session.onPrivateEditorChanged?(false) })
                    // The HUD view is reused between opens, so the control's
                    // state must follow the session's dictation object, not the
                    // first one it ever saw.
                    .id(session.noteDictation.map { ObjectIdentifier($0) })
                Button(action: onExit) { Image(systemName: "xmark").font(.system(size: 11)) }
                    .buttonStyle(.plain).frame(width: 24, height: 24)
                    .accessibilityLabel("Cancel voice mode").accessibilityIdentifier("voice.cancel")
            }
            Text(session.transcript.isEmpty ? "Say an action, such as “open Slack”" : "“\(session.transcript)”")
                .font(.system(size: 14, weight: .semibold)).lineLimit(2)
                .opacity(session.transcript.isEmpty ? 0.6 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Transcription: " + (session.transcript.isEmpty ? "No speech recognized yet" : session.transcript))
        }.padding(.horizontal, 10)
    }
    private var footer: some View {
        VStack(spacing: 3) {
            Text(session.phase == .cancelled ? "Voice cancelled. Nothing was run." : session.message)
                .font(.system(size: 11, weight: session.autoSelecting ? .semibold : .regular))
                .foregroundStyle(session.autoSelecting ? theme.accent : Color.primary)
                .multilineTextAlignment(.center).lineLimit(3)
                .accessibilityIdentifier("voice.status")
            if !session.autoSelect, let decision = session.decision {
                Text("Confidence \(Int((decision.confidence * 100).rounded()))%\(decision.shortlisted ? " · finalist scores" : "")")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 10)
    }
    private var wheel: some View {
        let center = CGPoint(x: 209, y: 155)
        return ZStack {
            if theme.isFloating {
                ExplorerAirGlass(opaque: opaque).frame(width: 304, height: 304).position(center)
            }
            ForEach([ExplorerSlot.up, .right, .down, .left], id: \.self) { option($0) }
            Button {
                switch session.phase {
                case .listening: session.finishListening()
                case .ready: if canConfirm { onConfirm() }
                case .failed, .cancelled: onRetry()
                case .preparing, .matching: break
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: session.phase == .listening ? "stop.fill" :
                        session.phase == .ready ? (session.selected == .left ? "xmark" : "checkmark") : "mic.fill")
                        .font(.system(size: 13, weight: .medium))
                    Text(centerTitle).font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(theme.accent).frame(width: 54, height: 54)
                .background(Circle().fill(theme.isHUD ? theme.surface.opacity(theme.isFloating && !opaque ? 0.88 : 1) : Color(nsColor: .windowBackgroundColor)))
                .overlay(Circle().strokeBorder(theme.accent.opacity(0.65), lineWidth: 1))
                .contentShape(Circle())
            }.buttonStyle(.plain).disabled(!centerEnabled).position(center)
                .accessibilityLabel(centerTitle == "Run" ? "Run selected action" : centerTitle == "Ignore" ? "Ignore command" : centerTitle == "Finish" ? "Finish listening" : centerTitle == "Retry" ? "Listen again" : "Processing voice command")
                .accessibilityIdentifier("voice.confirm")
        }.frame(width: 418, height: 310)
    }
    private func option(_ direction: ExplorerSlot) -> some View {
        let index = [ExplorerSlot.up, .right, .down].firstIndex(of: direction)
        let match = index.flatMap { i in session.decision.flatMap { i < $0.matches.count ? $0.matches[i] : nil } }
        let available = direction == .left || (session.phase == .ready && session.decision?.noMatch == false && match != nil)
        let selected = session.selected == direction && available
        let shape = ExplorerStarburstSector(direction: direction,
            innerRadius: ExplorerStarburstLayout.innerRadius(depth: 0), outerRadius: 143,
            tip: theme.isFloating ? 2 : 11, halfAngle: 43, roundedRim: theme.isFloating)
        let point = ExplorerStarburstLayout.point(direction, radius: 108, center: CGPoint(x: 209, y: 155))
        let placeholder: String = {
            switch session.phase {
            case .preparing: return "Preparing…"
            case .listening: return "Listening…"
            case .matching: return "Matching…"
            case .ready: return "No candidate"
            case .failed, .cancelled: return "Try again"
            }
        }()
        let title = direction == .left ? "Cancel" : (match?.record.title ?? placeholder)
        let running = selected && session.autoSelecting
        return Button {
            if direction == .left { onExit() }
            else { session.select(direction); onConfirm() }
        } label: {
            ZStack {
                ExplorerSectorChrome(theme: theme, shape: shape, selected: selected, available: available, opaque: opaque)
                VStack(spacing: 3) {
                    if direction == .left {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .light)).foregroundStyle(theme.accent)
                    }
                    Text(title).font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .lineLimit(3).multilineTextAlignment(.center)
                        .opacity(match == nil && direction != .left && direction != .up ? 0 : 1)
                    if let match {
                        Text((running ? "Running · " : "") + "\(Int((match.probability * 100).rounded()))%")
                            .font(.system(size: 9, weight: running ? .semibold : .regular)).foregroundStyle(theme.accent)
                    }
                }.frame(width: 84, height: 72).position(point)
                    .foregroundStyle(theme.isHUD ? Color.white.opacity(available || match != nil ? 0.95 : 0.7) : Color.primary)
            }.frame(width: 418, height: 310).contentShape(shape)
        }.buttonStyle(VoiceCandidateButtonStyle()).disabled(!available)
            .modifier(ExplorerSectorFocus(theme: theme, shape: shape))
            .accessibilityLabel("\(direction.title): \(title)" + (match.map { ", \(Int(($0.probability * 100).rounded())) percent match" } ?? ""))
            .accessibilityIdentifier("voice.tile.\(direction.rawValue)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
