import AppKit
import ApplicationServices
import IOKit.hid
import SwiftUI

// MARK: - Steps

/// Setup is one screen, then the first swipe. Extras come after it, so nothing
/// optional stands between a new user and the HUD.
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case start = 1, swipe, extras
    var id: Int { rawValue }
    /// The accessibility identifier of the step's content: `onboarding-step-N`.
    var identifier: String { "onboarding-step-\(rawValue)" }
    var title: String {
        switch self {
        case .start: return "Set up Rota"
        case .swipe: return "Your first swipe"
        case .extras: return "Extras"
        }
    }
    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
    static var count: Int { allCases.count }
}

struct OnboardingPackImport: Equatable {
    var imported: [String] = []
    var failed: [String] = []
}

/// Everything the tour observes or changes, as closures, so it renders in
/// tests with injected state: no permission prompts, no live input, no network.
struct OnboardingEnvironment {
    var accessibilityTrusted: () -> Bool = { AXIsProcessTrusted() }
    /// true = granted, false = denied, nil = macOS has not been asked yet.
    var inputMonitoringGranted: () -> Bool? = {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return true
        case kIOHIDAccessTypeDenied: return false
        default: return nil
        }
    }
    var openAccessibilitySettings: () -> Bool = {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    var openInputMonitoringSettings: () -> Bool = {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
    }
    var hudVisible: () -> Bool = { false }
    var applyDevice: (GestureDevice) -> Void = { _ in }
    var builtInPacks: [MacroPack.BuiltIn] = []
    var importPacks: ([MacroPack.BuiltIn]) -> OnboardingPackImport = { _ in OnboardingPackImport() }
    var appURL: URL? = nil
    /// Read live: loading another Mac's settings can change the shortcut mid-tour.
    var hudShortcut: () -> String? = { ActionBinding.defaultHUDLauncher.trigger.title }
    /// Why a swipe on this trackpad would not work right now, or nil when it would.
    var inputProblem: (GestureDevice) -> String? = { _ in nil }
    /// Restart input after macOS grants a permission, so no relaunch is needed.
    var reconnect: () -> Void = {}
    var pollInterval: TimeInterval = 0.5
    /// Packs checked by default. Every built-in pack is listed; these are the
    /// ones most people want on day one.
    static let starterPackNames: Set<String> = ["Slack", "Google Chrome", "Gmail"]

    /// The packs the tour pre-checks: the starter set, or every pack when a
    /// build ships none of them.
    var defaultPackIDs: Set<String> {
        let starters = builtInPacks.filter { Self.starterPackNames.contains($0.name) }
        return Set((starters.isEmpty ? builtInPacks : starters).map(\.id))
    }

    /// The live environment: reads the store, the HID manager and the app bundle.
    @MainActor static func live(store: SettingsStore, hid: NavigatorHIDManager) -> OnboardingEnvironment {
        var environment = OnboardingEnvironment()
        environment.hudVisible = { [weak hid] in hid?.hudVisible == true }
        environment.applyDevice = { [weak store, weak hid] device in
            guard let store, let hid else { return }
            hid.stop()
            var devices = store.settings.resolvedDevices
            if device == .apple { devices.appleEnabled = true } else { devices.navigatorEnabled = true }
            // Unchanged settings must not look like an edit to sync.
            if devices != store.settings.resolvedDevices { store.settings.devices = devices }
            if store.settings.enabled { hid.start() }
            // "Allow Apple input on this Mac" is a per-Mac choice, never synced.
            if device == .apple { hid.setAppleTrackpadEnabled(true) }
            hid.markInputReviewed()
        }
        environment.builtInPacks = MacroPackImport.builtInPacks
        environment.importPacks = { [weak store] packs in
            guard let store else { return OnboardingPackImport() }
            return Self.importPacks(packs, into: store)
        }
        environment.appURL = AccessibilityAppFile.validatedURL(Bundle.main.bundleURL)
        environment.hudShortcut = { [weak store] in store.flatMap { Self.hudShortcut($0.settings) } }
        environment.inputProblem = { [weak store, weak hid] device in
            guard let store, let hid else { return nil }
            guard store.settings.enabled else { return "Rota is off. Turn on Enable in its menu bar menu." }
            if device == .apple { return hid.appleTrackpadConnected ? nil : hid.appleTrackpadStatus }
            switch hid.state {
            case .connected: return nil
            case .error(let message): return message
            case .looking, .stopped: return "Connect your Navigator over USB."
            }
        }
        environment.reconnect = { [weak store, weak hid] in
            hid?.stop()
            if store?.settings.enabled == true { hid?.start() }
        }
        return environment
    }

    /// The same merge-and-store path as the Actions table and the action
    /// picker (`MacroPackImport.apply`), without one alert per pack.
    @MainActor static func importPacks(_ packs: [MacroPack.BuiltIn], into store: SettingsStore) -> OnboardingPackImport {
        var result = OnboardingPackImport()
        for builtIn in packs {
            do {
                let pack = try MacroPack.parse(contentsOf: builtIn.url)
                _ = try MacroPackImport.apply(pack, to: store)
                result.imported.append(pack.name)
            } catch {
                result.failed.append("\(builtIn.name): \(error.localizedDescription)")
            }
        }
        return result
    }

    /// The keyboard shortcut that opens the main HUD, or nil when none is set.
    static func hudShortcut(_ settings: StoredSettings) -> String? {
        let launchers = (settings.actionBindings ?? []).filter {
            $0.trigger.keyboard != nil && $0.action.kind == .hudLayer && $0.action.hudLayerID == nil
                && ($0.action.hudPath ?? []).isEmpty && $0.action.windowOwnerPath == nil
        }
        return (launchers.first { $0.id == ActionBinding.defaultHUDLauncher.id } ?? launchers.first)?.trigger.title
    }
}

