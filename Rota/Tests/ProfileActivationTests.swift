import AppKit
import Carbon
import Foundation

@main
struct ProfileActivationTests {
    @MainActor static func main() throws {
        let defaults = [ProfileShortcut(keyCode: 79), ProfileShortcut(keyCode: 80), ProfileShortcut(keyCode: 90)]
        let primary = [ProfileShortcut(keyCode: 0, modifiers: 256, enabled: true), defaults[1], defaults[2]]
        let custom = [ProfileShortcut(keyCode: 1, modifiers: 256, enabled: true), defaults[0], ProfileShortcut(keyCode: 64)]
        let inherited = HotKeyManager.resolvedActions(for: 100, defaults: defaults, saved: [1: primary, 100: custom], customTapProfiles: [])
        precondition(inherited == primary)
        precondition(HotKeyManager.resolvedActions(for: 100, defaults: defaults, saved: [1: primary, 100: custom], customTapProfiles: [100]) == [custom[0], custom[1], primary[2]])
        precondition(HotKeyManager.resolvedActions(for: 1, defaults: defaults, saved: [1: primary], customTapProfiles: []) == primary)
        let profileDrag = ProfileShortcut(keyCode: 106, modifiers: 256, enabled: true)
        precondition(HotKeyManager.resolvedActions(for: 1, defaults: defaults, saved: [1: primary], customTapProfiles: [], dragShortcut: profileDrag)[2] == profileDrag)
        precondition(HotKeyManager.resolvedActions(for: 100, defaults: defaults, saved: [1: primary, 100: custom], customTapProfiles: [100], dragShortcut: profileDrag)[2] == profileDrag)
        print("Click shortcut inheritance passed; keyboard drag is profile-wide across layers.")
        let legacy = try JSONDecoder().decode(ProfileShortcut.self, from: Data("{\"keyCode\":64,\"modifiers\":0,\"enabled\":true}".utf8))
        precondition(legacy.holdToActivate == nil)
        var state = ProfileActivationState()
        precondition(state.active == 1)
        precondition(state.handle(id: 2, down: true, hold: false) == 2)
        precondition(state.handle(id: 2, down: true, hold: false) == 2) // Ignore repeats.
        precondition(state.handle(id: 2, down: false, hold: false) == 2)
        precondition(state.handle(id: 1, down: true, hold: true) == 1)
        precondition(state.handle(id: 1, down: false, hold: true) == 2) // Restore latched profile.
        precondition(state.handle(id: 2, down: true, hold: false) == 1)
        precondition(state.handle(id: 2, down: false, hold: false) == 1)
        precondition(state.handle(id: 1, down: true, hold: false) == 2) // Normal toggles too.
        precondition(state.handle(id: 1, down: false, hold: false) == 2)
        state = ProfileActivationState()
        precondition(state.handle(id: 2, down: true, hold: true) == 2)
        precondition(state.handle(id: 1, down: true, hold: true) == 1)
        precondition(state.handle(id: 1, down: false, hold: true) == 2)
        precondition(state.handle(id: 2, down: false, hold: true) == 1)
        precondition(state.handle(id: 100, down: true, hold: false) == 100)
        precondition(state.handle(id: 100, down: false, hold: false) == 100)
        precondition(state.handle(id: 101, down: true, hold: true) == 101)
        precondition(state.handle(id: 101, down: false, hold: true) == 100)
        precondition(state.handle(id: 2, down: true, hold: false) == 2)
        precondition(state.handle(id: 2, down: false, hold: false) == 2)
        precondition(state.handle(id: 2, down: true, hold: false) == 100)
        precondition(state.handle(id: 2, down: false, hold: false) == 100)
        print("Profile activation tests passed: legacy decoding, toggles, repeat suppression, mixed modes, overlapping holds.")
        state = ProfileActivationState(defaultID: 100)
        precondition(state.active == 100)
        precondition(state.handle(id: 1, down: true, hold: true) == 1)
        precondition(state.handle(id: 1, down: false, hold: true) == 100)
        precondition(state.handle(id: 2, down: true, hold: false) == 2)
        precondition(state.handle(id: 2, down: false, hold: false) == 2)
        precondition(state.handle(id: 2, down: true, hold: false) == 100)
        let newDefaultActions = HotKeyManager.resolvedActions(for: 2, defaults: defaults, saved: [100: custom], customTapProfiles: [], defaultID: 100)
        precondition(newDefaultActions == custom)
        print("Selectable default passed: initial activation, hold release, tap toggle, inherited shortcuts.")
        try registrationTests()
    }

