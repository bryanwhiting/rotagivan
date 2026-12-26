import Foundation
import ConfigurationYAML
import CYaml

extension ShortcutConfiguration {
    func preferences(defaultID: UInt32 = 1) throws -> [String: Any] {
        let encoder = JSONEncoder()
        var result: [String: Any] = [
            "shortcut.normal": try encoder.encode(normal),
            "shortcut.precision": try encoder.encode(precision),
            "shortcut.additional": try encoder.encode(additional),
            "shortcut.profileActions": try encoder.encode(profileActions),
            "shortcut.drag": try encoder.encode(resolvedDragShortcut(defaultID: defaultID)),
            "shortcut.hold": holdToActivate
        ]
        for (index, action) in actions.enumerated() {
            result["shortcut.action.\(index + 3)"] = try encoder.encode(action)
        }
        return result
    }
}

struct AppConfiguration: Codable {
    var formatVersion = 1
    var settings: StoredSettings
    var shortcuts: ShortcutConfiguration
    var profiles: [ConfigurationProfile]? = nil
    var activeConfigurationID: String? = nil

    @MainActor init(store: SettingsStore) {
        settings = store.settings
        shortcuts = ShortcutConfiguration(.shared)
        profiles = store.profileSnapshot(shortcuts: shortcuts)
        activeConfigurationID = store.activeConfigurationID
    }

    init(settings: StoredSettings, shortcuts: ShortcutConfiguration) {
        self.settings = settings
        self.shortcuts = shortcuts
    }

    static func parse(_ yaml: String) throws -> Self {
        guard YAMLAnchors.firstLine(in: yaml) == nil else {
            throw ConfigurationError("YAML anchors and aliases are not supported in configurations.")
        }
        // Inspect numeric values BEFORE model decoding, which may sanitize
        // old cursor curves. Invalid imports must not silently change values.
        let raw = try ConfigurationYAML.decode(ConfigurationValue.self, from: yaml)
        // A lone scalar (e.g. an unrecognised sync blob) would otherwise fail
        // the per-string length check as "config is too long."
        guard case .object = raw else { throw ConfigurationError("This isn’t a Rota configuration.") }
        try raw.validate()
        let result = try ConfigurationYAML.decode(File.self, from: yaml).configuration()
        try result.validate()
        return result
    }

    /// The settings file lists each profile once. Older files also repeat the
    /// active profile at the top level, and that copy is the one Rota loads.
    private struct File: Codable {
        var formatVersion: Int
        var settings: StoredSettings?
        var shortcuts: ShortcutConfiguration?
        var profiles: [ConfigurationProfile]?
        var activeConfigurationID: String?

        func configuration() throws -> AppConfiguration {
            var profiles = profiles
            let active = profiles?.firstIndex { $0.id == activeConfigurationID } ?? (activeConfigurationID == nil && profiles?.isEmpty == false ? 0 : nil)
            guard let settings = settings ?? active.flatMap({ profiles?[$0].settings }),
                  let shortcuts = shortcuts ?? active.flatMap({ profiles?[$0].shortcuts }) else {
                throw ConfigurationError("This settings file needs at least one profile, and activeConfigurationID must name one of them.")
            }
            var result = AppConfiguration(settings: settings, shortcuts: shortcuts)
            result.formatVersion = formatVersion
            if let active { profiles?[active].settings = settings; profiles?[active].shortcuts = shortcuts }
            result.profiles = profiles
            result.activeConfigurationID = activeConfigurationID ?? active.flatMap { profiles?[$0].id }
            return result
        }
    }

    /// Reading Chrome's history is the person's own choice in Settings: a profile
    /// that does not have it in `current` does not gain it from a file an agent sends.
    func withoutNewHistoryAccess(comparedTo current: Self) -> Self {
        func allowed(_ id: String?) -> Bool {
            (current.profiles?.first { $0.id == id }?.settings ?? (id == current.activeConfigurationID ? current.settings : nil))?.resolvedSearchChromeHistory == true
        }
        var result = self
        if !allowed(activeConfigurationID ?? current.activeConfigurationID) { result.settings.searchChromeHistory = nil }
        result.profiles = profiles?.map { profile in
            var profile = profile
            if !allowed(profile.id) { profile.settings.searchChromeHistory = nil }
            return profile
        }
        return result
    }

