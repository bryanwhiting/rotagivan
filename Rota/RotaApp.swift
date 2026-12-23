import AppKit
import ApplicationServices
import Combine
import SwiftUI

@main
struct RotaApp: App {
    @NSApplicationDelegateAdaptor(CloneDelegate.self) private var delegate
    @StateObject private var store: SettingsStore
    @StateObject private var hid: NavigatorHIDManager
    @StateObject private var sync: SettingsSync
    private let runtime = RotaRuntime()

    init() {
        AppleTrackpadInput.preserveLegacySettings()
        SettingsPersistence.bootstrap()
        let factory = try? AppConfiguration.factory()
        try? factory?.seedIfNeeded(SettingsPersistence.defaults)
        ShortcutSettings.shared = ShortcutSettings(defaults: SettingsPersistence.defaults)
        let store = SettingsStore(defaults: SettingsPersistence.defaults, factorySettings: factory?.settings)
        store.captureShortcuts = { ShortcutConfiguration(.shared) }
        store.restoreShortcuts = { keys in
            ShortcutSettings.shared.replaceConfiguration(normal: keys.normal, precision: keys.precision,
                actions: keys.actions, additional: keys.additional, profileActions: keys.profileActions,
                holdToActivate: keys.holdToActivate, dragShortcut: keys.dragShortcut,
                defaultID: store.defaultProfileID)
        }
        _store = StateObject(wrappedValue: store)
        let hid = NavigatorHIDManager(store: store)
        _hid = StateObject(wrappedValue: hid)
        let sync = SettingsSync(store: store, hid: hid, defaults: SettingsPersistence.defaults, automatic: true)
        _sync = StateObject(wrappedValue: sync)
        // Defer until SwiftUI has installed and retained its state objects, but
        // do not depend on either the settings window or menu being presented.
        DispatchQueue.main.async {
            VoiceApplicationIndex.shared.start()
            MCPSettingsTools.trackpads = (suspend: { hid.stop() }, resume: { if store.settings.enabled { hid.start() } })
            MCPSettingsTools.access = sync.agentAccess
            MCPBridgeServer.shared.attach(store: store, applications: { VoiceApplicationIndex.shared.applications })
            LocalUsageTracker.shared.actionCatalogue = {
                VoiceActionRegistry.make(settings: store.settings, applications: VoiceApplicationIndex.shared.applications,
                    includeInactiveApplications: true).map {
                    UsageActionTotal(id: VoiceRegisteredAction.id(for: $0.action), name: LocalUsageTracker.actionName($0.action), count: 0, lastUsed: nil)
                }
            }
            LocalUsageTracker.shared.start()
            sync.start()
            UpdateChecker.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup("Rota", id: "settings") {
            ContentView(store: store, hid: hid, sync: sync)
                .onAppear { start(); settingsAppeared() }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 940, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Rota") { showRotaAboutPanel() }
                Button("Check for Updates…") { UpdateChecker.shared.checkNow() }
            }
        }

        WindowGroup("Activity", id: "activity") {
            LocalUsageView().buttonStyle(.rotaSecondary).toggleStyle(.rotaCheckbox)
        }
        .defaultSize(width: 740, height: 700)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            NavigatorPanel(store: store, hid: hid)
        } label: {
            RotaMenuBarLabel(store: store)
                // The menu-bar label exists for the lifetime of the app, even
                // when Settings is never opened. Restore the saved sync login
                // here without transferring settings; the window call is an idempotent fallback.
                .onAppear { sync.start(); start() }
        }
        .menuBarExtraStyle(.window)
    }

    /// Runs once per launch, from whichever appears first: the menu-bar label
    /// or the Settings window.
    private func start() {
        guard runtime.begin() else { return }
        delegate.onQuit = { MCPBridgeServer.shared.stop(); hid.stop(); ChromeTabRecency.shared.stop(); SlackChannelRecents.shared.stop() }
        delegate.beforeQuit = {
            await LocalUsageTracker.shared.prepareToQuit()
            await sync.prepareToQuit()
        }
        sync.start()
        ChromeTabRecency.shared.start()
        SlackChannelRecents.shared.start()
        WindowTiling.onDeferredError = { AppExplorerController.showWindowError($0) }
        runtime.connect(store: store, hid: hid)
        MacroPackImport.registerPickerTools()
        if store.settings.enabled { hid.start() }
    }

    private func settingsAppeared() {
        // Opening Settings retries a trackpad that could not start earlier.
        if store.settings.enabled { hid.start() }
        // First launch: the welcome tour (which covers permissions and the
        // device choice). Later launches fall back to the Accessibility setup
        // whenever permission or the input review is still missing.
        OnboardingController.shared.attach(store: store, hid: hid, sync: sync, defaults: SettingsPersistence.defaults)
        if OnboardingController.shared.shouldPresentAtLaunch { OnboardingController.shared.present() }
        else if hid.needsOnboarding { hid.presentOnboarding() }
    }
}

/// Global hotkeys, for the life of the app. They follow the settings store
/// directly, so a change made by sync, an agent or the menu-bar panel takes
/// effect with every window closed.
@MainActor final class RotaRuntime {
    let hotKeys = HotKeyManager()
    private let poster = EventPoster()
    private var started = false
    private var settings: AnyCancellable?

