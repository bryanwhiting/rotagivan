import Foundation

@main struct SyncStorageTests {
    static func check(_ value: Bool, line: UInt = #line) { precondition(value, "line \(line)") }
    static func main() throws {
        let config = try AppConfiguration.parse(String(contentsOfFile: "Rota/DefaultConfiguration.yaml", encoding: .utf8))
        var machine = config
        machine.settings.enabled.toggle(); machine.settings.launchAtLogin.toggle()
        check(try machine.syncFingerprint() == config.syncFingerprint())
        var profiles = config
        profiles.activeConfigurationID = "default"
        profiles.profiles = [ConfigurationProfile(id: "default", name: "Default", settings: config.settings, shortcuts: config.shortcuts)]
        var renamed = profiles
        renamed.profiles![0].settings.enabled.toggle()
        check(try profiles.syncFingerprint() == renamed.syncFingerprint())
        renamed.profiles![0].name = "Renamed"
        check(try profiles.syncFingerprint() != renamed.syncFingerprint())
        var order = config
        order.settings.profileNames = [1: "One", 2: "Two", 100: "Three"]
        order.settings.customTapProfiles = [1, 2]
        var reordered = order
        reordered.settings.profileNames = [100: "Three", 2: "Two", 1: "One"]
        reordered.settings.customTapProfiles = [2, 1]
        check(try order.syncFingerprint() == reordered.syncFingerprint())
        // The file lists each profile once, and files that repeat the active one still load.
        let yaml = try profiles.yaml()
        check(!yaml.contains("\nsettings:") && !yaml.contains("\nshortcuts:"))
        check(try AppConfiguration.parse(yaml).syncFingerprint() == profiles.syncFingerprint())
        let whole = String(decoding: try JSONEncoder().encode(profiles), as: UTF8.self)
        check(try AppConfiguration.parse(whole).syncFingerprint() == profiles.syncFingerprint())
        do { _ = try AppConfiguration.parse(yaml.replacingOccurrences(of: "activeConfigurationID: default", with: "activeConfigurationID: missing")); fatalError("missing profile accepted") }
        catch is ConfigurationError {}
        // A value an earlier version or ZSA's app stored must not stop sync for good.
        var fast = profiles
        fast.settings.normal.cursorAcceleration = 2.5
        fast.settings.precision.fineCursorAcceleration = 0.4
        fast.profiles![0].settings = fast.settings
        do { _ = try fast.yaml(); fatalError("out-of-range value exported") } catch is ConfigurationError {}
        let repaired = try fast.repaired()!
        check(repaired.settings.normal.cursorAcceleration == 1.4 && repaired.profiles![0].settings.precision.fineCursorAcceleration == 1)
        check(repaired.settings.normal.cursorSpeed == fast.settings.normal.cursorSpeed)
        _ = try repaired.yaml()
        check(try profiles.repaired() == nil)
        var command = config, opens = BindingAction.openURL("https://example.com")
        opens.targetBrowserBundleID = "com.example.app"
        command.settings.applicationCommands = [ApplicationCommand(bundleID: "com.example.app", appName: "App", name: "Do it",
            detail: String(repeating: "long ", count: 300), action: opens)]
        check(command.settings.applicationCommands![0].isValid)
        _ = try command.yaml()
        // Signing out lasts, even when macOS keeps the login saved by Rotagivan.
        for deletable in [true, false] {
            var stored: [String: Data] = [SyncKeychain.legacyService: try JSONEncoder().encode(SyncAccount(token: "t", userID: "u", email: "e", expiresAt: 1, master: Data([1])))]
            let items = SyncKeychain.Items(read: { service, _, _ in stored[service] }, save: { data, service, _ in stored[service] = data }, remove: { service, _ in
                if service == SyncKeychain.legacyService, !deletable { return errSecInvalidOwnerEdit }
                return stored.removeValue(forKey: service) == nil ? errSecItemNotFound : errSecSuccess
            })
            check(try SyncKeychain.read(server: "s", items: items)?.userID == "u")
            try SyncKeychain.remove(server: "s", items: items)
            check(try SyncKeychain.read(server: "s", items: items) == nil)
            check(stored[SyncKeychain.service].map { !String(decoding: $0, as: UTF8.self).contains("token") } ?? true)
            try SyncKeychain.save(SyncAccount(token: "n", userID: "new", email: "e", expiresAt: 1), server: "s", items: items)
            check(try SyncKeychain.read(server: "s", items: items)?.userID == "new")
        }
        print("Sync storage passed: stable fingerprints, one copy of each profile, older files load.")
    }
}