// MARK: - Model

/// The tour's state. Completion is persisted under `onboarding.completed.v1`;
/// the first swipe, closing, skipping and finishing all count, so the tour appears once at
/// launch and afterwards only from General → "Welcome tour…".
@MainActor
final class OnboardingModel: ObservableObject {
    static let completedKey = "onboarding.completed.v1"
    static let deviceKey = "onboarding.device.v1"

    @Published private(set) var step: OnboardingStep = .start
    /// The second-Mac screen, a side route off the first step.
    @Published private(set) var showingTransfer = false
    /// The user pressed the setup button, so a grant may move the tour on.
    @Published private(set) var accessRequested = false
    @Published var device: GestureDevice
    @Published var selectedPackIDs: Set<String>
    @Published private(set) var inputMonitoring: Bool?
    @Published private(set) var hudOpened = false
    @Published private(set) var swiped = false
    @Published private(set) var hudShortcut: String?
    @Published private(set) var inputProblem: String?
    @Published private(set) var packImport: OnboardingPackImport?
    @Published private(set) var accessibilityOpenFailed = false
    @Published private(set) var inputMonitoringOpenFailed = false
    @Published private(set) var completed: Bool
    let accessibility: AccessibilitySetupState
    let environment: OnboardingEnvironment
    private let defaults: UserDefaults
    private var timer: Timer?
    private var swipeObserver: NSObjectProtocol?
    /// Called when a grant moves the tour on while System Settings is in front.
    var onReady: (() -> Void)?
    /// Called when the tour is finished or skipped; the controller closes the window.
    var onDismiss: (() -> Void)?
    var isMonitoring: Bool { timer != nil }