    /// These settings with out-of-range numbers corrected, or nil when none are.
    /// Earlier versions, and settings imported from ZSA's app, could hold values
    /// that Rota then refused to export or sync, on every attempt.
    func repaired() throws -> Self? {
        guard (try? validate()) == nil else { return nil }
        let result = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(
            JSONDecoder().decode(ConfigurationValue.self, from: JSONEncoder().encode(self)).clamped()))
        try result.validate()
        return result
    }

    func yaml() throws -> String {
        try validate()
        let whole = profiles == nil
        let file = File(formatVersion: formatVersion, settings: whole ? settings : nil,
            shortcuts: whole ? shortcuts : nil, profiles: profiles, activeConfigurationID: activeConfigurationID)
        // The same settings always give the same text, so git and sync services
        // see only real changes.
        let body = try ConfigurationYAML.encode(JSONDecoder().decode(ConfigurationValue.self, from: JSONEncoder().encode(file)).sorted())
        // Refuse to publish a partial snapshot if a newly added setting is not
        // represented by the YAML codec. This covers nested HUD-layer actions,
        // every top-level profile, and shortcuts before local or cloud sync.
        let roundTrip = try ConfigurationYAML.decode(File.self, from: body).configuration()
        try roundTrip.validate()
        guard try roundTrip.syncFingerprint() == syncFingerprint() else {
            throw ConfigurationError("Configuration export omitted one or more settings.")
        }
        return "# Rota settings. Edit this file and Rota loads it; Rota rewrites it when you\n# change something in the app, so comments are not kept. API keys are never here.\n" + body
    }

    static func factory(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "DefaultConfiguration", withExtension: "yaml") else {
            throw ConfigurationError("The bundled default configuration is missing.")
        }
        return try parse(String(contentsOf: url, encoding: .utf8))
    }

    func validate() throws {
        guard (settings.actionBindings ?? []).isValidBindings(global: true) else {
            throw ConfigurationError("Bindings need unique triggers and valid actions. Global letter hotkeys need a modifier.")
        }
        guard settings.resolvedHotkeyDictionary.isValidDictionary else {
            throw ConfigurationError("Macros need unique IDs, nonempty names, 1–32 keystroke, open-app or typed-text (1–512 characters) steps, a 0–2000 ms step delay, and a valid pack scope (an app bundle ID or an http(s) website, not both; maximum 500 macros).")
        }
        if let profiles {
            guard !profiles.isEmpty, profiles.count <= 20, Set(profiles.map(\.id)).count == profiles.count,
                  profiles.contains(where: { $0.id == activeConfigurationID }),
                  profiles.allSatisfy({ !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 80 }) else {
                throw ConfigurationError("Profiles need unique IDs, names, and a valid active profile (maximum 20).")
            }
            for profile in profiles { try AppConfiguration(settings: profile.settings, shortcuts: profile.shortcuts).validate() }
        } else if activeConfigurationID != nil { throw ConfigurationError("The active profile has no profile library.") }
        if let explorer = settings.appExplorer {
            guard explorer.hasValidFavorites else {
                throw ConfigurationError("HUD needs named apps, web URLs, or HUD layers with unique directions: up to 16 slots per layer, four nested layers, and 256 entries total. URLs must be HTTP(S) without embedded credentials.")
            }
        }
        let commands = settings.resolvedApplicationCommands
        guard commands.count <= 500, Set(commands.map(\.id)).count == commands.count,
              commands.allSatisfy(\.isValid) else {
            throw ConfigurationError("Application commands need unique IDs, valid app identifiers, bounded names and descriptions, and physical keys or HTTP(S) URLs targeting their own app (maximum 500).")
        }
        let apps = settings.appOverrides ?? []
        guard apps.count <= 100, Set(apps.map(\.bundleID)).count == apps.count,
              apps.allSatisfy({ !$0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.name.isEmpty &&
                  Set($0.bindings.map(\.trigger)).count == $0.bindings.count &&
                  $0.bindings.allSatisfy { ($0.action != .shortcut || $0.shortcut != nil) &&
                      ($0.trigger.direction == nil || [.none, .shortcut, .appExplorer].contains($0.action)) } }) else {
            throw ConfigurationError("App overrides need unique bundle IDs and gestures, and keyboard actions need a recorded shortcut.")
        }
        guard formatVersion == 1 else { throw ConfigurationError("Unsupported formatVersion \(formatVersion). This app supports 1.") }
        let extra = settings.additionalProfiles ?? []
        let allIDs = [UInt32(1), 2] + extra.map(\.id)
        let allValid = Set(allIDs)
        let removed = settings.removedLayerIDs ?? []
        let ids = allIDs.filter { !removed.contains($0) }
        let valid = Set(ids)
        guard extra.count <= 98, allValid.count == allIDs.count,
              extra.allSatisfy({ $0.id >= 100 && $0.id < UInt32.max - 100 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ConfigurationError("Layers need unique IDs (additional IDs start at 100); at most 100 layers are supported.")
        }
        guard removed.isSubset(of: [1, 2]), !ids.isEmpty else {
            throw ConfigurationError("Removed layers must be legacy layer IDs, and at least one layer must remain.")
        }
        guard valid.contains(settings.defaultProfileID ?? ids[0]) else { throw ConfigurationError("The default layer does not exist.") }
        guard (!removed.contains(1) || !shortcuts.normal.enabled) &&
              (!removed.contains(2) || !shortcuts.precision.enabled) else {
            throw ConfigurationError("A removed layer cannot keep an activation shortcut.")
        }
        let references = Array((settings.profileNames ?? [:]).keys)
            + Array((settings.profileGestures ?? [:]).keys)
            + Array((settings.sliderBaselines ?? [:]).keys)
            + Array(settings.customTapProfiles ?? [])
            + Array(shortcuts.profileActions.keys)
        guard references.allSatisfy(valid.contains), shortcuts.additional.keys.allSatisfy({ valid.contains($0) && $0 >= 100 }) else {
            throw ConfigurationError("A setting or shortcut refers to a layer that does not exist.")
        }
        if let overrides = settings.devices?.appleLayerGestures {
            guard overrides.keys.allSatisfy(valid.contains) else { throw ConfigurationError("Apple actions refer to a missing layer.") }
            for (id, gestures) in overrides {
                var copy = settings
                copy.devices = nil
                copy.profileGestures = (copy.profileGestures ?? [:]).merging([id: gestures]) { _, new in new }
                try AppConfiguration(settings: copy, shortcuts: shortcuts).validate()
            }
        }
        guard shortcuts.actions.count == 3, shortcuts.profileActions.values.allSatisfy({ $0.count == 3 }) else {
            throw ConfigurationError("Each click/drag shortcut list must contain exactly three entries.")
        }
        for id in ids {
            let taps = settings.gestures(for: id)
            let pairs: [(TapAction?, RecordedShortcut?)] = [
                (taps.oneFingerTap, taps.oneFingerShortcut), (taps.twoFingerTap, taps.twoFingerShortcut),
                (taps.oneFingerDoubleTap, taps.oneFingerDoubleShortcut), (taps.twoFingerDoubleTap, taps.twoFingerDoubleShortcut),
                (taps.oneFingerTripleTap, taps.oneFingerTripleShortcut), (taps.twoFingerTripleTap, taps.twoFingerTripleShortcut)
            ]
            guard pairs.allSatisfy({ $0.0 != .shortcut || $0.1 != nil }) else {
                throw ConfigurationError("Layer \(id) has a keyboard tap action without a recorded shortcut.")
            }
        }
        // Also validate programmatically captured configurations before export.
        let data = try JSONEncoder().encode(self)
        try JSONDecoder().decode(ConfigurationValue.self, from: data).validate()
    }

    @MainActor func seedIfNeeded(_ defaults: UserDefaults = .standard, considerLegacySettings: Bool = true) throws {
        guard defaults.data(forKey: "settings.v1") == nil else { return }
        // Leave existing legacy installs to their original migration path.
        if considerLegacySettings, defaults.persistentDomain(forName: "local.navigator.clone")?["settings.v1"] != nil { return }
        try validate()
        defaults.set(try JSONEncoder().encode(settings), forKey: "settings.v1")
        for (key, value) in try shortcuts.preferences(defaultID: settings.resolvedDefaultProfileID) { defaults.set(value, forKey: key) }
        if let profiles, let activeConfigurationID {
            defaults.set(try JSONEncoder().encode(ConfigurationLibrary(activeID: activeConfigurationID, profiles: profiles)), forKey: "configurationProfiles.v1")
        }
        Self.markCurrent(defaults)
    }

    static func markCurrent(_ defaults: UserDefaults) {
        for key in ["migration.rota.v1", "migration.rota.independentFineMotion.v1", "migration.rota.cursorTransitionRange.v1"] {
            defaults.set(true, forKey: key)
        }
    }
}

