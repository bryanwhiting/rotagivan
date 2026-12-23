import Foundation

/// A settings document as plain data. Merging works on this rather than on the
/// app's types, so a setting written by a newer Rota survives a trip through an
/// older one instead of being dropped.
enum SettingsTree: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([SettingsTree]), object([String: SettingsTree])

    init(json data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }
    init<T: Encodable>(encoding value: T) throws { try self.init(json: JSONEncoder().encode(value)) }
    // JSONEncoder spells every Double so it reads back exactly; JSONSerialization
    // does not, and a last-digit difference would look like an edit.
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let value = try? box.decode([String: Self].self) { self = .object(value) }
        else if let value = try? box.decode([Self].self) { self = .array(value) }
        else if let value = try? box.decode(String.self) { self = .string(value) }
        else if let value = try? box.decode(Bool.self) { self = .bool(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else { self = .null }
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .null: try box.encodeNil()
        case .bool(let value): try box.encode(value)
        case .number(let value): try box.encode(value)
        case .string(let value): try box.encode(value)
        case .array(let value): try box.encode(value)
        case .object(let value): try box.encode(value)
        }
    }
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: json()) }
    var digest: String { (try? json()).map(SyncFiles.digest) ?? "" }

    subscript(key: String) -> SettingsTree? {
        get { if case .object(let values) = self { return values[key] }; return nil }
        set {
            guard case .object(var values) = self else { return }
            values[key] = newValue
            self = .object(values)
        }
    }
    var text: String? { if case .string(let value) = self { return value }; return nil }
    var items: [SettingsTree]? { if case .array(let values) = self { return values }; return nil }
}

/// The part of the configuration that belongs to the person, not the Mac:
/// `{formatVersion, profiles, secrets?}`. Which profile is active, whether Rota
/// is on, and whether it opens at login stay on each Mac, so switching profiles
/// or pausing Rota is never mistaken for an edit.
enum PortableSettings {
    static func tree(_ configuration: AppConfiguration, secrets: [String: String]? = nil) throws -> SettingsTree {
        try tree(configuration: SettingsTree(encoding: configuration), secrets: secrets)
    }

    /// `configuration` is an encoded `AppConfiguration`, possibly from another version.
    static func tree(configuration: SettingsTree, secrets: [String: String]?) throws -> SettingsTree {
        guard case .object(var root) = canonical(configuration, key: "") else { throw ConfigurationError("This isn’t a Rota configuration.") }
        let settings = root.removeValue(forKey: "settings"), shortcuts = root.removeValue(forKey: "shortcuts")
        root.removeValue(forKey: "activeConfigurationID")
        if root["profiles"]?.items?.isEmpty ?? true {
            guard let settings, let shortcuts else { throw ConfigurationError("This isn’t a Rota configuration.") }
            root["profiles"] = .array([.object(["id": .string("default"), "name": .string("Default"), "settings": settings, "shortcuts": shortcuts])])
        }
        if let secrets { root["secrets"] = .object(secrets.mapValues { .string($0) }) }
        return .object(root)
    }

    /// The complete configuration this build understands, with `activeID` selected
    /// when that profile still exists. Throws when the result would be invalid.
    static func configuration(_ tree: SettingsTree, activeID: String?) throws -> AppConfiguration {
        let result = try encoded(tree, activeID: activeID).decode(AppConfiguration.self)
        try result.validate()
        return result
    }
    /// The full on-the-wire shape, readable by every earlier Rota.
    static func encoded(_ tree: SettingsTree, activeID: String?) throws -> SettingsTree {
        guard case .object(var root) = tree, let profiles = root["profiles"]?.items,
              let active = profiles.first(where: { $0["id"]?.text == activeID }) ?? profiles.first,
              let id = active["id"], let settings = active["settings"], let shortcuts = active["shortcuts"] else {
            throw ConfigurationError("This isn’t a Rota configuration.")
        }
        root.removeValue(forKey: "secrets")
        root["settings"] = settings; root["shortcuts"] = shortcuts; root["activeConfigurationID"] = id
        return .object(root)
    }
    static func secrets(_ tree: SettingsTree) -> [String: String] {
        guard case .object(let values)? = tree["secrets"] else { return [:] }
        return values.compactMapValues(\.text).filter { SyncSecrets.isValidName($0.key) && $0.value.count <= 4096 }
    }