    init(defaults: UserDefaults, environment: OnboardingEnvironment) {
        self.defaults = defaults
        self.environment = environment
        accessibility = AccessibilitySetupState(probe: environment.accessibilityTrusted)
        device = defaults.string(forKey: Self.deviceKey).flatMap(GestureDevice.init(rawValue:)) ?? .apple
        selectedPackIDs = environment.defaultPackIDs
        completed = defaults.bool(forKey: Self.completedKey)
        inputMonitoring = environment.inputMonitoringGranted()
        hudShortcut = environment.hudShortcut()
        // macOS can insist on relaunching Rota for Input Monitoring. Pick up
        // at the swipe instead of asking the same questions again.
        if !completed, accessibility.trusted, defaults.string(forKey: Self.deviceKey) != nil { step = .swipe }
        accessibility.onGranted = { [weak self] in self?.accessGranted() }
    }

    static func isCompleted(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: completedKey) }
    static func shouldPresent(defaults: UserDefaults) -> Bool { !isCompleted(defaults) }

    var isFirst: Bool { step.previous == nil }
    var isLast: Bool { step.next == nil }
    var progressLabel: String { "Step \(step.rawValue) of \(OnboardingStep.count): \(step.title)" }
    /// Asked for only once a Navigator is chosen; Apple trackpads never need it.
    var needsInputMonitoring: Bool { device == .navigator && inputMonitoring != true }

    // MARK: Live status

    func refresh() {
        accessibility.refresh()
        if step == .swipe, !accessibility.trusted { step = .start }
        let monitoring = environment.inputMonitoringGranted()
        if monitoring != inputMonitoring {
            inputMonitoring = monitoring
            if monitoring == true { environment.reconnect() }
        }
        guard step == .swipe else { return }
        let shortcut = environment.hudShortcut(), problem = environment.inputProblem(device)
        if shortcut != hudShortcut { hudShortcut = shortcut }
        if problem != inputProblem { inputProblem = problem }
        if !hudOpened, environment.hudVisible() { hudOpened = true }
    }

    private func accessGranted() {
        environment.reconnect()
        guard step == .start, accessRequested, !showingTransfer else { return }
        step = .swipe
        onReady?()
    }

    private func recordSwipe() {
        guard step == .swipe else { return }
        hudOpened = true
        swiped = true
        markCompleted()
    }

    func startMonitoring() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: environment.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        swipeObserver = NotificationCenter.default.addObserver(forName: .hudSwipeSelected, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordSwipe() }
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        if let swipeObserver { NotificationCenter.default.removeObserver(swipeObserver) }
        swipeObserver = nil
    }

    func reconnect() {
        environment.reconnect()
        refresh()
    }

    func openAccessibilitySettings() { accessibilityOpenFailed = !environment.openAccessibilitySettings() }
    func openInputMonitoringSettings() { inputMonitoringOpenFailed = !environment.openInputMonitoringSettings() }

    // MARK: Navigation

    func go(to target: OnboardingStep) {
        step = target
        refresh()
    }

    /// The first step turns on the chosen trackpad, then waits for macOS if
    /// Accessibility is still missing. The last step finishes the tour.
    func next() {
        if step == .start {
            applyDevice()
            guard accessibility.trusted else {
                accessRequested = true
                openAccessibilitySettings()
                return
            }
        }
        if let next = step.next { go(to: next) } else { finish() }
    }

    func back() {
        if showingTransfer { showingTransfer = false }
        else if let previous = step.previous { go(to: previous) }
    }

    func showTransfer() { showingTransfer = true }

    /// The folder to sync with for a picked folder or file, or nil when it
    /// holds no settings.yaml: choosing it would write defaults there instead.
    static func settingsFolder(for url: URL) -> URL? {
        let folder = url.lastPathComponent == "settings.yaml" ? url.deletingLastPathComponent() : url
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("settings.yaml").path) ? folder : nil
    }

    /// Skip the rest of the tour. Nothing chosen so far is undone.
    func skip() {
        markCompleted()
        onDismiss?()
    }

    func applyDevice() {
        defaults.set(device.rawValue, forKey: Self.deviceKey)
        environment.applyDevice(device)
    }

    func togglePack(_ id: String) {
        if selectedPackIDs.contains(id) { selectedPackIDs.remove(id) } else { selectedPackIDs.insert(id) }
    }

    var selectedPacks: [MacroPack.BuiltIn] { environment.builtInPacks.filter { selectedPackIDs.contains($0.id) } }

    /// Import the chosen packs and close. A failed pack keeps the window open
    /// with the reason; Finish then simply closes.
    func finish() {
        if packImport == nil, !selectedPacks.isEmpty {
            let result = environment.importPacks(selectedPacks)
            packImport = result
            markCompleted()
            if !result.failed.isEmpty { return }
        }
        markCompleted()
        onDismiss?()
    }

    func markCompleted() {
        defaults.set(true, forKey: Self.completedKey)
        completed = true
    }
}