    /// True the first time only.
    func begin() -> Bool {
        defer { started = true }
        return !started
    }

    func connect(store: SettingsStore, hid: NavigatorHIDManager) {
        hotKeys.onProfileChanged = { id in store.setActiveProfile(id) }
        hotKeys.profileName = { id in store.profiles.first { $0.id == id }?.name }
        hotKeys.onAction = { id, down in hid.keyboardAction(id, down: down) }
        hotKeys.onExplorerHold = { down in hid.explorerHold(down) }
        hotKeys.onHUDLayer = { id in hid.openHUDLayer(id, fromKeyboard: true) }
        hotKeys.onBindingAction = { hid.executeBindingAction($0, fromKeyboard: true) }
        hotKeys.onHUDKey = { keyCode, modifiers, down in
            hid.processVisibleHUDHotkey(keyCode: keyCode, modifiers: modifiers, down: down)
        }
        hotKeys.onNamedHotkey = { [poster] id in
            guard let action = store.settings.resolvedHotkeyDictionary.first(where: { $0.id == id }) else { return }
            poster.performMacro(action)
        }
        Self.configure(hotKeys, with: store.settings)
        // `$settings` fires before the store holds the new value, and a new
        // default layer calls back into the store, so apply it one turn later.
        settings = store.$settings.dropFirst().receive(on: DispatchQueue.main)
            .sink { [hotKeys] in Self.configure(hotKeys, with: $0) }
        hotKeys.install()
    }

    private static func configure(_ hotKeys: HotKeyManager, with settings: StoredSettings) {
        hotKeys.configureProfiles(defaultID: settings.resolvedDefaultProfileID, customTaps: settings.customTapProfiles ?? [], availableIDs: Set(settings.availableLayerIDs))
        hotKeys.configureHUDLayers(settings.enabled ? settings.appExplorer?.holdLayers ?? [] : [])
        hotKeys.configureNamedHotkeys(settings.enabled ? settings.resolvedHotkeyDictionary : [])
        hotKeys.configureActionBindings(settings.enabled ? settings.actionBindings ?? [] : [])
    }
}