/// Finds YAML anchors and aliases before a document is built. Building it expands
/// aliases, and an expanded mapping key is hashed whole, so a few nested aliases
/// used as a key would otherwise keep Rota busy for hours.
enum YAMLAnchors {
    /// The line of the first anchor or alias. Nil when there is none before the
    /// end or the first syntax error, which the real parser then reports.
    static func firstLine(in yaml: String) -> Int? {
        var parser = yaml_parser_t()
        guard yaml_parser_initialize(&parser) == 1 else { return nil }
        defer { yaml_parser_delete(&parser) }
        var yaml = yaml
        return yaml.withUTF8 { bytes in
            guard let start = bytes.baseAddress else { return nil }
            yaml_parser_set_input_string(&parser, start, bytes.count)
            yaml_parser_set_encoding(&parser, YAML_UTF8_ENCODING)
            while true {
                var event = yaml_event_t()
                guard yaml_parser_parse(&parser, &event) == 1 else { return nil }
                defer { yaml_event_delete(&event) }
                let found: Bool
                switch event.type {
                case YAML_ALIAS_EVENT: found = true
                case YAML_SCALAR_EVENT: found = event.data.scalar.anchor != nil
                case YAML_SEQUENCE_START_EVENT: found = event.data.sequence_start.anchor != nil
                case YAML_MAPPING_START_EVENT: found = event.data.mapping_start.anchor != nil
                case YAML_STREAM_END_EVENT, YAML_NO_EVENT: return nil
                default: found = false
                }
                if found { return Int(event.start_mark.line) + 1 }
            }
        }
    }
}