    /// Dictionaries keyed by layer number encode as [key, value, key, value…].
    static let pairLists: Set<String> = ["profileNames", "profileGestures", "appleLayerGestures", "sliderBaselines", "additional", "profileActions"]
    private static let sets: Set<String> = ["customTapProfiles", "removedLayerIDs"]
    /// One spelling per meaning: Swift dictionaries and sets encode in random order.
    private static func canonical(_ tree: SettingsTree, key: String) -> SettingsTree {
        switch tree {
        case .object(var values):
            if key == "settings" { values["enabled"] = .bool(true); values["launchAtLogin"] = .bool(false) }
            return .object(values.reduce(into: [:]) { $0[$1.key] = canonical($1.value, key: $1.key) })
        case .array(let values) where pairLists.contains(key):
            guard let pairs = SettingsMerge.pairs(values) else { return .array(values.map { canonical($0, key: "") }) }
            return .array(pairs.sorted { $0.key < $1.key }.flatMap { [.number($0.key), canonical($0.value, key: "")] })
        case .array(let values) where sets.contains(key):
            return .array(values.sorted { number($0) < number($1) })
        case .array(let values):
            return .array(values.map { canonical($0, key: "") })
        default: return tree
        }
    }
    /// Names of the settings that differ, such as `Default › settings.cursor.speed`.
    static func changes(from old: SettingsTree?, to new: SettingsTree?, path: String = "") -> [String] {
        guard old != new else { return [] }
        switch (old, new) {
        case (.object(let a)?, .object(let b)?):
            return Set(a.keys).union(b.keys).sorted().flatMap { key in
                changes(from: a[key], to: b[key], path: path.isEmpty || path.hasSuffix("› ") ? path + key : path + "." + key)
            }
        case (.array(let a)?, .array(let b)?) where path == "profiles":
            func named(_ list: [SettingsTree]) -> [String: SettingsTree] {
                Dictionary(list.map { ($0["id"]?.text ?? "", $0) }, uniquingKeysWith: { first, _ in first })
            }
            let before = named(a), after = named(b)
            return Set(before.keys).union(after.keys).sorted().flatMap { id -> [String] in
                let name = (after[id] ?? before[id])?["name"]?.text ?? id
                guard let was = before[id] else { return ["\(name) (new profile)"] }
                guard let now = after[id] else { return ["\(name) (profile removed)"] }
                return changes(from: was, to: now, path: name + " › ")
            }
        case (.array(let a)?, .array(let b)?) where a.count == b.count:
            return zip(a, b).enumerated().flatMap { changes(from: $1.0, to: $1.1, path: "\(path)[\($0)]") }
        default: return [path]
        }
    }
    private static func number(_ tree: SettingsTree) -> Double { if case .number(let value) = tree { return value }; return 0 }
}

/// Three-way merge: compared with the version both sides last agreed on, a value
/// only one side changed is taken from that side, so nothing is lost when two
/// Macs edit different things. When both changed the same value the newer edit
/// wins, and an edit beats a deletion.
///
/// The agreed version comes twice: `base` as this build understands it, to see
/// what this Mac changed, and `shared` as it was stored, to see what the other
/// side changed. They differ only by settings a newer Rota wrote.
struct SettingsMerge {
    /// True when this Mac's edit is the newer one.
    var preferLocal: Bool
    /// Treats each setting under a profile as one unit. Used when the detailed
    /// merge produced something invalid, such as two hotkeys on the same key.
    var coarse = false
    private(set) var conflicts: [String] = []

    init(preferLocal: Bool, coarse: Bool = false) { self.preferLocal = preferLocal; self.coarse = coarse }