    /// Uses a fake registrar, so no real key is taken from this Mac.
    @MainActor static func registrationTests() throws {
        let suite = "local.rota.activation-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ShortcutSettings(defaults: defaults)
        settings.precision = ProfileShortcut(keyCode: 100, modifiers: 256, enabled: true)
        settings.additional = [100: ProfileShortcut(keyCode: 100, modifiers: 256, enabled: true),
                               101: ProfileShortcut(keyCode: 101, modifiers: 256, enabled: true)]
        ShortcutSettings.shared = settings
        let keys = HotKeyManager()
        var live = Set<HotKeyManager.Registration>()
        var refs: [EventHotKeyRef: HotKeyManager.Registration] = [:]
        var refused = Set<UInt32>()
        var nextRef = 0x1000
        var registered = 0
        var released = 0
        keys.registerKey = { key in
            if refused.contains(key.keyCode) || live.contains(where: { $0.combination == key.combination }) { return (-9878, nil) }
            registered += 1
            let ref = EventHotKeyRef(bitPattern: nextRef)!
            nextRef += 16
            live.insert(key); refs[ref] = key
            return (0, ref)
        }
        keys.unregisterKey = { ref in released += 1; live.remove(refs.removeValue(forKey: ref)!) }
        func named(_ name: String, _ code: UInt16, _ modifiers: UInt64 = 1 << 20) -> NamedHotkey {
            var entry = NamedHotkey(name: name, shortcut: RecordedShortcut(keyCode: 8, modifiers: 1 << 20, keyLabel: "C"))
            entry.activationShortcut = RecordedShortcut(keyCode: code, modifiers: modifiers, keyLabel: name)
            return entry
        }
        func holds(_ code: UInt32) -> Bool { live.contains { $0.keyCode == code } }
        var macros = (0..<20).map { named("Macro \($0)", UInt16(0 + $0)) }
        keys.configureNamedHotkeys(macros)
        // The app installs once per launch, so a failure must recover by itself.
        let installHandler = keys.installHandler
        var attempts = 0
        keys.installHandler = { _, _, _ in attempts += 1; return -9999 }
        keys.install()
        precondition(live.isEmpty && settings.error?.contains("cannot receive hotkeys") == true)
        keys.installHandler = { attempts += 1; return installHandler($0, $1, &$2) }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        precondition(attempts == 2, "Retried once on activation, then left installed; got \(attempts)")
        precondition(holds(101), "One duplicated layer key must not disable the others")
        precondition(settings.error?.contains("same shortcut as another layer") == true)
        settings.additional = [101: ProfileShortcut(keyCode: 101, modifiers: 256, enabled: true)]
        precondition(settings.error == nil && live.filter { $0.kind == .named }.count == 20)

        registered = 0; released = 0
        macros[3].activationShortcut = RecordedShortcut(keyCode: 122, modifiers: 0, keyLabel: "F1")
        keys.configureNamedHotkeys(macros)
        precondition(registered == 1 && released == 1, "One edit touches one key, not \(registered)")
        keys.setCustomTapProfiles([101])
        precondition(registered == 1 && released == 1, "Unchanged keys stay registered")

        // Two keys can trade combinations in one edit.
        macros.swapAt(0, 1)
        keys.configureNamedHotkeys(macros)
        precondition(live.filter { $0.kind == .named }.count == 20 && settings.error == nil)

        // Every failure is reported, not just the last, and is retried.
        refused = [120, 99]
        keys.configureNamedHotkeys(macros + [named("Alpha", 120), named("Beta", 99), named("Bare", 9, 0), named("Good", 118)])
        precondition(holds(118))
        for name in ["Alpha", "Beta", "Bare"] { precondition(settings.error?.contains(name) == true, "\(name) failed silently") }
        refused = []
        keys.configureNamedHotkeys(macros + [named("Alpha", 120), named("Beta", 99), named("Good", 118)])
        precondition(settings.error == nil && holds(120) && holds(99) && holds(118))

        // A layer key may claim a combination a macro held, and give it back.
        settings.additional[101] = ProfileShortcut(keyCode: 118, modifiers: 256, enabled: true)
        precondition(live.first { $0.keyCode == 118 }?.kind == .profile)
        precondition(settings.error?.contains("Good") == true)
        settings.additional[101] = ProfileShortcut(keyCode: 101, modifiers: 256, enabled: true)
        precondition(live.first { $0.keyCode == 118 }?.kind == .named && settings.error == nil)

        NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
        precondition(live.isEmpty, "Recording frees every key")
        NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
        precondition(holds(101) && live.filter { $0.kind == .named }.count == 23)
        print("Hotkey registration passed: minimal re-registration, duplicate isolation, reported failures, retry, recording.")
    }
}