struct ConfigurationError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Lossless data-only preflight; no preferences or runtime state are touched.
private indirect enum ConfigurationValue: Codable {
    case object([String: Self]), array([Self]), number(Double), string(String), bool(Bool), null

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        // Yams can decode quoted numeric key labels as Double. Preserve the
        // schema's string type before rebuilding action objects for validation.
        if decoder.codingPath.last?.stringValue == "keyLabel",
           let label = try? box.decode(String.self) { self = .string(label) }
        else if box.decodeNil() { self = .null }
        else if let object = try? box.decode([String: Self].self) { self = .object(object) }
        else if let array = try? box.decode([Self].self) { self = .array(array) }
        else if let bool = try? box.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? box.decode(Double.self) { self = .number(number) }
        else { self = .string(try box.decode(String.self)) }
    }

    private static let ranges: [String: ClosedRange<Double>] = [
        "stepDelayMilliseconds": 0...2000,
        "swipeWindow": 0.1...0.8, "swipeDistance": 20...240,
        "fastSwipeDuration": 0.06...0.3,
        "slowMultiplier": 0...ScrollResponse.maximumMultiplier, "fastMultiplier": 0...ScrollResponse.maximumMultiplier,
        "transitionSpeed": ScrollResponse.minimumTransition...ScrollResponse.maximumTransition,
        "fineGain": 0...CursorResponse.maximumGain, "fastGain": 0...CursorResponse.maximumGain,
        "transitionCenter": CursorResponse.minimumCenter...CursorResponse.maximumCenter,
        "transitionWidth": CursorResponse.minimumWidth...CursorResponse.maximumWidth,
        "smoothing": 0...100, "releaseShape": 0...100,
        "fineRelease": 0...CursorResponse.maximumRelease, "fastRelease": 0...CursorResponse.maximumRelease,
        "cursorSpeed": 0...ProfileMaximum.cursorSpeed, "fineCursorSpeed": 0...ProfileMaximum.cursorSpeed,
        "cursorAcceleration": 1...ProfileMaximum.cursorAcceleration, "fineCursorAcceleration": 1...ProfileMaximum.cursorAcceleration,
        "cursorDeceleration": 0...ProfileMaximum.cursorFalloff, "fineCursorFalloff": 0...ProfileMaximum.cursorFalloff,
        "cursorFalloff": 0...ProfileMaximum.cursorFalloff, "cursorSpeedTransition": 0...ProfileMaximum.cursorSpeedTransition,
        "scrollMultiplier": 0...ProfileMaximum.scrollSpeed, "scrollSpeed": 0...ProfileMaximum.scrollSpeed,
        "scrollAcceleration": 1...ProfileMaximum.scrollAcceleration, "kineticDecay": 0...1, "coastCoefficient": 0...1, "pointerCoastBaseline": 0...1,
        "tapMaxDuration": 0...1, "tapImpactSpeed": 0...1, "tapMaxMovement": 0...160, "tapMovementRadius": 0...160,
        "dragRegripWindow": 0...2, "regripWindow": 0...2, "navigatorRegripBaseline": 0...2, "secondFingerGracePeriod": 0...2,
        "doubleTapInterval": 0.05...0.6, "doubleTapDelay": 0.05...0.6, "keyCode": 0...127,
        "tripleTapFirstInterval": 0.05...0.6, "tripleTapSecondInterval": 0.05...0.6,
        "singleSwipeWindow": 0.1...0.8, "doubleSwipeWindow": 0.1...0.8, "singleSwipeDuration": 0.06...0.3,
        "modifiers": 0...Double(UInt32.max), "gain": 0...CursorResponse.maximumGain, "x": 0...1, "inputRange": 250...8000
    ]

    /// Every number moved to the nearest one Rota accepts.
    func clamped(key: String = "") -> Self {
        switch self {
        case .object(let values): return .object(values.reduce(into: [:]) { $0[$1.key] = $1.value.clamped(key: $1.key) })
        case .array(let values): return .array(values.map { $0.clamped(key: key) })
        case .number(let value):
            guard value.isFinite, let range = Self.ranges[key], !range.contains(value) else { return self }
            return .number(min(range.upperBound, max(range.lowerBound, value)))
        default: return self
        }
    }

    /// Swift encodes dictionaries keyed by layer number, and sets, in random order.
    func sorted(key: String = "") -> Self {
        func number(_ value: Self) -> Double { if case .number(let number) = value { return number }; return 0 }
        switch self {
        case .object(let values): return .object(values.reduce(into: [:]) { $0[$1.key] = $1.value.sorted(key: $1.key) })
        case .array(let values) where ["profileNames", "profileGestures", "appleLayerGestures", "sliderBaselines", "additional", "profileActions"].contains(key) && values.count % 2 == 0:
            let pairs = stride(from: 0, to: values.count, by: 2).map { (values[$0], values[$0 + 1].sorted()) }
            return .array(pairs.sorted { number($0.0) < number($1.0) }.flatMap { [$0.0, $0.1] })
        case .array(let values) where ["customTapProfiles", "removedLayerIDs"].contains(key):
            return .array(values.sorted { number($0) < number($1) })
        case .array(let values): return .array(values.map { $0.sorted() })
        default: return self
        }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .object(let v): try box.encode(v)
        case .array(let v): try box.encode(v)
        case .number(let v): try box.encode(v)
        case .string(let v): try box.encode(v)
        case .bool(let v): try box.encode(v)
        case .null: try box.encodeNil()
        }
    }

    func validate(key: String = "", path: String = "config") throws {
        switch self {
        case .object(let values):
            let allowed: String
            // A customized built-in HUD default is keyed by its group, and some group
            // names ("windowManager", "actions") are also names of other sections.
            let role = path.hasSuffix(".builtInDefaults." + key) ? "builtInDefaultLayout" : key
            switch role {
            case "": allowed = "formatVersion settings shortcuts profiles activeConfigurationID"
            case "builtInDefaults": allowed = ExplorerReservedGroup.allCases.map(\.rawValue).joined(separator: " ")
            case "builtInDefaultLayout": allowed = "favorites slotCount recentSources"
            case "recentSources": allowed = "apps chromeTabs slackChannels"
            case "profiles": allowed = "id name settings shortcuts"
            case "devices": allowed = "navigatorEnabled appleEnabled shareTapActions appleLayerGestures"
            case "settings": allowed = "websiteBookmarks applicationCommands actionVocabulary actionBindings enabled launchAtLogin searchChromeHistory normal precision pointerMotion pointerCoastBaseline navigatorDragging navigatorRegripBaseline gestures oneFingerTap twoFingerTap additionalProfiles removedLayerIDs profileNames profileGestures customTapProfiles defaultProfileID sliderBaselines sliderBaselineRevision appOverrides appExplorer devices navigatorTapCalibration appleTapCalibration hotkeyDictionary"
            case "applicationCommands": allowed = "id bundleID appName name detail action enabled"
            case "actionVocabulary": allowed = "actionID keywordSets"
            case "hotkeyDictionary": allowed = "id name shortcut steps stepDelayMilliseconds sequence activationShortcut packName appBundleID appName website"
            case "sequence": allowed = "kind shortcut bundleID appName text"
            case "navigatorTapCalibration", "appleTapCalibration": allowed = "doubleTapInterval tripleTapFirstInterval tripleTapSecondInterval singleSwipeWindow singleSwipeDuration doubleSwipeWindow"
            case "appExplorer": allowed = "actionBindings builtInDefaults defaultMode favorites holdShortcut holdLayers theme animationsEnabled centerCursorOnAppSwitch slotCount windowManager swipeDirection invertPickerDirection voiceAutoDecide voiceAutoStart voiceAutoSelect"
            case "windowManager": allowed = "actionBindings layout layers shortcuts favorites slotCount"
            case "layers", "holdLayers": allowed = "builtIn actionBindings id name position holdShortcut favorites windowLayout slotCount activation windowTilesConfigured launchShortcut appBundleID appName computers"
            case "favorites", "children": allowed = "actionBindings direction bundleID name url iconSymbol children groupMode action shortcut activationShortcut holdLayers slotCount showsWindows windowPlacement"
            case "actionBindings": allowed = "id trigger action"
            case "trigger": allowed = "keyboard gesture"
            case "action", "assignedAction", "websiteBookmarks": allowed = "kind keyCode modifiers keyLabel macroID hudLayerID hudPath windowOwnerPath hudNavigation bundleID name url targetBrowserBundleID command media windowPlacement tap"
            case "keyboard": allowed = "keyCode modifiers keyLabel"
            case "windowPlacement": allowed = "direction layout"
            case "holdShortcut", "launchShortcut", "steps": allowed = "keyCode modifiers keyLabel"
            case "appOverrides": allowed = "bundleID name enabled bindings"
            case "bindings": allowed = "trigger action shortcut"
            case "shortcut", "activationShortcut": allowed = "keyCode modifiers keyLabel macroID hudLayerID assignedAction"
            case "shortcuts": allowed = path.contains("windowManager") ? "command shortcut" : "normal precision actions additional profileActions dragShortcut holdToActivate"
            case "normal", "precision", "motion", "pointerMotion":
                allowed = path.contains(".shortcuts.") ? "keyCode modifiers enabled holdToActivate keyLabel" : "cursorResponse scrollResponse cursorSpeed cursorAcceleration scrollMultiplier invertScrollX invertScrollY kineticScroll kineticDecay scrollAcceleration cursorDeceleration fineCursorSpeed fineCursorAcceleration fineCursorFalloff cursorSpeedTransition"
            case "scrollResponse":
                allowed = "slowMultiplier fastMultiplier transitionSpeed"
                guard Set(allowed.split(separator:" ").map(String.init)).isSubset(of:Set(values.keys)) else {
                    throw ConfigurationError("\(path) must include Slow speed, Fast speed, and Transition point.")
                }
                if case .number(let slow)? = values["slowMultiplier"], case .number(let fast)? = values["fastMultiplier"], slow > fast {
                    throw ConfigurationError("\(path): Slow speed cannot exceed Fast speed.")
                }
            case "cursorResponse":
                allowed = "fineGain fastGain transitionCenter transitionWidth smoothing fineRelease fastRelease releaseShape"
                guard Set(allowed.split(separator: " ").map(String.init)).isSubset(of: Set(values.keys)) else {
                    throw ConfigurationError("\(path) must include all eight curve parameters. Export a complete configuration first.")
                }
                if case .number(let fine)? = values["fineGain"], case .number(let fast)? = values["fastGain"], fine > fast {
                    throw ConfigurationError("\(path): Fine speed cannot exceed Fast speed.")
                }
            case "gestures": allowed = "tapToClick tapMaxDuration tapMaxMovement keepCursorStillForTaps touchAndHoldDrag dragRegrip dragRegripWindow secondFingerGracePeriod doubleTapInterval tripleTapFirstInterval tripleTapSecondInterval"
            case "navigatorDragging": allowed = "touchAndHoldDrag dragRegrip dragRegripWindow"
            case "profileGestures", "appleLayerGestures": allowed = "gestures oneFingerTap twoFingerTap oneFingerShortcut twoFingerShortcut oneFingerDoubleTap twoFingerDoubleTap oneFingerDoubleShortcut twoFingerDoubleShortcut doubleTapSwipe singleTapSwipe oneFingerTapTwoFingerSwipe twoFingerSingleTapSwipe twoFingerDoubleTapSwipe twoFingerSwipe oneFingerTripleTap twoFingerTripleTap oneFingerTripleShortcut twoFingerTripleShortcut"
            case "doubleTapSwipe", "singleTapSwipe", "oneFingerTapTwoFingerSwipe", "twoFingerSingleTapSwipe", "twoFingerDoubleTapSwipe", "twoFingerSwipe": allowed = "enabled swipeWindow swipeDistance fastSwipeDuration appExplorerDirections left right up down topLeft topRight bottomLeft bottomRight"
            case "oneFingerShortcut", "twoFingerShortcut", "oneFingerDoubleShortcut", "twoFingerDoubleShortcut", "oneFingerTripleShortcut", "twoFingerTripleShortcut", "left", "right", "up", "down", "topLeft", "topRight", "bottomLeft", "bottomRight": allowed = "keyCode modifiers keyLabel macroID hudLayerID assignedAction"
            case "sliderBaselines": allowed = "cursorSpeed cursorAcceleration cursorFalloff scrollSpeed scrollAcceleration coastCoefficient tapImpactSpeed tapMovementRadius doubleTapDelay regripWindow"
            case "additionalProfiles": allowed = "id name motion"
            case "actions", "additional", "profileActions", "dragShortcut": allowed = "keyCode modifiers enabled holdToActivate keyLabel"
            default: throw ConfigurationError("Unexpected object at \(path).")
            }
            let known = Set(allowed.split(separator: " ").map(String.init))
            if let unknown = values.keys.sorted().first(where: { !known.contains($0) }) {
                throw ConfigurationError("Unknown setting: \(path).\(unknown)")
            }
            for (name, value) in values { try value.validate(key: name, path: path + "." + name) }
            if key == "action" || key == "assignedAction" || key == "websiteBookmarks" {
                let action = try JSONDecoder().decode(BindingAction.self, from: JSONEncoder().encode(self))
                guard action.isValid else { throw ConfigurationError("Invalid action at \(path).") }
            } else if values["macroID"] != nil || values["hudLayerID"] != nil || values["assignedAction"] != nil {
                let reference = try JSONDecoder().decode(RecordedShortcut.self, from: JSONEncoder().encode(self))
                guard reference.isValidExplorerShortcut else { throw ConfigurationError("Invalid macro or HUD-layer reference at \(path).") }
            }
        case .array(let values):
            if path.hasSuffix("." + key), ["profileNames", "profileGestures", "appleLayerGestures", "sliderBaselines", "additional", "profileActions"].contains(key) {
                guard values.count % 2 == 0 else { throw ConfigurationError("\(path) must contain alternating layer IDs and values.") }
                var seen = Set<Double>()
                for i in stride(from: 0, to: values.count, by: 2) {
                    guard case .number(let id) = values[i], id >= 1, id < Double(UInt32.max - 100), id.rounded() == id,
                          seen.insert(id).inserted else { throw ConfigurationError("\(path) has an invalid or duplicate layer ID.") }
                }
            } else if ["customTapProfiles", "removedLayerIDs"].contains(key) {
                var seen = Set<Double>()
                for value in values {
                    guard case .number(let id) = value, id >= 1, id < Double(UInt32.max - 100), id.rounded() == id,
                          seen.insert(id).inserted else { throw ConfigurationError("\(path) has an invalid or duplicate layer ID.") }
                }
            }
            for (i, value) in values.enumerated() { try value.validate(key: key, path: path + "[\(i)]") }
        case .number(let number):
            guard number.isFinite, number >= 0, Self.ranges[key]?.contains(number) ?? true else {
                throw ConfigurationError("\(path) is outside its supported range.")
            }
            if ["id", "keyCode", "modifiers", "defaultProfileID", "formatVersion", "sliderBaselineRevision"].contains(key),
               number.rounded() != number { throw ConfigurationError("\(path) must be an integer.") }
        case .string(let text):
            guard text.count <= (["url": 4096, "detail": 2000][key] ?? 512) else { throw ConfigurationError("\(path) is too long.") }
        default: break
        }
    }
}