    struct Result {
        var tree: SettingsTree
        var configuration: AppConfiguration
        /// Settings both sides changed; the newer value was kept.
        var conflicts: [String]
        /// The two versions could not be combined, so the newer one was kept whole.
        var tookWholeSide: Bool
    }
    /// Always ends in a valid configuration: detailed merge, then setting by
    /// setting, then the newer side whole.
    static func resolve(base: SettingsTree, shared: SettingsTree? = nil, local: SettingsTree, remote: SettingsTree, preferLocal: Bool, activeID: String?) throws -> Result {
        if local == remote || base == local {
            return Result(tree: remote, configuration: try PortableSettings.configuration(remote, activeID: activeID), conflicts: [], tookWholeSide: false)
        }
        for coarse in [false, true] {
            var merge = SettingsMerge(preferLocal: preferLocal, coarse: coarse)
            guard let tree = merge.merge(base, shared ?? base, local, remote, key: "", depth: 0, label: ""),
                  let configuration = try? PortableSettings.configuration(tree, activeID: activeID) else { continue }
            return Result(tree: tree, configuration: configuration, conflicts: merge.conflicts, tookWholeSide: false)
        }
        let winner = preferLocal ? local : remote
        return Result(tree: winner, configuration: try PortableSettings.configuration(winner, activeID: activeID), conflicts: [], tookWholeSide: true)
    }

    /// Values that only make sense whole: half of one shortcut and half of
    /// another is neither.
    private static let atomic: Set<String> = [
        "action", "assignedAction", "trigger", "keyboard", "shortcut", "activationShortcut", "holdShortcut", "launchShortcut", "dragShortcut",
        "windowPlacement", "position", "cursorResponse", "scrollResponse", "steps", "sequence", "keywordSets", "actions", "bindings", "hudPath", "windowOwnerPath"]
    /// Lists whose elements can be told apart, and what tells them apart.
    private static let identities: [String: [String]] = [
        "profiles": ["id"], "actionBindings": ["id"], "hotkeyDictionary": ["id"], "holdLayers": ["id"], "layers": ["id"],
        "additionalProfiles": ["id"], "applicationCommands": ["id"], "appOverrides": ["bundleID"], "actionVocabulary": ["actionID"],
        "favorites": ["direction"], "children": ["direction"], "websiteBookmarks": ["url", "targetBrowserBundleID"]]
    /// Elements of these lists are merged field by field; the rest are replaced whole.
    private static let mergeableElements: Set<String> = ["profiles", "holdLayers", "layers", "additionalProfiles"]

    static func pairs(_ values: [SettingsTree]) -> [(key: Double, value: SettingsTree)]? {
        guard values.count % 2 == 0 else { return nil }
        var result: [(key: Double, value: SettingsTree)] = []
        for index in stride(from: 0, to: values.count, by: 2) {
            guard case .number(let key) = values[index] else { return nil }
            result.append((key, values[index + 1]))
        }
        return Set(result.map(\.key)).count == result.count ? result : nil
    }