// MARK: - Controller

/// One window for the tour. Non-modal and not floating: the menu bar app and
/// its settings stay usable while it is open.
@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    static let shared = OnboardingController()
    private(set) var window: NSWindow?
    private(set) var model: OnboardingModel?
    private var sync: SettingsSync?
    private var defaults: UserDefaults = .standard
    private var environment: OnboardingEnvironment?

    /// Wire the live dependencies once at launch. A custom environment is for tests.
    func attach(store: SettingsStore, hid: NavigatorHIDManager, sync: SettingsSync,
                defaults: UserDefaults, environment: OnboardingEnvironment? = nil) {
        self.sync = sync
        self.defaults = defaults
        self.environment = environment ?? .live(store: store, hid: hid)
    }

    var shouldPresentAtLaunch: Bool { OnboardingModel.shouldPresent(defaults: defaults) }

    func present() {
        guard let sync, let environment else { return }
        if window == nil {
            let model = OnboardingModel(defaults: defaults, environment: environment)
            model.onDismiss = { [weak self] in self?.window?.close() }
            model.onReady = { [weak self] in
                self?.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            self.model = model
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: OnboardingView.width, height: OnboardingView.height),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Welcome to Rota"
            window.identifier = NSUserInterfaceItemIdentifier("onboarding")
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.delegate = self
            window.contentView = NSHostingView(rootView: OnboardingView(model: model, sync: sync))
            window.center()
            self.window = window
        }
        model?.startMonitoring()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model?.stopMonitoring()
        // Closing with the window button is a skip: never ask again at launch.
        model?.markCompleted()
        window?.delegate = nil
        window = nil
        model = nil
    }
}

// MARK: - View

struct OnboardingView: View {
    static let width: CGFloat = 600
    static let height: CGFloat = 620
    @ObservedObject var model: OnboardingModel
    @ObservedObject var sync: SettingsSync
    @ObservedObject private var accessibility: AccessibilitySetupState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var email = ""
    @State private var password = ""
    @State private var olderAccount = false
    @State private var folderError: String?

    init(model: OnboardingModel, sync: SettingsSync) {
        self.model = model
        self.sync = sync
        accessibility = model.accessibility
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                stepContent
                    .padding(RotaTokens.Space.xxl)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .id(screenID)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .clipped()
            Divider()
            footer
        }
        .frame(width: Self.width, height: Self.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .buttonStyle(.rotaSecondary)
        .toggleStyle(.rotaCheckbox)
        .tint(.primary)
        .onAppear { model.startMonitoring() }
        .onDisappear { model.stopMonitoring() }
    }

    private var screenID: String { model.showingTransfer ? "onboarding-transfer" : model.step.identifier }

    private func animated(_ change: @escaping () -> Void) {
        if reduceMotion { change() } else { withAnimation(.easeInOut(duration: 0.22)) { change() } }
    }

    // MARK: Chrome

