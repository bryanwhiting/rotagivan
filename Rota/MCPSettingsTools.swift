import Foundation

struct MCPToolError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Agent-facing settings tools. Each call works on a copy of the settings and
/// reports whether it changed anything; the caller saves only validated copies.
/// Deliberately excludes credentials, sync state, the vault and anything that
/// runs actions or sends keystrokes.
@MainActor struct MCPSettingsTools {
    var applications: [ExplorerApplication] = []
    /// Click, drag and pointer-layer hotkeys. They live outside StoredSettings,
    /// so they are read here only to keep new hotkeys from colliding with them.
    var shortcuts = ShortcutConfiguration()
    /// Shared by the edits of one batch: rebuilding the registry after every
    /// edit costs tens of milliseconds each, on the main thread.
    private final class RecordCache { var records: [String: VoiceRegisteredAction] = [:] }
    private var cache: RecordCache?
    init(applications: [ExplorerApplication] = [], shortcuts: ShortcutConfiguration = ShortcutConfiguration()) {
        self.applications = applications; self.shortcuts = shortcuts
    }
    static let maximumBookmarksPerCall = 200
    static let maximumVocabularyEntries = 2_000

    struct Outcome {
        var result: Any
        var changed = false
    }

    static func render(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    func call(_ name: String, arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        switch name {
        case "get_settings_summary": try only([], arguments); return Outcome(result: summary(settings))
        case "list_bookmarks": try only([], arguments); return Outcome(result: ["bookmarks": settings.resolvedWebsiteBookmarks.map(bookmark)])
        case "add_bookmarks": return try addBookmarks(arguments, settings: &settings)
        case "remove_bookmark": return try removeBookmark(arguments, settings: &settings)
        case "list_actions": return try listActions(arguments, settings: settings)
        case "set_action_keywords": return try setKeywords(arguments, settings: &settings)
        case "list_huds": try only([], arguments); return Outcome(result: ["huds": huds(settings)])
        case "set_hud_tile": return try setTile(arguments, settings: &settings)
        case "clear_hud_tile": return try clearTile(arguments, settings: &settings)
        case "move_hud_tile": return try moveTile(arguments, settings: &settings)
        case "create_hud": return try createHUD(arguments, settings: &settings)
        case "update_hud": return try updateHUD(arguments, settings: &settings)
        case "delete_hud": return try deleteHUD(arguments, settings: &settings)
        case "list_macros": try only([], arguments); return Outcome(result: ["macros": settings.resolvedHotkeyDictionary.map(macro)])
        case "create_macro": return try createMacro(arguments, settings: &settings)
        case "update_macro": return try updateMacro(arguments, settings: &settings)
        case "delete_macro": return try deleteMacro(arguments, settings: &settings)
        case "list_hotkeys": try only([], arguments); return Outcome(result: hotkeys(settings))
        case "set_hotkey": return try setHotkey(arguments, settings: &settings)
        case "remove_hotkey": return try removeHotkey(arguments, settings: &settings)
        case "list_gestures": try only([], arguments); return Outcome(result: gestures(settings))
        case "set_gesture": return try setGesture(arguments, settings: &settings)
        case "clear_gesture": return try clearGesture(arguments, settings: &settings)
        case "get_settings": return try getSettings(arguments, settings: settings)
        case "update_settings": return try updateSettings(arguments, settings: &settings)
        case "batch_edit": return try batch(arguments, settings: &settings)
        default: throw MCPToolError("Unknown tool: \(name)")
        }
    }

    // MARK: Arguments

    private func only(_ allowed: Set<String>, _ arguments: [String: Any]) throws {
        if let unknown = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw MCPToolError("Unknown argument “\(unknown)”. " + (allowed.isEmpty ? "This tool takes no arguments." : "Allowed: " + allowed.sorted().joined(separator: ", ") + "."))
        }
    }
    private func text(_ arguments: [String: Any], _ key: String, required: Bool = false, maximum: Int = 4096) throws -> String? {
        guard let value = arguments[key], !(value is NSNull) else {
            if required { throw MCPToolError("“\(key)” is required.") }
            return nil
        }
        guard let string = value as? String else { throw MCPToolError("“\(key)” must be a string.") }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !required else { throw MCPToolError("“\(key)” must not be empty.") }
        guard trimmed.count <= maximum else { throw MCPToolError("“\(key)” must be \(maximum) characters or fewer.") }
        guard !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw MCPToolError("“\(key)” must be a single line without control characters.")
        }
        return trimmed.isEmpty ? nil : trimmed
    }
    private func flag(_ arguments: [String: Any], _ key: String) throws -> Bool {
        guard let value = arguments[key], !(value is NSNull) else { return false }
        return try bool(value, key)
    }
    private func bool(_ value: Any, _ key: String) throws -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw MCPToolError("“\(key)” must be true or false.") }
        return number.boolValue
    }
    private func choice(_ arguments: [String: Any], _ key: String, _ values: [String]) throws -> String? {
        guard let value = try text(arguments, key, maximum: 64) else { return nil }
        guard values.contains(value) else { throw MCPToolError("“\(value)” is not a valid \(key). Use one of: " + values.joined(separator: ", ") + ".") }
        return value
    }
    private func confirmed(_ arguments: [String: Any], _ consequence: String) throws {
        guard try flag(arguments, "confirm") else { throw MCPToolError(consequence + " Pass confirm=true to go ahead.") }
    }
    /// A new name that a later call can refer to without ambiguity.
    private func unusedName(_ name: String, among names: [String], what: String) throws {
        guard !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw MCPToolError("A \(what) named “\(name)” already exists. Choose another name.")
        }
    }
    private func integer(_ arguments: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = arguments[key] else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.rounded() == number.doubleValue, range.contains(number.intValue) else {
            throw MCPToolError("“\(key)” must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return number.intValue
    }

    static func browserBundleID(_ value: String?) throws -> String? {
        switch value?.lowercased() {
        case nil, "default": return nil
        case "chrome": return "com.google.Chrome"
        case "safari": return "com.apple.Safari"
        default: throw MCPToolError("“browser” must be chrome, safari or default.")
        }
    }
    static func browserName(_ bundleID: String?) -> String {
        switch bundleID {
        case nil: return "default"
        case "com.google.Chrome": return "chrome"
        case "com.apple.Safari": return "safari"
        case let other?: return other
        }
    }
    /// Same rules as the Add bookmarks sheet: https is assumed, only http(s) web links pass.
    static func normalizedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return AppExplorerFavorite.webURL(trimmed.contains("://") ? trimmed : "https://" + trimmed)
    }
    static func defaultName(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    private func websiteAction(url text: String, name: String?, browser: String?) throws -> BindingAction {
        guard let url = Self.normalizedURL(text) else { throw MCPToolError("“\(text)” is not a valid http or https address.") }
        var action = BindingAction.openURL(url.absoluteString)
        action.name = name ?? Self.defaultName(url)
        action.targetBrowserBundleID = try Self.browserBundleID(browser)
        guard action.isValid else { throw MCPToolError("“\(text)” is not a valid bookmark.") }
        return action
    }

    // MARK: Summary and bookmarks

    private func summary(_ settings: StoredSettings) -> [String: Any] {
        let explorer = settings.appExplorer ?? AppExplorerSettings()
        return [
            "rota_enabled": settings.enabled,
            "website_bookmarks": settings.resolvedWebsiteBookmarks.count,
            "huds": 1 + (explorer.holdLayers ?? []).count,
            "main_hud_tiles": explorer.favorites.count,
            "macros": settings.resolvedHotkeyDictionary.count,
            "actions": registry(settings).count,
            "actions_with_voice_keywords": (settings.actionVocabulary ?? []).count,
            "application_commands": settings.resolvedApplicationCommands.count,
            "action_bindings": (settings.actionBindings ?? []).count,
            "limits": ["website_bookmarks": StoredSettings.maximumWebsiteBookmarks, "bookmarks_per_call": Self.maximumBookmarksPerCall]
        ]
    }

    private func bookmark(_ action: BindingAction) -> [String: Any] {
        ["name": action.name ?? action.title, "url": action.url ?? "",
         "browser": Self.browserName(action.targetBrowserBundleID), "action_id": VoiceRegisteredAction.id(for: action)]
    }

    private func addBookmarks(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["bookmarks"], arguments)
        guard let items = arguments["bookmarks"] as? [Any], !items.isEmpty else { throw MCPToolError("“bookmarks” must be a non-empty array.") }
        guard items.count <= Self.maximumBookmarksPerCall else { throw MCPToolError("Add at most \(Self.maximumBookmarksPerCall) bookmarks per call.") }
        var seen = Set(settings.resolvedWebsiteBookmarks.compactMap(\.url))
        var accepted: [BindingAction] = [], duplicates: [String] = [], rejected: [[String: Any]] = []
        for (index, item) in items.enumerated() {
            guard let entry = item as? [String: Any] else { rejected.append(["index": index, "reason": "Each bookmark must be an object."]); continue }
            let raw = entry["url"] as? String ?? ""
            do {
                try only(["url", "name", "browser"], entry)
                let action = try websiteAction(url: try text(entry, "url", required: true) ?? "",
                    name: try text(entry, "name", maximum: 512), browser: try text(entry, "browser", maximum: 16))
                guard seen.insert(action.url!).inserted else { duplicates.append(action.url!); continue }
                guard settings.resolvedWebsiteBookmarks.count + accepted.count < StoredSettings.maximumWebsiteBookmarks else {
                    rejected.append(["index": index, "url": raw, "reason": "The \(StoredSettings.maximumWebsiteBookmarks)-bookmark limit is reached."]); continue
                }
                accepted.append(action)
            } catch let error as MCPToolError {
                rejected.append(["index": index, "url": raw, "reason": error.message])
            }
        }
        let added = accepted.isEmpty ? 0 : settings.addWebsiteBookmarks(accepted)
        return Outcome(result: ["added": accepted.prefix(added).map(bookmark), "duplicates": duplicates, "rejected": rejected,
                                "total_bookmarks": settings.resolvedWebsiteBookmarks.count], changed: added > 0)
    }

    private func removeBookmark(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["url"], arguments)
        let url = try text(arguments, "url", required: true)!
        let normalized = Self.normalizedURL(url)?.absoluteString
        let matches = settings.resolvedWebsiteBookmarks.filter { $0.url == url || ($0.url != nil && $0.url == normalized) }
        guard !matches.isEmpty else { throw MCPToolError("No bookmark has the URL “\(url)”. Use list_bookmarks to see saved URLs.") }
        for match in matches { settings.removeWebsiteBookmark(identity: match.identity) }
        return Outcome(result: ["removed": matches.map(bookmark), "total_bookmarks": settings.resolvedWebsiteBookmarks.count], changed: true)
    }

    // MARK: Actions and voice keywords

    private func record(_ id: String, settings: StoredSettings) -> VoiceRegisteredAction? {
        if let hit = cache?.records[id] { return hit }
        let records = registry(settings)
        cache?.records = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return records.first { $0.id == id }
    }
    private func registry(_ settings: StoredSettings) -> [VoiceRegisteredAction] {
        VoiceActionRegistry.make(settings: settings, applications: applications, includeInactiveApplications: true)
    }
    private func actionRow(_ record: VoiceRegisteredAction, settings: StoredSettings) -> [String: Any] {
        let macro = settings.resolvedHotkeyDictionary.first { $0.id == record.action.macroID }
        let bundleID = record.appBundleID ?? record.action.bundleID
        var row: [String: Any] = [
            "id": record.id,
            "name": record.actionName ?? macro?.name ?? record.action.name ?? record.title,
            "group": bundleID == nil ? ActionTableRow.group(for: record.action) : "Applications",
            "detail": record.detail,
            "keyword_sets": record.keywordSets
        ]
        if let bundleID { row["app_bundle_id"] = bundleID }
        if let app = record.appName { row["app_name"] = app }
        if record.appBundleID != nil { row["app_scoped"] = true }
        return row
    }

    private func listActions(_ arguments: [String: Any], settings: StoredSettings) throws -> Outcome {
        try only(["query", "group", "limit", "offset"], arguments)
        let query = try text(arguments, "query", maximum: 200)?.lowercased()
        let group = try text(arguments, "group", maximum: 100)
        let limit = try integer(arguments, "limit", default: 50, range: 1...500)
        let offset = try integer(arguments, "offset", default: 0, range: 0...100_000)
        let rows = registry(settings).map { actionRow($0, settings: settings) }
        let groups = Set(rows.compactMap { $0["group"] as? String }).sorted()
        let matching = rows.filter { row in
            if let group, (row["group"] as? String)?.caseInsensitiveCompare(group) != .orderedSame { return false }
            guard let query else { return true }
            let keywords = (row["keyword_sets"] as? [[String]] ?? []).flatMap { $0 }
            return ([row["name"], row["group"], row["detail"], row["app_name"]].compactMap { $0 as? String } + keywords)
                .contains { $0.lowercased().contains(query) }
        }.sorted {
            let (a, b) = ($0["group"] as! String, $1["group"] as! String)
            if a != b { return a < b }
            return ($0["name"] as! String).localizedStandardCompare($1["name"] as! String) == .orderedAscending
        }
        return Outcome(result: ["total": matching.count, "offset": offset, "groups": groups,
                                "actions": Array(matching.dropFirst(offset).prefix(limit))])
    }

    private func setKeywords(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["action_id", "keyword_sets"], arguments)
        let id = try text(arguments, "action_id", required: true, maximum: 200)!
        guard let record = record(id, settings: settings) else {
            throw MCPToolError("No action has id “\(id)”. Use list_actions to find ids.")
        }
        guard let raw = arguments["keyword_sets"] as? [Any] else { throw MCPToolError("“keyword_sets” must be an array of phrase arrays.") }
        guard raw.count <= 20 else { throw MCPToolError("Use at most 20 keyword sets.") }
        var sets: [[String]] = []
        for item in raw {
            guard let phrases = item as? [Any] else { throw MCPToolError("Each keyword set must be an array of phrases.") }
            guard phrases.count <= 12 else { throw MCPToolError("Use at most 12 phrases per keyword set.") }
            var set: [String] = []
            for phrase in phrases {
                guard let phrase = phrase as? String else { throw MCPToolError("Each phrase must be a string.") }
                let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (1...120).contains(trimmed.count) else { throw MCPToolError("Each phrase must be 1–120 characters.") }
                // Commas and newlines delimit phrases and sets in the Actions editor.
                guard !trimmed.contains(","), !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                    throw MCPToolError("Phrases cannot contain commas, newlines or control characters. Put alternatives in separate phrases.")
                }
                set.append(trimmed)
            }
            if !set.isEmpty { sets.append(set) }
        }
        var entries = settings.actionVocabulary ?? []
        let existed = entries.contains { $0.actionID == id }
        guard existed || sets.isEmpty || entries.count < Self.maximumVocabularyEntries else {
            throw MCPToolError("At most \(Self.maximumVocabularyEntries) actions can have voice keywords.")
        }
        let previous = entries.first { $0.actionID == id }?.keywordSets ?? []
        entries.removeAll { $0.actionID == id }
        if !sets.isEmpty { entries.append(ActionVocabulary(actionID: id, keywordSets: sets)) }
        settings.actionVocabulary = entries.isEmpty ? nil : entries
        var row = actionRow(record, settings: settings)
        row["keyword_sets"] = sets
        return Outcome(result: ["action": row], changed: previous != sets)
    }

    // MARK: Destinations

    private static let destinationKeys: Set<String> = ["action_id", "url", "app_bundle_id", "macro", "open_hud", "send_keys"]
    private static let destinationArguments = destinationKeys.union(["name", "browser"])

    /// The action described by exactly one destination argument, or nil when
    /// `alternative` (another way to fill the same place) was given instead.
    private func destination(_ arguments: [String: Any], settings: StoredSettings, alternative: String? = nil,
                             app: String? = nil, global: Bool = false) throws -> BindingAction? {
        func given(_ key: String) -> Bool { arguments[key] != nil && !(arguments[key] is NSNull) }
        let keys = Self.destinationKeys.sorted().filter(given)
        let useAlternative = alternative.map(given) ?? false
        guard keys.count + (useAlternative ? 1 : 0) == 1 else {
            throw MCPToolError("Give exactly one of " + (Self.destinationKeys.sorted() + [alternative].compactMap { $0 }).joined(separator: ", ") + ".")
        }
        guard !given("browser") || given("url") else { throw MCPToolError("“browser” applies only with url.") }
        guard !useAlternative else { return nil }
        let key = keys[0], value = try text(arguments, key, required: true)!
        let name = try text(arguments, "name", maximum: 120)
        var action: BindingAction
        switch key {
        case "action_id":
            guard let record = record(value, settings: settings) else {
                throw MCPToolError("No action has id “\(value)”. Use list_actions or list_bookmarks to find ids.")
            }
            if global, let bundleID = record.appBundleID, bundleID != app {
                throw MCPToolError("“\(record.title)” works only in \(record.appName ?? bundleID). Use set_gesture with in_app=\(bundleID), or choose another action.")
            }
            action = record.action
        case "url":
            action = try websiteAction(url: value, name: name, browser: try text(arguments, "browser", maximum: 16))
        case "app_bundle_id":
            guard BindingAction.isValidBundleID(value) else { throw MCPToolError("“\(value)” is not a valid application bundle id.") }
            action = .openApp(bundleID: value, name: name ?? appName(value))
        case "macro": action = .macro(try resolveMacro(value, settings: settings))
        case "open_hud":
            let explorer = settings.appExplorer ?? AppExplorerSettings()
            let target = try resolveHUD(["open_hud": value], key: "open_hud", explorer: explorer, editable: false)
            let path = target.layerIndex.map { [ExplorerTilePathStep.layer(explorer.holdLayers![$0].id)] } ?? []
            guard let found = explorer.hudActionDestinations().first(where: { $0.windowOwnerPath == nil && $0.path == path }) else {
                throw MCPToolError("“\(target.name)” can't be opened by an action.")
            }
            action = .hudDestination(found)
        default:
            action = .keystroke(try Self.chord(value))
            action.name = name
        }
        // A batch can delete what an earlier id pointed to.
        if let id = action.macroID, !settings.resolvedHotkeyDictionary.contains(where: { $0.id == id }) {
            throw MCPToolError("That action runs a macro that no longer exists.")
        }
        if action.kind == .hudLayer, !(settings.appExplorer ?? AppExplorerSettings()).containsHUDActionTarget(action) {
            throw MCPToolError("That action opens a HUD that no longer exists.")
        }
        guard action.isValid else { throw MCPToolError("That action is not valid.") }
        return action
    }
    private func appName(_ bundleID: String) -> String { applications.first { $0.bundleID == bundleID }?.name ?? bundleID }

    private func title(_ action: BindingAction, _ settings: StoredSettings) -> String {
        if let id = action.macroID { return settings.resolvedHotkeyDictionary.first { $0.id == id }?.name ?? "Missing macro: \(action.name ?? id)" }
        if action.kind == .hudLayer {
            let explorer = settings.appExplorer ?? AppExplorerSettings()
            guard explorer.containsHUDActionTarget(action) else { return "Missing HUD: \(action.name ?? "")" }
            if (action.hudPath ?? []).count == 1, case .layer(let id)? = ExplorerTilePathStep(token: action.hudPath![0]),
               let layer = explorer.holdLayers?.first(where: { $0.id == id }) { return "Open HUD · " + layer.name }
        }
        return action.title
    }
    private func describe(_ action: BindingAction, _ settings: StoredSettings) -> [String: Any] {
        var row: [String: Any] = ["name": title(action, settings), "kind": action.kind.rawValue, "action_id": VoiceRegisteredAction.id(for: action)]
        if let keys = action.shortcut { row["sends"] = keys.readableCombination }
        return row
    }

    /// Hotkeys, gestures and tiles that point at something the edit removed.
    private func brokenReferences(from before: StoredSettings, to after: StoredSettings) -> [String] {
        func missing(_ settings: StoredSettings) -> Set<String> {
            Set((settings.resolvedDevices.shareTapActions ? [GestureDevice.navigator] : GestureDevice.allCases).flatMap { device in
                HotkeyAudit(settings: settings, shortcuts: shortcuts, layerID: settings.resolvedDefaultProfileID, device: device)
                    .findings.filter { $0.title.hasPrefix("Missing") }.map(\.detail)
            })
        }
        return missing(after).subtracting(missing(before)).sorted()
    }

    // MARK: Keys

    private static let namedKeys: [(name: String, code: UInt16, aliases: [String])] = [
        ("Return", 36, []), ("Enter", 76, []), ("Tab", 48, []), ("Space", 49, ["spacebar"]), ("Escape", 53, ["esc"]),
        ("Delete", 51, ["backspace"]), ("Forward Delete", 117, []), ("Home", 115, []), ("End", 119, []),
        ("Page Up", 116, []), ("Page Down", 121, []), ("←", 123, ["left"]), ("→", 124, ["right"]), ("↓", 125, ["down"]), ("↑", 126, ["up"]),
        ("1", 18, []), ("2", 19, []), ("3", 20, []), ("4", 21, []), ("5", 23, []), ("6", 22, []), ("7", 26, []), ("8", 28, []), ("9", 25, []), ("0", 29, []),
        (",", 43, ["comma"]), (".", 47, ["period"]), ("/", 44, ["slash"]), (";", 41, ["semicolon"]), ("'", 39, ["quote"]), ("[", 33, []), ("]", 30, []),
        ("\\", 42, ["backslash"]), ("-", 27, ["minus"]), ("=", 24, ["equals", "plus"]), ("`", 50, ["backtick"])
    ]
    private static let keyTable: [String: (label: String, code: UInt16)] = {
        var table: [String: (label: String, code: UInt16)] = [:]
        for (label, code) in ShortcutSettings.keys { table[label.lowercased()] = (label, UInt16(code)) }
        for key in namedKeys {
            for spelling in [key.name.lowercased().replacingOccurrences(of: " ", with: "")] + key.aliases { table[spelling] = (key.name, key.code) }
        }
        return table
    }()
    private static let modifierTable: [String: UInt64] = [
        "cmd": 1 << 20, "command": 1 << 20, "⌘": 1 << 20, "ctrl": 1 << 18, "control": 1 << 18, "⌃": 1 << 18,
        "opt": 1 << 19, "option": 1 << 19, "alt": 1 << 19, "⌥": 1 << 19, "shift": 1 << 17, "⇧": 1 << 17
    ]
    /// Reads "cmd+shift+k", and every combination these tools print. Key codes
    /// and labels match the shortcut recorder (US layout) and KeyChord in
    /// MacroPack.swift, which this file can't use without the YAML package.
    static func chord(_ text: String) throws -> RecordedShortcut {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map { $0.lowercased().filter { !$0.isWhitespace } }
        let help = " Join modifiers (cmd, ctrl, opt, shift) and one key with +, e.g. cmd+shift+k."
        var modifiers: UInt64 = 0
        for part in parts.dropLast() {
            guard let flag = modifierTable[part] else { throw MCPToolError("“\(part)” in “\(text)” is not a modifier." + help) }
            guard modifiers & flag == 0 else { throw MCPToolError("“\(text)” repeats “\(part)”." + help) }
            modifiers |= flag
        }
        let last = parts.last ?? ""
        guard modifierTable[last] == nil else { throw MCPToolError("“\(text)” has no key after its modifiers." + help) }
        guard let key = keyTable[last] else {
            throw MCPToolError("“\(last)” in “\(text)” is not a known key. Use a letter, digit, punctuation, f1–f20, space, return, tab, escape, delete, home, end, pageup, pagedown or an arrow (left, right, up, down)." + help)
        }
        return RecordedShortcut(keyCode: key.code, modifiers: modifiers, keyLabel: key.label)
    }
    private func globalKey(_ text: String) throws -> RecordedShortcut {
        let key = try Self.chord(text)
        guard key.isValidGlobalHotkey else {
            throw MCPToolError(key.keyCode == 53 ? "Escape is reserved and can't be a hotkey." : "“\(text)” would capture normal typing. Add cmd, ctrl, opt or shift, or use f13–f20.")
        }
        return key
    }

    // MARK: HUDs

    private struct HUDTarget {
        let layerIndex: Int?
        let name: String
        let slotCount: Int
        let favorites: [AppExplorerFavorite]
        let builtIn: HUDLayerBuiltIn?
        var editable: Bool { builtIn == nil || builtIn == .actions || builtIn == .mediaControls }
    }

    private func targets(_ explorer: AppExplorerSettings) -> [HUDTarget] {
        [HUDTarget(layerIndex: nil, name: "Main HUD", slotCount: explorer.slotCount ?? 8, favorites: explorer.favorites, builtIn: nil)] +
        (explorer.holdLayers ?? []).enumerated().map { index, layer in
            HUDTarget(layerIndex: index, name: layer.name, slotCount: layer.slotCount ?? explorer.slotCount ?? 8,
                      favorites: layer.editableFavorites, builtIn: layer.builtIn)
        }
    }

    private func tiles(_ favorites: [AppExplorerFavorite], count: Int, path: String = "") -> [[String: Any]] {
        let order = ExplorerSlot.slots(count)
        return favorites.sorted { (order.firstIndex(of: $0.direction) ?? .max) < (order.firstIndex(of: $1.direction) ?? .max) }.map { tile($0, path: path) }
    }
    private func tile(_ favorite: AppExplorerFavorite, path: String = "") -> [String: Any] {
        let direction = path + favorite.direction.rawValue
        var result: [String: Any] = ["direction": direction, "name": favorite.name]
        if favorite.isGroup {
            result["kind"] = "group"
            result["tile_count"] = favorite.children?.count ?? 0
            if let mode = favorite.groupMode, favorite.isDynamicGroup { result["generated"] = mode.rawValue }
            else { result["tiles"] = tiles(favorite.children ?? [], count: favorite.slotCount ?? 8, path: direction + "/") }
        } else if let bundleID = favorite.bundleID {
            result["kind"] = "app"; result["bundle_id"] = bundleID
        } else if let url = favorite.url {
            result["kind"] = "website"; result["url"] = url
        } else if favorite.windowPlacement != nil {
            result["kind"] = "window_placement"
        } else if favorite.action != nil {
            result["kind"] = "command"
        } else {
            result["kind"] = "action"
            if let url = favorite.shortcut?.assignedAction?.url { result["url"] = url }
        }
        if !favorite.isPureGroup, let action = BindingAction.from(favorite: favorite) {
            result["action_id"] = VoiceRegisteredAction.id(for: action)
        }
        if let key = favorite.activationShortcut { result["hotkey"] = key.readableCombination }
        return result
    }

    private func huds(_ settings: StoredSettings) -> [[String: Any]] {
        let explorer = settings.appExplorer ?? AppExplorerSettings()
        let positions = explorer.resolvedHUDPositions
        let layers = explorer.holdLayers ?? []
        return targets(explorer).map { target in
            var hud: [String: Any] = [
                "name": target.name,
                "editable": target.editable,
                "slot_count": target.slotCount,
                "slots": ExplorerSlot.slots(target.slotCount).map(\.rawValue),
                "tiles": tiles(target.favorites, count: target.slotCount)
            ]
            if let index = target.layerIndex {
                let layer = layers[index]
                hud["id"] = layer.id.uuidString
                hud["position"] = positions[layer.id]?.rawValue ?? NSNull()
                if let builtIn = target.builtIn { hud["built_in"] = builtIn.rawValue }
                if let computers = layer.computers, !computers.isEmpty { hud["computers"] = computers }
            } else {
                hud["id"] = "main"; hud["position"] = "center"
            }
            return hud
        }
    }

    private func resolveHUD(_ arguments: [String: Any], key: String = "hud", explorer: AppExplorerSettings, editable: Bool = true) throws -> HUDTarget {
        let key = try text(arguments, key, required: true, maximum: 200)!
        let all = targets(explorer)
        let layers = explorer.holdLayers ?? []
        let target: HUDTarget?
        if key.caseInsensitiveCompare("main") == .orderedSame || key.caseInsensitiveCompare("Main HUD") == .orderedSame {
            target = all[0]
        } else if let id = UUID(uuidString: key), let index = layers.firstIndex(where: { $0.id == id }) {
            target = all[index + 1]
        } else {
            let named = all.dropFirst().filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
            guard named.count <= 1 else { throw MCPToolError("More than one HUD is named “\(key)”. Use its id from list_huds.") }
            target = named.first
        }
        guard let target else { throw MCPToolError("No HUD matches “\(key)”. Use list_huds to see ids and names.") }
        guard target.editable || !editable else {
            throw MCPToolError("“\(target.name)” is a generated \(target.builtIn?.rawValue ?? "built-in") HUD; its tiles can't be edited.")
        }
        return target
    }

    /// A slot, and the groups that lead to it: "up", or "topLeft/up" inside a group.
    private func slot(_ arguments: [String: Any], _ key: String = "direction", in target: HUDTarget) throws -> (path: [ExplorerSlot], slot: ExplorerSlot, existing: AppExplorerFavorite?) {
        let raw = try text(arguments, key, required: true, maximum: 128)!
        var favorites = target.favorites, count = target.slotCount, place = target.name, path: [ExplorerSlot] = []
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for (index, part) in parts.enumerated() {
            let slots = ExplorerSlot.slots(count)
            guard let slot = ExplorerSlot(rawValue: part), slots.contains(slot) else {
                throw MCPToolError("“\(part)” is not a slot of \(place). Use one of: " + slots.map(\.rawValue).joined(separator: ", ") + ".")
            }
            let existing = favorites.first { $0.direction == slot }
            if index == parts.count - 1 { return (path, slot, existing) }
            guard let group = existing, let children = group.children else {
                throw MCPToolError("The \(part) slot of \(place) is not a group. Make one there with set_hud_tile and group first.")
            }
            guard !group.isDynamicGroup else { throw MCPToolError("“\(group.name)” fills itself in; its tiles can't be edited.") }
            favorites = children; count = group.slotCount ?? 8; place = "the group “\(group.name)”"; path.append(slot)
        }
        throw MCPToolError("“\(key)” must not be empty.")
    }

    /// Edits one HUD's tiles as a grid of its own, mirroring the settings editor's save path.
    private func edit(_ target: HUDTarget, explorer: inout AppExplorerSettings, _ change: (inout AppExplorerSettings) -> Bool) throws {
        let failure = MCPToolError("That change would break the HUD limits (16 slots per HUD, 4 levels of groups, 256 tiles, unique hotkeys). Nothing was changed.")
        var next = explorer
        if let index = target.layerIndex, var layers = next.holdLayers {
            var projected = next.projected(layerID: layers[index].id)
            let count = projected.slotCount
            guard change(&projected) else { throw failure }
            // Editing a preset's tiles turns it into an ordinary HUD.
            if projected.favorites != layers[index].favorites, layers[index].builtIn == .mediaControls || layers[index].builtIn == .actions { layers[index].builtIn = nil }
            if target.editable { layers[index].favorites = projected.favorites }
            if projected.slotCount != count { layers[index].slotCount = projected.slotCount }
            next.holdLayers = layers
        } else {
            guard change(&next) else { throw failure }
        }
        guard next.hasValidFavorites else { throw failure }
        explorer = next
    }

    private func setTile(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Self.destinationArguments.union(["hud", "direction", "group", "replace_group"]), arguments)
        var explorer = settings.appExplorer ?? AppExplorerSettings()
        let target = try resolveHUD(arguments, explorer: explorer)
        let place = try slot(arguments, in: target)
        let name = try text(arguments, "name", maximum: 512)
        let action = try destination(arguments, settings: settings, alternative: "group")
        var favorite: AppExplorerFavorite
        if let action {
            guard let made = action.favorite(at: place.slot) else { throw MCPToolError("That action can't be placed on a HUD tile.") }
            favorite = made
            if let name { favorite.name = name }
        } else {
            guard name == nil else { throw MCPToolError("“name” does not apply with group; group is the name.") }
            let group = try text(arguments, "group", required: true, maximum: 512)!
            if let existing = place.existing, existing.isPureGroup { favorite = existing; favorite.name = group }
            else { favorite = AppExplorerFavorite(direction: place.slot, name: group, children: [], slotCount: 8) }
        }
        if let existing = place.existing {
            if existing.isGroup, action != nil || !existing.isPureGroup, try !flag(arguments, "replace_group") {
                throw MCPToolError("The \(place.slot.rawValue) slot holds the group “\(existing.name)” with \(existing.children?.count ?? 0) tiles. Pass replace_group=true to replace it.")
            }
            favorite.activationShortcut = existing.activationShortcut
        }
        guard favorite.isValidDestination else { throw MCPToolError("That tile is not valid.") }
        try edit(target, explorer: &explorer) { $0.setFavorite(favorite, at: place.slot, in: place.path) }
        let changed = settings.appExplorer != explorer
        settings.appExplorer = explorer
        return Outcome(result: ["hud": target.name, "tile": tile(favorite, path: place.path.map { $0.rawValue + "/" }.joined())], changed: changed)
    }

    private func clearTile(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["hud", "direction", "remove_group"], arguments)
        var explorer = settings.appExplorer ?? AppExplorerSettings()
        let target = try resolveHUD(arguments, explorer: explorer)
        let place = try slot(arguments, in: target)
        guard let existing = place.existing else {
            return Outcome(result: ["hud": target.name, "cleared": false, "message": "That slot is already empty."])
        }
        if existing.isGroup, try !flag(arguments, "remove_group") {
            throw MCPToolError("The \(place.slot.rawValue) slot holds the group “\(existing.name)” with \(existing.children?.count ?? 0) tiles. Pass remove_group=true to remove it and its tiles.")
        }
        try edit(target, explorer: &explorer) { $0.setFavorite(nil, at: place.slot, in: place.path) }
        settings.appExplorer = explorer
        return Outcome(result: ["hud": target.name, "cleared": true, "removed": tile(existing, path: place.path.map { $0.rawValue + "/" }.joined())], changed: true)
    }

    private func moveTile(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["hud", "from", "to"], arguments)
        var explorer = settings.appExplorer ?? AppExplorerSettings()
        let target = try resolveHUD(arguments, explorer: explorer)
        let from = try slot(arguments, "from", in: target), to = try slot(arguments, "to", in: target)
        guard from.path == to.path else { throw MCPToolError("“from” and “to” must be in the same HUD or group. To move between them, set the tile in the new place and clear the old one.") }
        guard let moving = from.existing else { throw MCPToolError("The \(from.slot.rawValue) slot of \(target.name) is empty.") }
        guard from.slot != to.slot else { throw MCPToolError("“from” and “to” are the same slot.") }
        try edit(target, explorer: &explorer) { $0.swapFavorites(from: from.slot, to: to.slot, in: from.path) }
        settings.appExplorer = explorer
        var result: [String: Any] = ["hud": target.name, "moved": moving.name, "to": to.slot.rawValue]
        if let displaced = to.existing { result["swapped_with"] = displaced.name }
        return Outcome(result: result, changed: true)
    }

    // MARK: HUD layers

    private func hudName(_ arguments: [String: Any], explorer: AppExplorerSettings, excluding index: Int? = nil) throws -> String {
        let name = try text(arguments, "name", required: true, maximum: 128)!
        guard name.caseInsensitiveCompare("main") != .orderedSame, UUID(uuidString: name) == nil else { throw MCPToolError("“\(name)” is reserved. Choose another name.") }
        try unusedName(name, among: targets(explorer).filter { $0.layerIndex == nil || $0.layerIndex != index }.map(\.name), what: "HUD")
        return name
    }
    private func slotCount(_ arguments: [String: Any]) throws -> Int? {
        arguments["slot_count"] == nil ? nil : try integer(arguments, "slot_count", default: 8, range: 2...16)
    }
    private func resize(_ target: HUDTarget, to count: Int, explorer: inout AppExplorerSettings) throws {
        guard target.builtIn != .windowManager else { throw MCPToolError("“\(target.name)” is the Window Manager; its slots can't be resized here.") }
        guard target.favorites.count <= count else {
            throw MCPToolError("“\(target.name)” has \(target.favorites.count) tiles, so it can't shrink to \(count) slots. Clear \(target.favorites.count - count) first.")
        }
        guard count != target.slotCount else { return }
        try edit(target, explorer: &explorer) { $0.resize(to: count, at: []) }
    }
    /// Saves the positions older settings left implicit, so changing one HUD never moves another.
    private func pinPositions(_ explorer: inout AppExplorerSettings) {
        let positions = explorer.resolvedHUDPositions
        explorer.holdLayers = explorer.holdLayers?.map { var layer = $0; layer.position = positions[layer.id]; return layer }
    }
    private func hudRow(at index: Int?, _ settings: StoredSettings) -> [String: Any] { huds(settings)[index.map { $0 + 1 } ?? 0] }

    private func createHUD(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["name", "position", "kind", "slot_count"], arguments)
        var explorer = settings.appExplorer ?? AppExplorerSettings()
        let name = try hudName(arguments, explorer: explorer)
        let used = explorer.resolvedHUDPositions
        let free = HUDLayerPosition.legacyOrder.filter { !used.values.contains($0) }
        guard let first = free.first else { throw MCPToolError("All 8 places around the main HUD are taken. Delete or reuse a HUD.") }
        let position = try choice(arguments, "position", MCPToolCatalog.positions).flatMap(HUDLayerPosition.init) ?? first
        guard free.contains(position) else {
            let owner = explorer.holdLayers?.first { used[$0.id] == position }?.name ?? "Another HUD"
            throw MCPToolError("“\(owner)” is already at \(position.rawValue). Free places: " + free.map(\.rawValue).joined(separator: ", ") + ".")
        }
        let kind = try choice(arguments, "kind", MCPToolCatalog.hudKinds) ?? "empty"
        let id: UUID?
        if kind == "empty" { id = explorer.assignEmptyHUD(at: position) }
        else if let template = HUDLayerTemplate(rawValue: kind) { id = explorer.assignTemplate(template, at: position) }
        else { id = HUDLayerBuiltIn(rawValue: kind).flatMap { explorer.assignBuiltIn($0, at: position) } }
        guard let id, let index = explorer.holdLayers?.firstIndex(where: { $0.id == id }) else {
            throw MCPToolError("That HUD would break the HUD limits (16 HUDs, 256 tiles). Nothing was changed.")
        }
        explorer.holdLayers![index].name = name
        if let count = try slotCount(arguments) { try resize(targets(explorer)[index + 1], to: count, explorer: &explorer) }
        settings.appExplorer = explorer
        return Outcome(result: ["hud": hudRow(at: index, settings)], changed: true)
    }

    private func updateHUD(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["hud", "name", "position", "swap", "slot_count", "computers"], arguments)
        guard ["name", "position", "slot_count", "computers"].contains(where: { arguments[$0] != nil }) else {
            throw MCPToolError("Give at least one of name, position, slot_count or computers.")
        }
        let before = settings.appExplorer ?? AppExplorerSettings()
        var explorer = before
        let target = try resolveHUD(arguments, explorer: explorer, editable: false)
        if let index = target.layerIndex {
            if arguments["name"] != nil { explorer.holdLayers![index].name = try hudName(arguments, explorer: explorer, excluding: index) }
            if let position = try choice(arguments, "position", MCPToolCatalog.positions).flatMap(HUDLayerPosition.init),
               explorer.resolvedHUDPositions[explorer.holdLayers![index].id] != position {
                pinPositions(&explorer)
                if let other = explorer.holdLayers!.firstIndex(where: { $0.position == position }) {
                    guard try flag(arguments, "swap") else {
                        throw MCPToolError("“\(explorer.holdLayers![other].name)” is already at \(position.rawValue). Pass swap=true to trade places.")
                    }
                    explorer.holdLayers![other].position = explorer.holdLayers![index].position
                }
                explorer.holdLayers![index].position = position
            }
            if let value = arguments["computers"] {
                guard let names = value as? [String], names.count <= 20, names.allSatisfy({ (1...128).contains($0.count) }) else {
                    throw MCPToolError("“computers” must be a list of up to 20 computer names of 1–128 characters.")
                }
                explorer.holdLayers![index].computers = names.isEmpty ? nil : names
            }
        } else if let key = ["name", "position", "computers"].first(where: { arguments[$0] != nil }) {
            throw MCPToolError("The main HUD can't change “\(key)”; only slot_count.")
        }
        if let count = try slotCount(arguments) { try resize(target, to: count, explorer: &explorer) }
        guard explorer.hasValidFavorites else { throw MCPToolError("That change is not valid. Nothing was changed.") }
        let changed = explorer != before
        if changed { settings.appExplorer = explorer }
        // An action id includes the HUD's name, so carry voice keywords over a rename.
        let renamed = Dictionary(uniqueKeysWithValues: explorer.hudActionDestinations().map { ($0.id, VoiceRegisteredAction.id(for: .hudDestination($0))) })
        for old in before.hudActionDestinations() where target.layerIndex != nil {
            if let new = renamed[old.id] { moveKeywords(from: VoiceRegisteredAction.id(for: .hudDestination(old)), to: new, &settings) }
        }
        return Outcome(result: ["hud": hudRow(at: target.layerIndex, settings)], changed: changed)
    }
    private func moveKeywords(from old: String, to new: String, _ settings: inout StoredSettings) {
        guard old != new, let index = settings.actionVocabulary?.firstIndex(where: { $0.actionID == old }) else { return }
        settings.actionVocabulary![index].actionID = new
    }

    private func deleteHUD(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["hud", "confirm"], arguments)
        var explorer = settings.appExplorer ?? AppExplorerSettings()
        let target = try resolveHUD(arguments, explorer: explorer, editable: false)
        guard let index = target.layerIndex else { throw MCPToolError("The main HUD can't be deleted. Clear its tiles instead.") }
        try confirmed(arguments, "Deleting “\(target.name)” also deletes its \(target.favorites.count) tiles.")
        let before = settings
        pinPositions(&explorer)
        explorer.holdLayers!.remove(at: index)
        settings.appExplorer = explorer
        return Outcome(result: ["deleted": target.name, "deleted_tiles": target.favorites.count, "no_longer_work": brokenReferences(from: before, to: settings)], changed: true)
    }

    // MARK: Macros

    private func macro(_ entry: NamedHotkey) -> [String: Any] {
        var result: [String: Any] = ["id": entry.id, "name": entry.name, "summary": entry.summary,
            "step_count": entry.resolvedSequence.count, "step_delay_ms": entry.resolvedDelay,
            "action_id": VoiceRegisteredAction.id(for: .macro(entry)),
            "steps": entry.resolvedSequence.map { step -> [String: Any] in
                switch step.kind {
                case .keystroke: return ["keys": step.shortcut?.readableCombination ?? ""]
                case .openApp: return ["open_app": step.bundleID ?? "", "app_name": step.appName ?? ""]
                case .text: return ["text": step.text ?? ""]
                }
            }]
        if let key = entry.activationShortcut { result["activation_hotkey"] = key.readableCombination }
        if let pack = entry.packName { result["pack"] = pack }
        if let bundleID = entry.appBundleID { result["app_bundle_id"] = bundleID }
        if let website = entry.website { result["website"] = website }
        return result
    }
    private func resolveMacro(_ key: String, settings: StoredSettings) throws -> NamedHotkey {
        let all = settings.resolvedHotkeyDictionary
        if let entry = all.first(where: { $0.id == key }) { return entry }
        let named = all.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
        guard named.count <= 1 else { throw MCPToolError("More than one macro is named “\(key)”. Use its id from list_macros.") }
        guard let entry = named.first else { throw MCPToolError("No macro matches “\(key)”. Use list_macros to see ids and names.") }
        return entry
    }
    private func steps(_ value: Any?) throws -> [MacroStep] {
        guard let items = value as? [Any], (1...32).contains(items.count) else { throw MCPToolError("“steps” must be a list of 1–32 steps.") }
        return try items.enumerated().map { index, item in
            do {
                guard let entry = item as? [String: Any] else { throw MCPToolError("Each step must be an object.") }
                try only(["keys", "open_app", "app_name", "text"], entry)
                guard ["keys", "open_app", "text"].filter({ entry[$0] != nil }).count == 1 else { throw MCPToolError("Give exactly one of keys, open_app or text.") }
                guard entry["app_name"] == nil || entry["open_app"] != nil else { throw MCPToolError("“app_name” applies only with open_app.") }
                if entry["keys"] != nil { return .key(try Self.chord(try text(entry, "keys", required: true, maximum: 64)!)) }
                if entry["open_app"] != nil {
                    let bundleID = try text(entry, "open_app", required: true, maximum: 255)!
                    let step = MacroStep.app(bundleID: bundleID, name: try text(entry, "app_name", maximum: 128) ?? String(appName(bundleID).prefix(128)))
                    guard step.isValid else { throw MCPToolError("“\(bundleID)” is not a valid application bundle id.") }
                    return step
                }
                // Spaces and line breaks at the ends are part of what gets typed.
                guard let typed = entry["text"] as? String, MacroStep.isValidText(typed) else {
                    throw MCPToolError("“text” must be 1–\(MacroStep.maximumTextLength) characters with no control characters except line breaks.")
                }
                return .text(typed)
            } catch let error as MCPToolError { throw MCPToolError("steps[\(index)]: \(error.message)") }
        }
    }
    /// Applies the shared create/update fields, checks the whole list and saves it.
    private func save(_ entry: NamedHotkey, _ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        var entry = entry
        let all = settings.resolvedHotkeyDictionary
        let previous = all.first { $0.id == entry.id }
        if arguments["name"] != nil || previous == nil {
            entry.name = try text(arguments, "name", required: true, maximum: 120)!
            try unusedName(entry.name, among: all.filter { $0.id != entry.id }.map(\.name), what: "macro")
        }
        if arguments["steps"] != nil || previous == nil {
            entry.sequence = try steps(arguments["steps"]); entry.steps = nil
            if let first = entry.sequence!.compactMap(\.shortcut).first { entry.shortcut = first }
        }
        if arguments["step_delay_ms"] != nil { entry.stepDelayMilliseconds = try integer(arguments, "step_delay_ms", default: 35, range: 0...2000) }
        if arguments["hotkey"] != nil {
            entry.activationShortcut = try text(arguments, "hotkey", maximum: 64).map(globalKey)
            if let key = entry.activationShortcut, let owner = globalHotkeys(settings).first(where: { $0.shortcut?.identity == key.identity && $0.id != "dictionary.hotkey." + entry.id }) {
                throw MCPToolError("\(key.readableCombination) already does something: \(owner.action). Use remove_hotkey first, or choose another.")
            }
        }
        if arguments["app_bundle_id"] != nil {
            entry.appBundleID = try text(arguments, "app_bundle_id", maximum: 255)
            entry.appName = entry.appBundleID.map { String(appName($0).prefix(128)) }
        }
        if let name = try text(arguments, "app_name", maximum: 128) {
            guard entry.appBundleID != nil else { throw MCPToolError("“app_name” applies only with app_bundle_id.") }
            entry.appName = name
        }
        if arguments["website"] != nil {
            entry.website = try text(arguments, "website", maximum: 512).map { value in
                guard let url = Self.normalizedURL(value) else { throw MCPToolError("“\(value)” is not a valid http or https address.") }
                return url.absoluteString
            }
        }
        guard entry.appBundleID == nil || entry.website == nil else { throw MCPToolError("A macro can target an app or a website, not both. Set the other to an empty string.") }
        if let bundleID = entry.appBundleID, !BindingAction.isValidBundleID(bundleID) { throw MCPToolError("“\(bundleID)” is not a valid application bundle id.") }
        guard entry.isValid else { throw MCPToolError("That macro is not valid.") }
        var next = all
        if let index = next.firstIndex(where: { $0.id == entry.id }) { next[index] = entry } else { next.append(entry) }
        guard next.count <= 500 else { throw MCPToolError("At most 500 macros can be saved.") }
        guard next.isValidDictionary else { throw MCPToolError("That macro repeats another macro's hotkey or keystroke.") }
        settings.hotkeyDictionary = next
        // An action id includes the macro's name, so carry voice keywords over a rename.
        if let previous { moveKeywords(from: VoiceRegisteredAction.id(for: .macro(previous)), to: VoiceRegisteredAction.id(for: .macro(entry)), &settings) }
        return Outcome(result: ["macro": macro(entry)], changed: previous != entry)
    }
    private static let macroArguments: Set<String> = ["name", "steps", "step_delay_ms", "hotkey", "app_bundle_id", "app_name", "website"]
    private func createMacro(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Self.macroArguments, arguments)
        // `shortcut` is a legacy field that every saved macro must fill in.
        return try save(NamedHotkey(name: "", shortcut: RecordedShortcut(keyCode: 36, modifiers: 0, keyLabel: "Return")), arguments, settings: &settings)
    }
    private func updateMacro(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Self.macroArguments.union(["macro"]), arguments)
        let entry = try resolveMacro(try text(arguments, "macro", required: true, maximum: 200)!, settings: settings)
        guard arguments.count > 1 else { throw MCPToolError("Give at least one field to change: " + Self.macroArguments.sorted().joined(separator: ", ") + ".") }
        return try save(entry, arguments, settings: &settings)
    }
    private func deleteMacro(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["macro", "confirm"], arguments)
        let entry = try resolveMacro(try text(arguments, "macro", required: true, maximum: 200)!, settings: settings)
        try confirmed(arguments, "Deleting “\(entry.name)” removes its steps and hotkey.")
        let before = settings
        settings.hotkeyDictionary = settings.resolvedHotkeyDictionary.filter { $0.id != entry.id }
        return Outcome(result: ["deleted": macro(entry), "no_longer_work": brokenReferences(from: before, to: settings)], changed: true)
    }

    // MARK: Hotkeys

    /// Every key Rota registers globally, from the same audit the Hotkeys pane uses.
    private func globalHotkeys(_ settings: StoredSettings) -> [HotkeyAudit.Assignment] {
        var settings = settings
        settings.enabled = true // Keys stay reserved while Rota is switched off.
        return HotkeyAudit(settings: settings, shortcuts: shortcuts, layerID: settings.resolvedDefaultProfileID, device: .navigator)
            .assignments.filter { $0.enabled && $0.inputScope == "" && $0.shortcut?.isPhysicalShortcut == true }
    }
    private static let bindingPrefix = "Global bindings.binding.", macroPrefix = "dictionary.hotkey.", launchPrefix = "hud.launch."

    private func hotkeys(_ settings: StoredSettings) -> [String: Any] {
        let global = globalHotkeys(settings).map { row -> [String: Any] in
            let editable = [Self.bindingPrefix, Self.macroPrefix, Self.launchPrefix].contains { row.id.hasPrefix($0) }
            var result: [String: Any] = ["keys": row.shortcut!.readableCombination, "does": row.action, "editable": editable]
            if let action = row.boundAction { result["action"] = describe(action, settings); result["does"] = title(action, settings) }
            return result
        }
        let explorer = settings.appExplorer ?? AppExplorerSettings()
        let huds = targets(explorer).compactMap { target -> [String: Any]? in
            var rows = bindings(target, explorer).compactMap { binding -> [String: Any]? in
                binding.trigger.keyboard.map { ["keys": $0.readableCombination, "does": title(binding.action, settings), "action": describe(binding.action, settings), "editable": true] }
            }
            rows += target.favorites.compactMap { tile in
                tile.activationShortcut.map { ["keys": $0.readableCombination, "does": tile.name, "tile": tile.direction.rawValue, "editable": true] }
            }
            if target.layerIndex == nil {
                rows += (explorer.holdLayers ?? []).compactMap { layer in
                    layer.holdShortcut.map { ["keys": $0.readableCombination, "does": "Show “\(layer.name)” while held", "editable": false] }
                }
            }
            return rows.isEmpty ? nil : ["hud": target.name, "hotkeys": rows]
        }
        return ["global": global, "while_hud_open": huds]
    }

    private func bindings(_ target: HUDTarget, _ explorer: AppExplorerSettings) -> [ActionBinding] {
        (target.layerIndex.map { explorer.holdLayers![$0].actionBindings } ?? explorer.actionBindings) ?? []
    }
    private func setBindings(_ value: [ActionBinding], _ target: HUDTarget, _ explorer: inout AppExplorerSettings) throws {
        let saved = value.isEmpty ? nil : value
        if let index = target.layerIndex { explorer.holdLayers![index].actionBindings = saved } else { explorer.actionBindings = saved }
        guard value.count <= 256, explorer.hasValidFavorites else { throw MCPToolError("“\(target.name)” can't take that assignment. Nothing was changed.") }
    }
    private func openHUD(_ arguments: [String: Any], _ explorer: AppExplorerSettings) throws -> HUDTarget {
        let target = try resolveHUD(arguments, key: "in_hud", explorer: explorer, editable: false)
        guard target.builtIn != .windowManager else { throw MCPToolError("“\(target.name)” is the Window Manager, which keeps its own hotkeys. Change them in Rota's settings.") }
        return target
    }
    /// Points one trigger at an action in a list, refusing to overwrite silently.
    private func bind(_ trigger: BindingTrigger, to action: BindingAction, in list: inout [ActionBinding], replace: Bool,
                      settings: StoredSettings) throws -> BindingAction? {
        guard let index = list.firstIndex(where: { $0.trigger.identity == trigger.identity }) else {
            guard list.count < 256 else { throw MCPToolError("At most 256 hotkeys and gestures fit here. Remove one first.") }
            list.append(ActionBinding(trigger: trigger, action: action)); return nil
        }
        let previous = list[index].action
        guard previous != action else { return nil }
        guard replace else { throw taken(trigger.title, by: title(previous, settings)) }
        list[index].action = action
        return previous
    }
    private func taken(_ trigger: String, by owner: String) -> MCPToolError {
        MCPToolError("\(trigger) already does something: \(owner). Pass replace=true to replace it.")
    }

    private func setHotkey(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Self.destinationArguments.union(["keys", "in_hud", "replace"]), arguments)
        let raw = try text(arguments, "keys", required: true, maximum: 64)!
        let replace = try flag(arguments, "replace")
        var next = settings
        var replaced: String?
        let action: BindingAction, key: RecordedShortcut
        var result: [String: Any] = [:]
        if try text(arguments, "in_hud") != nil {
            key = try Self.chord(raw)
            guard key.isValidHUDActionHotkey else { throw MCPToolError("Escape and plain E and S are reserved while a HUD is open. Add a modifier or choose another key.") }
            var explorer = settings.appExplorer ?? AppExplorerSettings()
            let target = try openHUD(arguments, explorer)
            action = try destination(arguments, settings: settings)!
            if let layer = explorer.holdLayers?.first(where: { $0.holdShortcut?.identity == key.identity }) {
                throw MCPToolError("\(key.readableCombination) shows “\(layer.name)” while held. Choose another key.")
            }
            if let tile = target.favorites.first(where: { $0.activationShortcut?.identity == key.identity }) {
                guard replace else { throw taken(key.readableCombination, by: "the tile “\(tile.name)”") }
                clearTileHotkey(tile.direction, target, &explorer); replaced = tile.name
            }
            var list = bindings(target, explorer)
            if let previous = try bind(BindingTrigger(keyboard: key), to: action, in: &list, replace: replace, settings: settings) { replaced = title(previous, settings) }
            try setBindings(list, target, &explorer)
            if explorer != settings.appExplorer { next.appExplorer = explorer }
            result["in_hud"] = target.name
        } else {
            key = try globalKey(raw)
            action = try destination(arguments, settings: settings, global: true)!
            if let owner = globalHotkeys(settings).first(where: { $0.shortcut?.identity == key.identity && !$0.id.hasPrefix(Self.bindingPrefix) }) {
                guard owner.id.hasPrefix(Self.macroPrefix) || owner.id.hasPrefix(Self.launchPrefix) else { throw fixed(key, owner) }
                guard replace else { throw taken(key.readableCombination, by: owner.action) }
                clearOwner(owner, &next); replaced = owner.action
            }
            var list = next.actionBindings ?? []
            if let previous = try bind(BindingTrigger(keyboard: key), to: action, in: &list, replace: replace, settings: settings) { replaced = title(previous, settings) }
            guard list.isValidBindings(global: true) else { throw MCPToolError("That hotkey is not valid. Nothing was changed.") }
            next.actionBindings = list
        }
        let changed = next.actionBindings != settings.actionBindings || next.appExplorer != settings.appExplorer
        if changed { settings = next }
        result["keys"] = key.readableCombination; result["action"] = describe(action, settings)
        if let replaced { result["replaced"] = replaced }
        return Outcome(result: result, changed: changed)
    }
    private func fixed(_ key: RecordedShortcut, _ owner: HotkeyAudit.Assignment) -> MCPToolError {
        MCPToolError("\(key.readableCombination) is one of Rota's click, drag or pointer-layer keys (\(owner.action)). Choose another, or change it in Rota's settings.")
    }
    private func clearOwner(_ owner: HotkeyAudit.Assignment, _ settings: inout StoredSettings) {
        if owner.id.hasPrefix(Self.macroPrefix), let index = settings.hotkeyDictionary?.firstIndex(where: { Self.macroPrefix + $0.id == owner.id }) {
            settings.hotkeyDictionary![index].activationShortcut = nil
        } else if let index = settings.appExplorer?.holdLayers?.firstIndex(where: { "\(Self.launchPrefix)\($0.id)" == owner.id }) {
            settings.appExplorer!.holdLayers![index].launchShortcut = nil
        } else { settings.actionBindings?.removeAll { Self.bindingPrefix + $0.id.uuidString == owner.id } }
    }
    private func clearTileHotkey(_ slot: ExplorerSlot, _ target: HUDTarget, _ explorer: inout AppExplorerSettings) {
        if let index = target.layerIndex {
            guard let tile = explorer.holdLayers![index].favorites.firstIndex(where: { $0.direction == slot }) else { return }
            explorer.holdLayers![index].favorites[tile].activationShortcut = nil
        } else if let tile = explorer.favorites.firstIndex(where: { $0.direction == slot }) { explorer.favorites[tile].activationShortcut = nil }
    }

    private func removeHotkey(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["keys", "in_hud"], arguments)
        let key = try Self.chord(try text(arguments, "keys", required: true, maximum: 64)!)
        let removed: String
        if try text(arguments, "in_hud") != nil {
            var explorer = settings.appExplorer ?? AppExplorerSettings()
            let target = try openHUD(arguments, explorer)
            var list = bindings(target, explorer)
            if let index = list.firstIndex(where: { $0.trigger.keyboard?.identity == key.identity }) {
                removed = title(list.remove(at: index).action, settings)
                try setBindings(list, target, &explorer)
            } else if let tile = target.favorites.first(where: { $0.activationShortcut?.identity == key.identity }) {
                removed = tile.name; clearTileHotkey(tile.direction, target, &explorer)
            } else { throw MCPToolError("\(key.readableCombination) does nothing in “\(target.name)”. Use list_hotkeys to see its hotkeys.") }
            settings.appExplorer = explorer
        } else {
            guard let owner = globalHotkeys(settings).first(where: { $0.shortcut?.identity == key.identity }) else {
                throw MCPToolError("\(key.readableCombination) is not a global hotkey. Use list_hotkeys; for a hotkey inside a HUD, pass in_hud.")
            }
            guard [Self.bindingPrefix, Self.macroPrefix, Self.launchPrefix].contains(where: { owner.id.hasPrefix($0) }) else { throw fixed(key, owner) }
            removed = owner.boundAction.map { title($0, settings) } ?? owner.action
            clearOwner(owner, &settings)
        }
        return Outcome(result: ["keys": key.readableCombination, "removed": removed], changed: true)
    }

    // MARK: Taps and swipes

    private static let twoFingerSwipes: Set<AppGestureTrigger> = [.twoFingerLeft, .twoFingerRight, .twoFingerUp, .twoFingerDown]

    /// The default tap layer, as the HUD pane edits it.
    private func taps(_ device: GestureDevice, _ settings: StoredSettings) -> ProfileGestures {
        let id = settings.resolvedDefaultProfileID
        if device == .apple, !settings.resolvedDevices.shareTapActions, let own = settings.devices?.appleLayerGestures?[id] { return own }
        return settings.effectiveGestures(for: id)
    }
    private func setTaps(_ value: ProfileGestures, _ device: GestureDevice, _ settings: inout StoredSettings) {
        let id = settings.resolvedDefaultProfileID
        if device == .apple {
            var devices = settings.resolvedDevices
            devices.appleLayerGestures = (devices.appleLayerGestures ?? [:]).merging([id: value]) { _, new in new }
            settings.devices = devices
        } else { settings.profileGestures = (settings.profileGestures ?? [:]).merging([id: value]) { _, new in new } }
    }
    private func hasOwnAppleTaps(_ settings: StoredSettings) -> Bool {
        !settings.resolvedDevices.shareTapActions && settings.devices?.appleLayerGestures?[settings.resolvedDefaultProfileID] != nil
    }
    private func device(_ arguments: [String: Any], _ settings: StoredSettings) throws -> GestureDevice {
        guard let device = try choice(arguments, "device", ["navigator", "apple"]).flatMap(GestureDevice.init) else {
            if hasOwnAppleTaps(settings) { throw MCPToolError("Apple trackpads have their own taps and swipes in this profile. Pass device=navigator or device=apple.") }
            return .navigator
        }
        return settings.resolvedDevices.shareTapActions ? .navigator : device
    }
    private func action(_ binding: AppGestureBinding) -> BindingAction? {
        switch binding.action {
        case .none: return nil
        case .shortcut: return binding.shortcut.map(BindingAction.from(shortcut:))
        default: return .tap(binding.action)
        }
    }
    /// The saved form of an action, matching the tap and swipe editors.
    private func stored(_ action: BindingAction, for trigger: AppGestureTrigger) -> (TapAction, RecordedShortcut?) {
        if let tap = action.tap, trigger.direction == nil || tap == .appExplorer { return (tap, nil) }
        return (.shortcut, action.shortcut ?? .assigned(action))
    }

    private func gestures(_ settings: StoredSettings) -> [String: Any] {
        func row(_ trigger: AppGestureTrigger, _ action: BindingAction?) -> [String: Any] {
            var row: [String: Any] = ["gesture": trigger.rawValue, "title": trigger.title, "does": action.map { title($0, settings) } ?? "Nothing"]
            if let action { row["action"] = describe(action, settings) }
            return row
        }
        let everywhere = settings.actionBindings ?? []
        func defaults(_ device: GestureDevice) -> [[String: Any]] {
            let base = settings.applyingActionBindings(to: taps(device, settings))
            return AppGestureTrigger.allCases.compactMap { trigger in
                let assignment = trigger.assignment(in: base)
                return assignment.enabled ? row(trigger, everywhere.first { $0.trigger.gesture == trigger }?.action ?? action(assignment.binding)) : nil
            }
        }
        let explorer = settings.appExplorer ?? AppExplorerSettings()
        var result: [String: Any] = [
            "tap_actions_enabled": taps(.navigator, settings).gestures.tapToClick,
            "default": defaults(.navigator),
            "in_apps": settings.resolvedAppOverrides.map { app in
                ["app_bundle_id": app.bundleID, "name": app.name, "enabled": app.enabled, "gestures": app.bindings.map { row($0.trigger, action($0)) }]
            },
            "while_hud_open": targets(explorer).compactMap { target -> [String: Any]? in
                let rows = bindings(target, explorer).compactMap { binding in binding.trigger.gesture.map { row($0, binding.action) } }
                return rows.isEmpty ? nil : ["hud": target.name, "gestures": rows]
            }
        ]
        if hasOwnAppleTaps(settings) { result["apple_trackpad"] = defaults(.apple) }
        return result
    }

    private func gestureScope(_ arguments: [String: Any]) throws -> (trigger: AppGestureTrigger, app: String?, hud: Bool) {
        guard let raw = try choice(arguments, "gesture", AppGestureTrigger.allCases.map(\.rawValue)) else { throw MCPToolError("“gesture” is required.") }
        let app = try text(arguments, "in_app", maximum: 255), hud = try text(arguments, "in_hud") != nil
        guard app == nil || !hud else { throw MCPToolError("Use in_app or in_hud, not both.") }
        if let app, !BindingAction.isValidBundleID(app) { throw MCPToolError("“\(app)” is not a valid application bundle id.") }
        if app != nil || hud, arguments["device"] != nil { throw MCPToolError("“device” does not apply with in_app or in_hud.") }
        return (AppGestureTrigger(rawValue: raw)!, app, hud)
    }

    private func setGesture(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Self.destinationArguments.union(["gesture", "in_app", "in_hud", "device", "replace", "do_nothing"]), arguments)
        let (trigger, app, hud) = try gestureScope(arguments)
        let replace = try flag(arguments, "replace")
        let off = try flag(arguments, "do_nothing")
        guard !off || app != nil else { throw MCPToolError("“do_nothing” needs in_app. Use clear_gesture to remove a gesture everywhere.") }
        var arguments = arguments
        if !off { arguments["do_nothing"] = nil }
        let action = try destination(arguments, settings: settings, alternative: app == nil ? nil : "do_nothing", app: app, global: !hud)
        var result: [String: Any] = ["gesture": trigger.rawValue, "title": trigger.title]
        var replaced: BindingAction?, changed = true
        if hud {
            var explorer = settings.appExplorer ?? AppExplorerSettings()
            let target = try openHUD(arguments, explorer)
            var list = bindings(target, explorer)
            let before = list
            replaced = try bind(BindingTrigger(gesture: trigger), to: action!, in: &list, replace: replace, settings: settings)
            changed = list != before
            try setBindings(list, target, &explorer)
            if changed { settings.appExplorer = explorer }
            result["in_hud"] = target.name
        } else if let app {
            var apps = settings.resolvedAppOverrides
            if !apps.contains(where: { $0.bundleID == app }) {
                guard apps.count < 100 else { throw MCPToolError("At most 100 apps can have their own gestures.") }
                apps.append(AppGestureOverride(bundleID: app, name: appName(app)))
            }
            let index = apps.firstIndex { $0.bundleID == app }!
            let (tap, shortcut) = action.map { stored($0, for: trigger) } ?? (.none, nil)
            let binding = AppGestureBinding(trigger: trigger, action: tap, shortcut: shortcut)
            if let row = apps[index].bindings.firstIndex(where: { $0.trigger == trigger }) {
                let previous = apps[index].bindings[row]
                changed = previous != binding
                if changed, !replace { throw taken("\(trigger.title) in \(apps[index].name)", by: self.action(previous).map { title($0, settings) } ?? "Nothing") }
                if changed { replaced = self.action(previous) }
                apps[index].bindings[row] = binding
            } else { apps[index].bindings.append(binding) }
            if changed { settings.appOverrides = apps }
            result["in_app"] = app
            if !apps[index].enabled { result["note"] = "Gestures for \(apps[index].name) are switched off in Rota's settings, so this has no effect yet." }
        } else if Self.twoFingerSwipes.contains(trigger) || (settings.actionBindings ?? []).contains(where: { $0.trigger.gesture == trigger }) {
            // Plain swipes, and gestures already assigned everywhere, live with the global hotkeys.
            var list = settings.actionBindings ?? []
            let before = list
            replaced = try bind(BindingTrigger(gesture: trigger), to: action!, in: &list, replace: replace, settings: settings)
            guard list.isValidBindings(global: true) else { throw MCPToolError("That gesture is not valid. Nothing was changed.") }
            changed = list != before
            if changed { settings.actionBindings = list }
        } else {
            let device = try device(arguments, settings)
            var value = taps(device, settings)
            let before = value, current = trigger.assignment(in: value)
            let (tap, shortcut) = stored(action!, for: trigger)
            let same = current.enabled && current.binding.action == tap && current.binding.shortcut == shortcut
            if current.enabled, !same {
                let previous = self.action(current.binding)
                guard replace else { throw taken(trigger.title, by: previous.map { title($0, settings) } ?? "Nothing") }
                replaced = previous
            }
            _ = value.setLayerAction(tap, shortcut: shortcut, for: trigger)
            changed = !same
            if changed { setTaps(value, device, &settings) }
            // Assigning a gesture turns tap actions on, which can wake older assignments.
            let woken = AppGestureTrigger.allCases.filter { $0 != trigger && $0.assignment(in: value).enabled && !$0.assignment(in: before).enabled }
            if !woken.isEmpty { result["tap_actions_turned_on_also_enables"] = woken.map(\.rawValue) }
            if hasOwnAppleTaps(settings) { result["device"] = device.rawValue }
        }
        result["does"] = action.map { title($0, settings) } ?? "Nothing"
        if let replaced { result["replaced"] = title(replaced, settings) }
        return Outcome(result: result, changed: changed)
    }

    private func clearGesture(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["gesture", "in_app", "in_hud", "device"], arguments)
        let (trigger, app, hud) = try gestureScope(arguments)
        let removed: BindingAction?
        if hud {
            var explorer = settings.appExplorer ?? AppExplorerSettings()
            let target = try openHUD(arguments, explorer)
            var list = bindings(target, explorer)
            guard let index = list.firstIndex(where: { $0.trigger.gesture == trigger }) else { throw MCPToolError("\(trigger.title) does nothing special in “\(target.name)”.") }
            removed = list.remove(at: index).action
            try setBindings(list, target, &explorer)
            settings.appExplorer = explorer
        } else if let app {
            var apps = settings.resolvedAppOverrides
            guard let index = apps.firstIndex(where: { $0.bundleID == app }), let row = apps[index].bindings.firstIndex(where: { $0.trigger == trigger }) else {
                throw MCPToolError("\(trigger.title) has no assignment for \(app). Use list_gestures to see what is set.")
            }
            removed = action(apps[index].bindings.remove(at: row))
            settings.appOverrides = apps
        } else if let index = settings.actionBindings?.firstIndex(where: { $0.trigger.gesture == trigger }) {
            removed = settings.actionBindings!.remove(at: index).action
        } else {
            let device = try device(arguments, settings)
            var value = taps(device, settings)
            let current = trigger.assignment(in: value).binding, enabled = value.gestures.tapToClick
            guard current.action != .none else { throw MCPToolError("\(trigger.title) is not assigned.") }
            removed = action(current)
            _ = value.setLayerAction(.none, shortcut: nil, for: trigger)
            value.gestures.tapToClick = enabled
            setTaps(value, device, &settings)
        }
        return Outcome(result: ["gesture": trigger.rawValue, "title": trigger.title, "removed": removed.map { title($0, settings) } ?? "Nothing"], changed: true)
    }

    // MARK: Settings

    private struct Accessor { let get: (StoredSettings) -> Any, set: (inout StoredSettings, Any) -> Void }
    /// Bridges a catalogue field to the model. Values are range-checked before `set` runs.
    private func accessor(_ field: MCPSettingField) -> Accessor {
        func make<Value>(_ get: @escaping (StoredSettings) -> Value, _ set: @escaping (inout StoredSettings, Value) -> Void) -> Accessor {
            Accessor(get: get) { settings, value in if let value = value as? Value { set(&settings, value) } }
        }
        func direct<Value>(_ path: WritableKeyPath<StoredSettings, Value>) -> Accessor { make({ $0[keyPath: path] }, { $0[keyPath: path] = $1 }) }
        func device(_ path: WritableKeyPath<ProfileDevices, Bool>) -> Accessor {
            make({ $0.resolvedDevices[keyPath: path] }, { var devices = $0.resolvedDevices; devices[keyPath: path] = $1; $0.devices = devices })
        }
        func hud<Value>(_ get: @escaping (AppExplorerSettings) -> Value, _ path: WritableKeyPath<AppExplorerSettings, Value?>) -> Accessor {
            make({ get($0.appExplorer ?? AppExplorerSettings()) }, { var explorer = $0.appExplorer ?? AppExplorerSettings(); explorer[keyPath: path] = $1; $0.appExplorer = explorer })
        }
        func motion<Value>(_ get: @escaping (MotionProfile) -> Value, _ set: @escaping (inout MotionProfile, Value) -> Void) -> Accessor {
            make({ get($0.resolvedPointerMotion) }, { settings, value in
                settings.pointerCoastBaseline = settings.resolvedPointerCoastBaseline
                var motion = settings.resolvedPointerMotion; set(&motion, value); settings.pointerMotion = motion
            })
        }
        // Keep the raw curve while several of its values change; it is checked and tidied at the end.
        func cursor(_ path: WritableKeyPath<CursorResponse, Double>) -> Accessor {
            motion({ $0.resolvedCursorResponse[keyPath: path] }, { var curve = $0.cursorResponse ?? $0.resolvedCursorResponse; curve[keyPath: path] = $1; $0.cursorResponse = curve })
        }
        func scroll(_ path: WritableKeyPath<ScrollResponse, Double>) -> Accessor {
            motion({ $0.resolvedScrollResponse[keyPath: path] }, { var curve = $0.scrollResponse ?? $0.resolvedScrollResponse; curve[keyPath: path] = $1; $0.scrollResponse = curve })
        }
        func dragging<Value>(_ path: WritableKeyPath<DraggingSettings, Value>) -> Accessor {
            make({ $0.resolvedNavigatorDragging[keyPath: path] }, { var value = $0.resolvedNavigatorDragging; value[keyPath: path] = $1; $0.navigatorDragging = value })
        }
        /// Taps apply to both trackpads, and to any calibration that would hide the new value.
        func tap<Value>(_ get: @escaping (ProfileGestures) -> Value, calibration: WritableKeyPath<TapCalibrationSettings, Double?>? = nil,
                        _ set: @escaping (inout ProfileGestures, Value) -> Void) -> Accessor {
            make({ settings in get((settings.navigatorTapCalibration ?? TapCalibrationSettings()).applying(to: taps(.navigator, settings))) }, { settings, value in
                for device in GestureDevice.allCases.reversed() where device == .navigator || hasOwnAppleTaps(settings) {
                    var taps = taps(device, settings); set(&taps, value); setTaps(taps, device, &settings)
                }
                if let calibration, let seconds = value as? Double {
                    if settings.navigatorTapCalibration?[keyPath: calibration] != nil { settings.navigatorTapCalibration![keyPath: calibration] = seconds }
                    if settings.appleTapCalibration?[keyPath: calibration] != nil { settings.appleTapCalibration![keyPath: calibration] = seconds }
                }
            })
        }
        func swipe(double: Bool, _ get: @escaping (DoubleTapSwipeSettings) -> Double, calibration: WritableKeyPath<TapCalibrationSettings, Double?>? = nil,
                   _ set: @escaping (inout DoubleTapSwipeSettings, Double) -> Void) -> Accessor {
            let fallback = double ? DoubleTapSwipeSettings() : .singleTapDefaults
            let families: [WritableKeyPath<ProfileGestures, DoubleTapSwipeSettings?>] = double
                ? [\.doubleTapSwipe, \.twoFingerDoubleTapSwipe] : [\.singleTapSwipe, \.oneFingerTapTwoFingerSwipe, \.twoFingerSingleTapSwipe]
            return tap({ get($0[keyPath: families[0]] ?? fallback) }, calibration: calibration) { taps, value in
                for family in families { var swipe = taps[keyPath: family] ?? fallback; set(&swipe, value); taps[keyPath: family] = swipe }
            }
        }
        switch field.id {
        case "general.enabled": return direct(\.enabled)
        case "general.navigator_enabled": return device(\.navigatorEnabled)
        case "general.apple_trackpad_enabled": return device(\.appleEnabled)
        case "general.share_tap_actions": return device(\.shareTapActions)
        case "hud.animations": return hud(\.resolvedAnimationsEnabled, \.animationsEnabled)
        case "hud.center_cursor_on_app_switch": return hud(\.resolvedCenterCursorOnAppSwitch, \.centerCursorOnAppSwitch)
        case "hud.swipe_navigation":
            return make({ ($0.appExplorer ?? AppExplorerSettings()).resolvedSwipeDirection.rawValue }, { (settings: inout StoredSettings, value: String) in
                var explorer = settings.appExplorer ?? AppExplorerSettings(); explorer.swipeDirection = HUDSwipeDirection(rawValue: value); settings.appExplorer = explorer
            })
        case "hud.invert_picker_direction": return hud(\.resolvedInvertPickerDirection, \.invertPickerDirection)
        case "hud.voice_auto_start": return hud(\.resolvedVoiceAutoStart, \.voiceAutoStart)
        case "hud.voice_auto_select": return hud(\.resolvedVoiceAutoSelect, \.voiceAutoSelect)
        case "cursor.fine_gain": return cursor(\.fineGain)
        case "cursor.fast_gain": return cursor(\.fastGain)
        case "cursor.transition_speed": return cursor(\.transitionCenter)
        case "cursor.transition_width": return cursor(\.transitionWidth)
        case "cursor.smoothing": return cursor(\.smoothing)
        case "cursor.fine_release": return cursor(\.fineRelease)
        case "cursor.fast_release": return cursor(\.fastRelease)
        case "cursor.release_shape": return cursor(\.releaseShape)
        case "scroll.slow_multiplier": return scroll(\.slowMultiplier)
        case "scroll.fast_multiplier": return scroll(\.fastMultiplier)
        case "scroll.transition_speed": return scroll(\.transitionSpeed)
        case "scroll.invert_horizontal": return motion(\.invertScrollX) { $0.invertScrollX = $1 }
        case "scroll.invert_vertical": return motion(\.invertScrollY) { $0.invertScrollY = $1 }
        case "scroll.coasting": return motion(\.kineticScroll) { $0.kineticScroll = $1 }
        case "scroll.coast_decay": return motion(\.kineticDecay) { $0.kineticDecay = $1 }
        case "dragging.tap_and_hold": return dragging(\.touchAndHoldDrag)
        case "dragging.regrip": return dragging(\.dragRegrip)
        case "dragging.regrip_window": return dragging(\.dragRegripWindow)
        case "gestures.tap_actions_enabled": return tap(\.gestures.tapToClick) { $0.gestures.tapToClick = $1 }
        case "gestures.tap_max_duration": return tap(\.gestures.tapMaxDuration) { $0.gestures.tapMaxDuration = $1 }
        case "gestures.tap_max_movement": return tap(\.gestures.tapMaxMovement) { $0.gestures.tapMaxMovement = $1 }
        case "gestures.keep_cursor_still_for_taps": return tap(\.gestures.resolvedKeepCursorStillForTaps) { $0.gestures.keepCursorStillForTaps = $1 }
        case "gestures.double_tap_interval": return tap(\.gestures.resolvedDoubleTapInterval, calibration: \.doubleTapInterval) { $0.gestures.doubleTapInterval = $1 }
        case "gestures.triple_tap_first_interval": return tap(\.gestures.resolvedTripleTapFirstInterval, calibration: \.tripleTapFirstInterval) { $0.gestures.tripleTapFirstInterval = $1 }
        case "gestures.triple_tap_second_interval": return tap(\.gestures.resolvedTripleTapSecondInterval, calibration: \.tripleTapSecondInterval) { $0.gestures.tripleTapSecondInterval = $1 }
        case "gestures.tap_swipe_window": return swipe(double: false, \.resolvedWindow, calibration: \.singleSwipeWindow) { $0.swipeWindow = $1 }
        case "gestures.tap_swipe_duration": return swipe(double: false, \.resolvedFastDuration, calibration: \.singleSwipeDuration) { $0.fastSwipeDuration = $1 }
        case "gestures.tap_swipe_distance": return swipe(double: false, \.resolvedDistance) { $0.swipeDistance = $1 }
        case "gestures.double_tap_swipe_window": return swipe(double: true, \.resolvedWindow, calibration: \.doubleSwipeWindow) { $0.swipeWindow = $1 }
        case "gestures.double_tap_swipe_distance": return swipe(double: true, \.resolvedDistance) { $0.swipeDistance = $1 }
        default: preconditionFailure("No accessor for \(field.id)")
        }
    }

    private func getSettings(_ arguments: [String: Any], settings: StoredSettings) throws -> Outcome {
        try only(["section"], arguments)
        let section = try choice(arguments, "section", MCPSettingField.sections.map(\.name))
        var result: [String: [String: Any]] = [:]
        for field in MCPSettingField.all where section == nil || field.section == section {
            result[field.section, default: [:]][field.name] = accessor(field).get(settings)
        }
        return Outcome(result: result)
    }

    private func updateSettings(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(Set(MCPSettingField.sections.map(\.name)), arguments)
        var next = settings
        var problems: [String] = [], fields: [MCPSettingField] = []
        for section in arguments.keys.sorted() {
            guard let values = arguments[section] as? [String: Any] else { problems.append("“\(section)” must be an object."); continue }
            for name in values.keys.sorted() {
                guard let field = MCPSettingField.all.first(where: { $0.section == section && $0.name == name }) else {
                    problems.append("“\(section).\(name)” is not a setting. Use one of: " + MCPSettingField.all.filter { $0.section == section }.map(\.name).joined(separator: ", ") + ".")
                    continue
                }
                do { accessor(field).set(&next, try checked(values[name]!, field)); fields.append(field) }
                catch let error as MCPToolError { problems.append(error.message) }
            }
        }
        if problems.isEmpty, fields.isEmpty { problems.append("Give at least one setting to change. get_settings shows them all.") }
        if let curve = next.pointerMotion?.cursorResponse {
            if curve.fineGain > curve.fastGain { problems.append("cursor.fine_gain (\(curve.fineGain)) cannot exceed cursor.fast_gain (\(curve.fastGain)). Set both.") }
            next.pointerMotion!.cursorResponse = curve.sanitized
        }
        if let curve = next.pointerMotion?.scrollResponse {
            if curve.slowMultiplier > curve.fastMultiplier { problems.append("scroll.slow_multiplier (\(curve.slowMultiplier)) cannot exceed scroll.fast_multiplier (\(curve.fastMultiplier)). Set both.") }
            next.pointerMotion!.scrollResponse = curve.sanitized
        }
        guard problems.isEmpty else { throw MCPToolError(problems.joined(separator: " ")) }
        var changes: [String: Any] = [:]
        for field in fields {
            let before = accessor(field).get(settings), after = accessor(field).get(next)
            if !(before as AnyObject).isEqual(after) { changes[field.id] = ["from": before, "to": after] }
        }
        if !changes.isEmpty { settings = next }
        return Outcome(result: ["changed": changes], changed: !changes.isEmpty)
    }
    private func checked(_ value: Any, _ field: MCPSettingField) throws -> Any {
        switch field.kind {
        case .bool: return try bool(value, field.id)
        case .number(let range):
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), range.contains(number.doubleValue) else {
                throw MCPToolError("“\(field.id)” must be a number from \(range.lowerBound.formatted(.number.grouping(.never))) to \(range.upperBound.formatted(.number.grouping(.never))).")
            }
            return number.doubleValue
        case .choice(let values):
            guard let text = value as? String, values.contains(text) else { throw MCPToolError("“\(field.id)” must be one of: " + values.joined(separator: ", ") + ".") }
            return text
        }
    }

    // MARK: Batch

    /// Runs every edit on a copy. One failure discards the copy; later edits
    /// still run so the caller sees every problem at once.
    private func batch(_ arguments: [String: Any], settings: inout StoredSettings) throws -> Outcome {
        try only(["edits", "dry_run"], arguments)
        let dryRun = try flag(arguments, "dry_run")
        guard let edits = arguments["edits"] as? [Any], (1...MCPToolCatalog.maximumBatchEdits).contains(edits.count) else {
            throw MCPToolError("“edits” must be a list of 1–\(MCPToolCatalog.maximumBatchEdits) edits.")
        }
        var tools = self
        tools.cache = RecordCache()
        var next = settings, changed = false
        var results: [[String: Any]] = [], problems: [String] = []
        for (index, item) in edits.enumerated() {
            var tool = ""
            do {
                guard let entry = item as? [String: Any] else { throw MCPToolError("Each edit must be an object with tool and arguments.") }
                try only(["tool", "arguments"], entry)
                tool = try text(entry, "tool", required: true, maximum: 64)!
                guard MCPToolCatalog.batchable.contains(tool) else {
                    throw MCPToolError(MCPToolCatalog.names.contains(tool)
                        ? "\(tool) can't be part of a batch; call it on its own."
                        : "Unknown tool. Use one of: " + MCPToolCatalog.batchable.joined(separator: ", ") + ".")
                }
                guard let values = entry["arguments"] as? [String: Any] else { throw MCPToolError("“arguments” must be an object.") }
                var copy = next
                let outcome = try tools.call(tool, arguments: values, settings: &copy)
                if let rejected = (outcome.result as? [String: Any])?["rejected"] as? [[String: Any]], !rejected.isEmpty {
                    throw MCPToolError(rejected.map { "bookmarks[\($0["index"] ?? "")]: \($0["reason"] ?? "")" }.joined(separator: " "))
                }
                next = copy
                changed = changed || outcome.changed
                results.append(["index": index, "tool": tool, "changed": outcome.changed, "result": outcome.result])
            } catch let error as MCPToolError { problems.append("edits[\(index)]\(tool.isEmpty ? "" : " " + tool): \(error.message)") }
        }
        guard problems.isEmpty else {
            throw MCPToolError("Nothing was changed. \(problems.count) of \(edits.count) edits failed; later ones may fail because of earlier ones.\n" + problems.joined(separator: "\n"))
        }
        if !dryRun { settings = next }
        return Outcome(result: ["dry_run": dryRun, dryRun ? "would_change" : "changed": changed, "results": results], changed: changed && !dryRun)
    }
}