    private mutating func merge(_ base: SettingsTree?, _ shared: SettingsTree?, _ local: SettingsTree?, _ remote: SettingsTree?,
                                key: String, depth: Int, label: String) -> SettingsTree? {
        if local == remote || base == local { return remote }
        let remoteUnchanged = shared == remote
        // Nothing in here that this build does not understand: take it whole.
        if remoteUnchanged, base == shared { return local }
        guard let local else { return remoteUnchanged ? nil : remote }
        guard let remote else { return local }
        // Root → profiles → profile → settings → each setting is depth 4.
        // Shortcuts live under many names; a key code gives every one away.
        let isShortcut = local["keyCode"] != nil || remote["keyCode"] != nil
        if !Self.atomic.contains(key), !isShortcut, !(coarse && depth >= 4) {
            if case .object(let mine) = local, case .object(let theirs) = remote {
                return .object(mergeFields(base, shared, mine, theirs, depth: depth, label: label))
            }
            if case .array(let mine) = local, case .array(let theirs) = remote,
               let merged = mergeList(base?.items ?? [], shared?.items ?? [], mine, theirs, key: key, depth: depth, label: label) { return .array(merged) }
        }
        if remoteUnchanged { return local }
        conflicts.append(label.isEmpty ? key : label)
        return preferLocal ? local : remote
    }
    private mutating func mergeFields(_ base: SettingsTree?, _ shared: SettingsTree?, _ local: [String: SettingsTree],
                                      _ remote: [String: SettingsTree], depth: Int, label: String) -> [String: SettingsTree] {
        var result: [String: SettingsTree] = [:]
        for key in Set(local.keys).union(remote.keys).sorted() {
            result[key] = merge(base?[key], shared?[key], local[key], remote[key], key: key, depth: depth + 1, label: Self.label(label, key))
        }
        return result
    }
    private mutating func mergeList(_ base: [SettingsTree], _ shared: [SettingsTree], _ local: [SettingsTree], _ remote: [SettingsTree],
                                    key: String, depth: Int, label: String) -> [SettingsTree]? {
        if PortableSettings.pairLists.contains(key) {
            guard let old = Self.pairs(base), let stored = Self.pairs(shared), let mine = Self.pairs(local), let theirs = Self.pairs(remote) else { return nil }
            let a = Dictionary(uniqueKeysWithValues: old.map { ($0.key, $0.value) })
            let s = Dictionary(uniqueKeysWithValues: stored.map { ($0.key, $0.value) })
            let b = Dictionary(uniqueKeysWithValues: mine.map { ($0.key, $0.value) })
            let c = Dictionary(uniqueKeysWithValues: theirs.map { ($0.key, $0.value) })
            return Set(b.keys).union(c.keys).sorted().flatMap { id -> [SettingsTree] in
                merge(a[id], s[id], b[id], c[id], key: "", depth: depth + 1, label: label).map { [.number(id), $0] } ?? []
            }
        }
        guard let fields = Self.identities[key], let old = Self.index(base, fields), let stored = Self.index(shared, fields), let mine = Self.index(local, fields),
              let theirs = Self.index(remote, fields) else { return nil }
        var merged: [String: SettingsTree] = [:]
        for id in Set(mine.order).union(theirs.order).sorted() {
            let a = old.values[id], b = mine.values[id], c = theirs.values[id]
            let name = (b ?? c)?["name"]?.text
            let label = name.map { Self.label(label, $0) } ?? label
            // A tile is an app, a link, an action or a group; only two groups
            // can be combined.
            let mergeable = Self.mergeableElements.contains(key) || (b?["children"] != nil && c?["children"] != nil)
            merged[id] = merge(a, stored.values[id], b, c, key: mergeable ? "" : "action", depth: depth + 1, label: label)
        }
        // Keep the order of whichever side rearranged the list, then place the
        // other side's additions after the neighbour they had there.
        let shared = Set(old.order).intersection(mine.order)
        let reordered = old.order.filter(shared.contains) != mine.order.filter(shared.contains)
        let (first, second) = reordered || preferLocal && old.order.isEmpty ? (mine.order, theirs.order) : (theirs.order, mine.order)
        var order = first.filter { merged[$0] != nil }
        for (position, id) in second.enumerated() where merged[id] != nil && !order.contains(id) {
            let neighbour = second[..<position].last { order.contains($0) }
            order.insert(id, at: neighbour.flatMap(order.firstIndex(of:)).map { $0 + 1 } ?? (position == 0 ? 0 : order.count))
        }
        return order.compactMap { merged[$0] }
    }
    private static func index(_ values: [SettingsTree], _ fields: [String]) -> (order: [String], values: [String: SettingsTree])? {
        var order: [String] = [], result: [String: SettingsTree] = [:]
        for value in values {
            guard let first = value[fields[0]], first != .null else { return nil }
            let id = fields.map { value[$0]?.digest ?? "" }.joined(separator: "/")
            guard result.updateValue(value, forKey: id) == nil else { return nil }
            order.append(id)
        }
        return (order, result)
    }
    /// "settings.normal.cursorSpeed" reads better as "cursor speed".
    private static func label(_ prefix: String, _ key: String) -> String {
        if ["profiles", "settings", "appExplorer", "shortcuts", "formatVersion"].contains(key) { return prefix }
        let words = key.contains(" ") ? key : key.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        let readable = key.contains(where: \.isUppercase) && key.first?.isLowercase == true ? words.lowercased() : words
        return prefix.isEmpty ? readable : prefix + " › " + readable
    }
}
