import Foundation

@main struct SettingsMergeTests {
    static func check(_ value: Bool, _ message: String = "", line: UInt = #line) { precondition(value, "line \(line): " + message) }
    static func binding(_ letter: String, key: UInt16, id: UUID = UUID()) -> ActionBinding {
        ActionBinding(id: id, trigger: BindingTrigger(keyboard: RecordedShortcut(keyCode: key, modifiers: 1 << 20, keyLabel: letter)),
                      action: BindingAction(kind: .openApp, bundleID: "com.example." + letter, name: letter))
    }
    static func main() throws {
        let factory = try AppConfiguration.parse(String(contentsOfFile: "Rota/DefaultConfiguration.yaml", encoding: .utf8))
        /// One "default" profile, edited through the app's own types.
        func edited(_ start: AppConfiguration, _ change: (inout StoredSettings) -> Void) throws -> AppConfiguration {
            var tree = try PortableSettings.configuration(PortableSettings.tree(start), activeID: nil)
            change(&tree.settings); tree.profiles![0].settings = tree.settings
            return tree
        }
        func merge(_ base: AppConfiguration, _ local: AppConfiguration, _ remote: AppConfiguration, preferLocal: Bool = true) throws -> SettingsMerge.Result {
            try SettingsMerge.resolve(base: PortableSettings.tree(base), local: PortableSettings.tree(local), remote: PortableSettings.tree(remote),
                                      preferLocal: preferLocal, activeID: nil)
        }
        let base = try edited(factory) { $0.websiteBookmarks = [BindingAction(kind: .openURL, name: "One", url: "https://one.example"),
                                                                BindingAction(kind: .openURL, name: "Two", url: "https://two.example")] }

        // A tree survives encoding, and dictionary order never looks like a change.
        let tree = try PortableSettings.tree(base)
        check(try SettingsTree(json: tree.json()) == tree)
        for _ in 0..<20 { check(try PortableSettings.tree(base) == tree, "canonical") }

        // What belongs to one Mac is not part of the document.
        var machine = base
        machine.settings.enabled.toggle(); machine.settings.launchAtLogin.toggle(); machine.profiles![0].settings = machine.settings
        check(try PortableSettings.tree(machine) == tree, "pausing Rota is not an edit")
        var two = base
        two.profiles!.append(ConfigurationProfile(id: "work", name: "Work", settings: base.settings, shortcuts: base.shortcuts))
        var switched = two; switched.activeConfigurationID = "work"
        check(try PortableSettings.tree(two) == PortableSettings.tree(switched), "switching profiles is not an edit")
        check(try PortableSettings.configuration(PortableSettings.tree(two), activeID: "work").activeConfigurationID == "work")
        check(try PortableSettings.configuration(PortableSettings.tree(two), activeID: "gone").activeConfigurationID == "default")

        // Different edits combine.
        let faster = try edited(base) { $0.normal.cursorSpeed = 0.9 }
        let bound = try edited(base) { $0.actionBindings = ($0.actionBindings ?? []) + [binding("K", key: 40)] }
        var result = try merge(base, faster, bound)
        check(result.configuration.settings.normal.cursorSpeed == 0.9 && result.configuration.settings.actionBindings!.contains { $0.action.name == "K" })
        check(result.conflicts.isEmpty && !result.tookWholeSide)
        // Additions to the same list combine; deletions stay deleted.
        let added = try edited(base) { $0.addWebsiteBookmarks([BindingAction(kind: .openURL, name: "Three", url: "https://three.example")]) }
        let removed = try edited(base) { $0.websiteBookmarks!.removeAll { $0.name == "One" } }
        result = try merge(base, added, removed)
        check(result.configuration.settings.websiteBookmarks!.map(\.name) == ["Two", "Three"], "\(result.configuration.settings.websiteBookmarks!.map(\.name))")
        // Both changed one value: the newer edit wins and is reported.
        let slower = try edited(base) { $0.normal.cursorSpeed = 0.2 }
        check(try merge(base, faster, slower, preferLocal: true).configuration.settings.normal.cursorSpeed == 0.9)
        result = try merge(base, faster, slower, preferLocal: false)
        check(result.configuration.settings.normal.cursorSpeed == 0.2 && result.conflicts.count == 1 && result.conflicts[0].contains("cursor speed"), "\(result.conflicts)")
        // An edit beats a deletion, whichever is newer.
        let renamed = try edited(base) { $0.websiteBookmarks![0].name = "Uno" }
        for prefer in [true, false] {
            check(try merge(base, removed, renamed, preferLocal: prefer).configuration.settings.websiteBookmarks!.contains { $0.name == "Uno" })
        }
        // Two Macs putting different actions on one key cannot both be kept.
        let first = try edited(base) { $0.actionBindings = ($0.actionBindings ?? []) + [binding("J", key: 38)] }
        let second = try edited(base) { $0.actionBindings = ($0.actionBindings ?? []) + [binding("J", key: 38)]; $0.normal.scrollMultiplier = 0.5 }
        result = try merge(base, first, second)
        check(result.configuration.settings.actionBindings!.filter { $0.trigger.keyboard?.keyLabel == "J" }.count == 1, "still valid")
        check(result.configuration.settings.normal.scrollMultiplier == 0.5 && !result.tookWholeSide, "everything else still combines")
        // A shortcut is one value: never one Mac's key with another's modifiers.
        func shortcut(_ change: (inout ProfileShortcut) -> Void) throws -> AppConfiguration {
            var copy = try edited(base) { _ in }
            change(&copy.shortcuts.normal); copy.profiles![0].shortcuts = copy.shortcuts
            return copy
        }
        let otherKey = try shortcut { $0.keyCode = 11 }, otherModifiers = try shortcut { $0.modifiers = 1 << 20 }
        for prefer in [true, false] {
            result = try merge(base, otherKey, otherModifiers, preferLocal: prefer)
            check(result.configuration.shortcuts.normal == (prefer ? otherKey : otherModifiers).shortcuts.normal, "\(result.configuration.shortcuts.normal)")
        }
        // Tiles: different slots combine.
        func tile(_ index: Int, _ name: String) -> (inout StoredSettings) -> Void {
            { settings in
                var explorer = settings.appExplorer ?? AppExplorerSettings()
                explorer.favorites.removeAll { $0.direction == ExplorerSlot.allCases[index] }
                explorer.favorites.append(AppExplorerFavorite(direction: ExplorerSlot.allCases[index], bundleID: "com.example." + name, name: name))
                settings.appExplorer = explorer
            }
        }
        result = try merge(base, edited(base, tile(0, "north")), edited(base, tile(3, "east")))
        check(Set(result.configuration.settings.appExplorer!.favorites.map(\.name)).isSuperset(of: ["north", "east"]))

        // A setting only a newer Rota knows survives an edit made here.
        var newer = tree
        guard case .array(var profiles)? = newer["profiles"] else { fatalError() }
        profiles[0]["settings"]?["futureSetting"] = .string("kept")
        profiles[0]["settings"]?["normal"]?["futureCurve"] = .number(3)
        newer["profiles"] = .array(profiles)
        let state = SyncState(token: "1", base: tree, remote: newer, seen: tree.digest, editedAt: 5)
        let plan = try SyncPlan.make(local: PortableSettings.tree(faster), remote: SyncRemote(token: "1", content: .unchanged), state: state, activeID: nil, localEditedAt: 5)
        let kept = plan.tree["profiles"]!.items![0]["settings"]!
        check(plan.upload && plan.apply == nil && plan.conflicts.isEmpty)
        check(kept["futureSetting"] == .string("kept") && kept["normal"]!["futureCurve"] == .number(3) && kept["normal"]!["cursorSpeed"] == .number(0.9))
        check(try SyncState(archived: state.archived()) == state)
        print("Settings merge passed: per-Mac values excluded, combined edits, list additions and deletions, newer edit wins, invalid combinations avoided, future settings preserved.")
    }
}