// MARK: - Store

extension MCPSettingsTools {
    /// Releases and reopens the trackpads around a change to which ones Rota
    /// uses, as the Settings switches do. Set once at launch.
    static var trackpads: (suspend: () -> Void, resume: () -> Void)?
    /// The settings file and sync, provided by the app at launch.
    struct SettingsAccess {
        var export: () throws -> String
        /// Checks a settings file and lists what it would change; saves it unless `dryRun`.
        var load: (_ yaml: String, _ dryRun: Bool) throws -> [String]
        var status: () -> [String: Any]
        var syncNow: () -> Void
    }
    static var access: SettingsAccess?
    private func settingsAccess() throws -> SettingsAccess {
        guard let access = Self.access else { throw MCPToolError("Rota is still starting. Try again in a moment.") }
        return access
    }

    /// Runs one tool against the live store. Every write is a single
    /// assignment, so it persists, encrypts and syncs like any Settings edit.
    func perform(_ name: String, arguments: [String: Any], store: SettingsStore) throws -> Any {
        switch name {
        case "list_profiles": try only([], arguments); return profiles(store)
        case "create_profile":
            try only(["name", "start_from"], arguments)
            let title = try text(arguments, "name", required: true, maximum: 80)!
            try unusedName(title, among: store.configurationProfiles.map(\.name), what: "profile")
            let fresh = try choice(arguments, "start_from", ["current", "defaults"]) == "defaults"
            guard store.configurationProfiles.count < 20 else { throw MCPToolError("At most 20 profiles can be saved. Delete one in Rota's settings first.") }
            switching { store.renameConfiguration(title, for: store.addConfiguration(fresh: fresh)) }
            return profiles(store)
        case "switch_profile":
            try only(["profile"], arguments)
            let key = try text(arguments, "profile", required: true, maximum: 200)!
            let named = store.configurationProfiles.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
            guard let target = store.configurationProfiles.first(where: { $0.id == key }) ?? (named.count == 1 ? named[0] : nil) else {
                throw MCPToolError(named.isEmpty ? "No profile matches “\(key)”. Use list_profiles to see ids and names." : "More than one profile is named “\(key)”. Use its id from list_profiles.")
            }
            if target.id != store.activeConfigurationID { switching { store.selectConfiguration(target.id) } }
            return profiles(store)
        case "export_settings":
            try only([], arguments)
            do { return ["yaml": try settingsAccess().export()] }
            catch let error as MCPToolError { throw error }
            catch { throw MCPToolError("The settings could not be exported. " + error.localizedDescription) }
        case "import_settings":
            try only(["yaml", "dry_run"], arguments)
            guard let yaml = arguments["yaml"] as? String, !yaml.isEmpty else { throw MCPToolError("yaml is required.") }
            let dryRun = try flag(arguments, "dry_run")
            do {
                let changes = try settingsAccess().load(yaml, dryRun)
                return ["saved": !dryRun && !changes.isEmpty, "change_count": changes.count, "changes": Array(changes.prefix(100))]
            } catch let error as MCPToolError { throw error }
            catch { throw MCPToolError("These settings can’t be used. " + error.localizedDescription) }
        case "sync_status": try only([], arguments); return try settingsAccess().status()
        case "sync_now":
            try only([], arguments)
            let access = try settingsAccess()
            guard access.status()["home"] as? String != "none" else { throw MCPToolError("Sync is not set up. Choose where settings live in Settings → Sync & backup.") }
            access.syncNow()
            return ["started": true, "next": "Call sync_status for the result."]
        default:
            var tools = self
            tools.shortcuts = store.captureShortcuts?() ?? store.configurationProfiles.first { $0.id == store.activeConfigurationID }?.shortcuts ?? shortcuts
            var settings = store.settings
            let outcome = try tools.call(name, arguments: arguments, settings: &settings)
            guard outcome.changed else { return outcome.result }
            if settings.enabled == store.settings.enabled, settings.resolvedDevices == store.settings.resolvedDevices { store.settings = settings }
            else {
                Self.trackpads?.suspend()
                store.settings = settings
                Self.trackpads?.resume()
            }
            return outcome.result
        }
    }
    private func profiles(_ store: SettingsStore) -> [String: Any] {
        ["active": store.activeConfigurationName,
         "profiles": store.configurationProfiles.map { ["id": $0.id, "name": $0.name, "active": $0.id == store.activeConfigurationID] }]
    }
    /// Releases hotkeys and trackpads first, so nothing stays held across a switch.
    private func switching(_ change: () -> Void) {
        NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
        Self.trackpads?.suspend()
        change()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
            Self.trackpads?.resume()
        }
    }
}