    private var header: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
            HStack {
                Text("ROTA").font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(.secondary)
                Spacer()
                Text(model.progressLabel).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding-progress-label")
            }
            Text(model.showingTransfer ? "Bring your settings" : model.step.title).font(.title2.weight(.semibold))
            progressDots
        }
        .padding(.horizontal, RotaTokens.Space.xxl)
        .padding(.vertical, RotaTokens.Space.xl)
    }

    private var progressDots: some View {
        HStack(spacing: RotaTokens.Space.s) {
            ForEach(OnboardingStep.allCases) { step in
                let current = step == model.step
                let done = step.rawValue < model.step.rawValue
                Capsule()
                    .fill(current ? RotaTokens.accent : (done ? RotaTokens.accent.opacity(0.45) : Color.primary.opacity(0.14)))
                    .frame(width: current ? 22 : 8, height: 8)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: model.step)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(model.progressLabel)
        .accessibilityIdentifier("onboarding-progress")
    }

    private var footer: some View {
        HStack {
            Button("Back") { animated { model.back() } }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model.isFirst && !model.showingTransfer)
                .accessibilityIdentifier("onboarding-tour-back")
            Spacer()
            if !model.isLast {
                Button("Skip setup") { model.skip() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("onboarding-tour-skip")
            }
            // While signing in, Return belongs to the sign-in button.
            if !model.showingTransfer || transferReady {
                Button(continueTitle) { animated { model.showingTransfer ? model.back() : model.next() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.rotaPrimary)
                    .accessibilityIdentifier("onboarding-tour-continue")
            }
        }
        .padding(.horizontal, RotaTokens.Space.xxl)
        .padding(.vertical, RotaTokens.Space.xl)
    }

    private var continueTitle: String {
        if model.step == .start, !model.showingTransfer, !accessibility.trusted { return "Open System Settings" }
        guard model.isLast else { return "Continue" }
        if let result = model.packImport, !result.failed.isEmpty { return "Close" }
        return model.selectedPacks.isEmpty ? "Finish" : "Import and finish"
    }

    // MARK: Steps

    @ViewBuilder private var stepContent: some View {
        Group {
            if model.showingTransfer { transfer } else {
                switch model.step {
                case .start: start
                case .swipe: swipe
                case .extras: extras
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(screenID)
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.xl) {
            Text("Press a shortcut, flick a finger, and the app or action you want opens.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
                HStack(alignment: .top, spacing: RotaTokens.Space.l) {
                    deviceOption(.apple, symbol: "rectangle.and.hand.point.up.left", detail: "Built-in or Magic Trackpad.")
                    deviceOption(.navigator, symbol: "computermouse", detail: "Over USB. Quit ZSA's own app first.")
                }
                Text("Setup turns on Rota gestures for this trackpad, on this Mac only. Add the other later in Devices.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            RotaCard("Accessibility", systemImage: "hand.raised.fill", subtitle: "Lets Rota read swipes, run shortcuts and arrange windows.",
                     accessory: { permissionBadge(accessibility.trusted ? true : (model.accessRequested ? nil : false), grantedText: "On", missingText: model.accessRequested ? "Waiting…" : "Off").accessibilityIdentifier("onboarding-accessibility-status") }) {
                if !accessibility.trusted {
                    VStack(alignment: .leading, spacing: RotaTokens.Space.l) {
                        Text(model.environment.appURL == nil
                             ? "Turn on Rota in the list. Not there? Add it with the + button."
                             : "Turn on Rota in the list. Not there? Drag it in from here.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let url = model.environment.appURL { AccessibilityAppDragTile(appURL: url).frame(height: 72) }
                        if model.accessibilityOpenFailed {
                            Text("Open System Settings → Privacy & Security → Accessibility yourself.").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            Button("Already use Rota on another Mac? Bring your settings") { animated { model.showTransfer() } }
                .buttonStyle(.rotaLink)
                .accessibilityIdentifier("onboarding-transfer-open")
        }
    }

    // MARK: Second Mac

    private var transferReady: Bool {
        guard sync.error == nil, sync.blocked == nil, !sync.busy else { return false }
        return sync.mode == .local || (sync.mode == .cloud && sync.unlocked && sync.lastChecked != nil)
    }

    private var transfer: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.xl) {
            SyncModeChooser(sync: sync)
            if sync.mode == .cloud {
                RotaCard("Sign in", systemImage: "person.crop.circle") { signIn }
            } else if sync.mode == .local {
                RotaCard("Settings folder", systemImage: "folder", subtitle: "Pick the folder that holds your settings.yaml.") {
                    VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
                        Text(sync.syncStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("onboarding-transfer-status")
                        Button("Choose folder…") { chooseFolder() }.accessibilityIdentifier("onboarding-transfer-folder")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let error = (sync.mode == .local ? folderError : nil) ?? sync.error ?? sync.blocked {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-transfer-error")
            }
        }
    }

    @ViewBuilder private var signIn: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
            if !sync.credentialsReady {
                Text(sync.restoringLogin ? "Restoring your account…" : "Unlock your saved account to continue.").font(.callout)
                if !sync.restoringLogin { Button("Unlock account") { sync.retryLoginRestore() } }
            } else if let account = sync.account, sync.unlocked {
                Text("Signed in as \(account.email)").font(.callout.weight(.medium))
                Text(sync.syncStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-transfer-status")
            } else {
                TextField("Email", text: $email).textContentType(.username).accessibilityIdentifier("onboarding-transfer-email")
                SecureField("Password", text: $password).textContentType(.password).accessibilityIdentifier("onboarding-transfer-password")
                OlderAccountToggle(sync: sync, isOn: $olderAccount)
                Button(sync.busy ? "Signing in…" : "Sign in") {
                    let submitted = password, older = olderAccount; password = ""; olderAccount = false
                    Task { await sync.authenticate(email: email, password: submitted, create: false, olderAccount: older) }
                }
                .buttonStyle(.rotaPrimary).keyboardShortcut(.defaultAction)
                .disabled(sync.busy || email.isEmpty || password.count < 12)
                .accessibilityIdentifier("onboarding-transfer-sign-in")
            }
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if email.isEmpty, let saved = sync.account?.email { email = saved } }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.directoryURL = sync.localFolder
        panel.prompt = "Load settings"
        panel.message = "Choose settings.yaml or the folder that holds it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let folder = OnboardingModel.settingsFolder(for: url) else {
            folderError = "No settings.yaml there. To load an exported file, finish setup and import it under Sync & backup."
            return
        }
        folderError = nil
        sync.chooseLocalFolder(folder)
    }

    private func permissionBadge(_ granted: Bool?, grantedText: String, missingText: String) -> some View {
        HStack(spacing: RotaTokens.Space.xs) {
            Image(systemName: granted == true ? "checkmark.circle.fill" : (granted == false ? "xmark.circle" : "circle.dotted"))
                .foregroundStyle(granted == true ? Color.green : (granted == false ? Color.orange : Color.secondary))
            Text(granted == true ? grantedText : missingText).font(.caption.weight(.medium))
        }
        .padding(.horizontal, RotaTokens.Space.m).padding(.vertical, RotaTokens.Space.xs)
        .background(RotaTokens.subtleFill, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private func deviceOption(_ device: GestureDevice, symbol: String, detail: String) -> some View {
        let chosen = model.device == device
        return Button { model.device = device } label: {
            VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
                Label(device.title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Label(chosen ? "Chosen" : "Choose", systemImage: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(RotaTokens.accent)
            }
            .padding(RotaTokens.Space.l)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous).fill(RotaTokens.paneFill))
            .overlay(RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous)
                .strokeBorder(chosen ? RotaTokens.accent.opacity(0.8) : Color.primary.opacity(0.12), lineWidth: chosen ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("onboarding-device-\(device.rawValue)")
    }

    private var swipe: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.xl) {
            instruction(1) {
                if let shortcut = model.hudShortcut {
                    Text("Press")
                    ForEach(shortcut.split(separator: "+").map(String.init), id: \.self) { key in
                        Text(key)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .padding(.horizontal, RotaTokens.Space.l).frame(height: 36)
                            .background(RotaTokens.fieldFill, in: RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous).strokeBorder(RotaTokens.hairline))
                    }
                } else { Text("Open your HUD with the gesture you set up") }
            }
            instruction(2) { Text("Flick one finger toward a tile, then lift") }
            HStack(spacing: RotaTokens.Space.s) {
                Image(systemName: model.swiped ? "checkmark.circle.fill" : "circle.dotted")
                    .foregroundStyle(model.swiped ? Color.green : Color.secondary)
                Text(swipeStatus).font(.callout.weight(.medium))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding-hud-status")
            .padding(RotaTokens.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RotaTokens.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: RotaTokens.Radius.l, style: .continuous))
            if model.needsInputMonitoring {
                RotaCard("Input Monitoring", systemImage: "keyboard", subtitle: "Lets Rota read your Navigator.",
                         accessory: { permissionBadge(model.inputMonitoring, grantedText: "On", missingText: "Off").accessibilityIdentifier("onboarding-input-monitoring-status") }) {
                    VStack(alignment: .leading, spacing: RotaTokens.Space.m) {
                        Button("Open System Settings") { model.openInputMonitoringSettings() }
                            .accessibilityIdentifier("onboarding-input-monitoring-open")
                        Text(model.inputMonitoringOpenFailed
                             ? "Open System Settings → Privacy & Security → Input Monitoring yourself."
                             : "If macOS asks to quit and reopen Rota, setup continues here.")
                            .font(.caption).foregroundStyle(model.inputMonitoringOpenFailed ? Color.orange : Color.secondary)
                    }
                }
            } else if let problem = model.inputProblem, !model.swiped {
                HStack(spacing: RotaTokens.Space.l) {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("onboarding-input-problem")
                    Spacer()
                    Button("Reconnect") { model.reconnect() }.accessibilityIdentifier("onboarding-reconnect")
                }
            }
        }
    }

    private var swipeStatus: String {
        if model.swiped { return "That's it. Rota is ready." }
        return model.hudOpened ? "HUD opened. Now flick toward a tile." : "Waiting for the HUD…"
    }

    private func instruction<Content: View>(_ number: Int, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: RotaTokens.Space.l) {
            Text("\(number)").font(.callout.weight(.semibold)).foregroundStyle(RotaTokens.accent)
                .frame(width: 26, height: 26)
                .background(RotaTokens.accent.opacity(0.1), in: Circle())
            content()
        }
        .font(.title3)
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }

    private var extras: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.xl) {
            Text("Optional. Macro packs add ready-made shortcuts for any gesture or HUD tile.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.environment.builtInPacks.isEmpty {
                Text("No built-in packs were found in this build. Import packs later from Actions → Add action.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                RotaCard("Built-in packs", systemImage: "shippingbox") {
                    VStack(alignment: .leading, spacing: RotaTokens.Space.l) {
                        ForEach(model.environment.builtInPacks) { pack in
                            Toggle(pack.name, isOn: Binding(
                                get: { model.selectedPackIDs.contains(pack.id) },
                                set: { _ in model.togglePack(pack.id) }))
                                .accessibilityIdentifier("onboarding-pack-\(MacroPack.slug(pack.name))")
                        }
                    }
                }
            }
            if let result = model.packImport {
                VStack(alignment: .leading, spacing: RotaTokens.Space.s) {
                    if !result.imported.isEmpty {
                        Label("Imported " + result.imported.joined(separator: ", ") + ". Find them under Macros in the actions table.", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(result.failed, id: \.self) { failure in
                        Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("onboarding-pack-result")
            }
            Text("Add more packs from Actions → Add action. Use several Macs? Turn on sync in Sync & backup.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