/// Bring the open Settings window forward, or open one. `openWindow` alone adds
/// another Settings window every time.
@MainActor func showSettingsWindow(_ openWindow: OpenWindowAction) {
    NSApp.activate(ignoringOtherApps: true)
    func existing() -> NSWindow? {
        NSApp.windows.first { $0.title == "Rota" && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
    }
    if let window = existing() { window.makeKeyAndOrderFront(nil); return }
    openWindow(id: "settings")
    DispatchQueue.main.async { existing()?.makeKeyAndOrderFront(nil) }
}

struct NavigatorPanel: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var hid: NavigatorHIDManager
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var timer = FocusTimer.shared
    @Environment(\.openWindow) private var openWindow
    @State private var trusted = AXIsProcessTrusted()

    private var connected: Bool {
        if hid.appleTrackpadConnected { return true }
        if case .connected = hid.state { return true }
        return false
    }

    private var status: String {
        if hid.appleTrackpadConnected {
            if case .connected = hid.state { return "Both connected" }
            return "Apple trackpad"
        }
        switch hid.state {
        case .connected: return "Connected"
        case .looking: return "Searching"
        case .stopped: return "Disabled"
        case .error: return "Disconnected"
        }
    }

    /// What needs attention, or nil while a trackpad works.
    private var problem: String? {
        guard store.settings.enabled, !connected else { return nil }
        if case .error(let message) = hid.state { return message }
        return hid.appleTrackpadEnabled ? hid.appleTrackpadStatus : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "safari").font(.system(size: 23, weight: .light)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rota").font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text(AppVersion.display).font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .help(AppVersion.buildDetails)
                        .accessibilityIdentifier("rota-version")
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(connected ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(status).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }.padding(7).background(.quaternary.opacity(0.4), in: Capsule())
            }
            if !trusted {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Accessibility permission").font(.caption)
                    Spacer(minLength: 0)
                    Button("Grant") {
                        hid.presentOnboarding { trusted = true }
                    }.buttonStyle(.rotaPrimary).controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            } else if let problem {
                Text(problem).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("Enable", isOn: Binding(get: { store.settings.enabled }, set: {
                store.settings.enabled = $0
                $0 ? hid.start() : hid.stop()
            }))
            .toggleStyle(.rotaSwitch).controlSize(.small)

            RotaSelect("Profile", selection: Binding(get: { store.activeConfigurationID }, set: { id in
                NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
                hid.stop()
                store.selectConfiguration(id)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
                    if store.settings.enabled { hid.start() }
                }
            }), options: store.configurationProfiles.map { RotaOption($0.name, value: $0.id) }, fill: true)
            if store.activeProfileID != store.defaultProfileID {
                Text("\(store.activeProfileName) layer active").font(.caption).foregroundStyle(.secondary)
            }
            // These two apply to the Navigator only; macOS owns Apple pointer speed.
            if store.settings.resolvedDevices.navigatorEnabled {
                speedSlider("Slow speed", value: curveEndpoint(fast: false), scale: .cursorGain, fractionDigits: 1)
                    .help("Navigator pointer speed for slow movements")
                speedSlider("Fast speed", value: curveEndpoint(fast: true), scale: .cursorGain, fractionDigits: 1)
                    .help("Navigator pointer speed for fast movements")
            }
            Divider()
            if let endsAt = timer.endsAt {
                HStack(spacing: 10) {
                    Image(systemName: "timer").foregroundStyle(.teal)
                    Text("Timer").font(.caption.weight(.semibold))
                    Spacer()
                    Text(endsAt, style: .timer).font(.caption.monospacedDigit())
                    Button("Cancel") { timer.cancel() }.buttonStyle(.rotaLink).font(.caption)
                        .accessibilityLabel("Cancel timer")
                        .accessibilityIdentifier("menu-timer-cancel")
                }
            }
            LocalUsageMenuSection()
            Divider()
            HStack {
                Button("Settings…") { showSettingsWindow(openWindow) }.buttonStyle(.rotaLink)
                if let release = updates.available {
                    Button("Update to \(release.version)…") { UpdateChecker.shared.checkNow() }
                        .buttonStyle(.rotaLink).fontWeight(.semibold)
                        .help("Rota \(release.version) (\(release.build)) is available")
                        .accessibilityIdentifier("menu-update-available")
                } else {
                    Button("Updates…") { UpdateChecker.shared.checkNow() }.buttonStyle(.rotaLink)
                        .help("Check for Updates")
                }
                Spacer()
                if store.settings.enabled {
                    Button("Reconnect") { trusted = AXIsProcessTrusted(); hid.stop(); hid.start() }
                        .buttonStyle(.rotaLink)
                }
                Button("Quit") { hid.stop(); NSApp.terminate(nil) }.buttonStyle(.rotaLink)
            }.font(.caption)
        }
        .padding(16)
        .frame(width: 300)
        .tint(.primary)
        .toggleStyle(.rotaCheckbox)
        .buttonStyle(.rotaSecondary)
        .onAppear { trusted = AXIsProcessTrusted() }
    }

    private func curveEndpoint(fast: Bool) -> Binding<Double> {
        Binding(get: {
            let curve = store.activeProfile.resolvedCursorResponse
            return fast ? curve.fastGain : curve.fineGain
        }, set: { gain in
            var motion = store.activeProfile
            var curve = motion.resolvedCursorResponse
            curve.setEndpoint(fast: fast, gain: gain)
            motion.cursorResponse = curve
            store.updatePointerMotion(motion)
        })
    }

    private func speedSlider(_ title: String, value: Binding<Double>, scale: SettingsScale, fractionDigits: Int = 0) -> some View {
        let precision = pow(10.0, Double(fractionDigits))
        let percentage = Binding(get: { scale.percentage(for: value.wrappedValue) }, set: {
            guard $0.isFinite else { return }
            value.wrappedValue = scale.value(for: ($0 * precision).rounded() / precision)
        })
        return VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(percentage.wrappedValue, format: .number.precision(.fractionLength(fractionDigits))).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            Slider(value: percentage, in: 0...100).controlSize(.small)
                .accessibilityLabel(title)
        }
    }
}

/// The menu-bar label stays mounted even when every settings window is closed.
struct RotaMenuBarLabel: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject private var timer = FocusTimer.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: store.activeProfileID != store.defaultProfileID ? "safari.fill" : "safari")
                .accessibilityLabel("Rota — \(store.activeProfileName) layer")
            if let endsAt = timer.endsAt {
                // A running timer replaces the version with its countdown.
                Text(endsAt, style: .timer).monospacedDigit()
                    .help("Timer: \(timer.minutes) min, ends at " + endsAt.formatted(date: .omitted, time: .shortened))
                    .accessibilityIdentifier("rota-menu-timer")
            } else {
                Text(AppVersion.versionLabel)
                    .help(AppVersion.buildDetails)
                    .accessibilityIdentifier("rota-menu-version")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openHUDSettingsRequested)) { _ in
            showSettingsWindow(openWindow)
        }
    }
}

final class CloneDelegate: NSObject, NSApplicationDelegate {
    var onQuit: (() -> Void)?
    var beforeQuit: (() async -> Void)?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let beforeQuit else { return .terminateNow }
        // A stalled save or sync must never leave the app half-quit, where it
        // also ignores every later Quit. Give cleanup a few seconds, then exit.
        var replied = false
        let reply = { if !replied { replied = true; sender.reply(toApplicationShouldTerminate: true) } }
        Task { @MainActor in await beforeQuit(); reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { reply() }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        VoiceApplicationIndex.shared.stop()
        onQuit?()
    }
}

@MainActor
func showRotaAboutPanel() {
    NSApp.orderFrontStandardAboutPanel(options: [
        .applicationVersion: AppVersion.versionLabel,
        .version: AppVersion.build,
        .credits: NSAttributedString(string: AppVersion.buildDetails)
    ])
    NSApp.activate(ignoringOtherApps: true)
}
