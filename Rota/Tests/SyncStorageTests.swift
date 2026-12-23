import Foundation

@main struct SyncStorageTests {
    static func check(_ value: Bool) { precondition(value) }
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
        print("Sync storage passed: stable fingerprints, one copy of each profile, older files load.")
    }
}
