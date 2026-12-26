import Foundation
import ConfigurationYAML
import Yams

/// Human-writable keyboard chords for macro packs: modifiers joined with "+"
/// to one key name, for example "cmd+shift+k" or "⌘⇧K". Key codes are the US
/// layout's virtual key codes, matching what the shortcut recorder captures.
enum KeyChord {
    struct Key: Equatable {
        let code: UInt16
        /// The label the shortcut recorder would produce for the same key.
        let label: String
        /// The spelling used when a pack is exported.
        let name: String
    }

    static let modifierAliases: [String: UInt64] = [
        "cmd": 1 << 20, "command": 1 << 20, "⌘": 1 << 20,
        "shift": 1 << 17, "⇧": 1 << 17,
        "opt": 1 << 19, "option": 1 << 19, "alt": 1 << 19, "⌥": 1 << 19,
        "ctrl": 1 << 18, "control": 1 << 18, "⌃": 1 << 18
    ]

    /// Canonical key names in the order used for export, plus aliases.
    static let keys: [Key] = {
        var result: [Key] = []
        let letters: [(Character, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
            ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("i", 34), ("p", 35),
            ("l", 37), ("j", 38), ("k", 40), ("n", 45), ("m", 46)]
        for (letter, code) in letters { result.append(Key(code: code, label: String(letter).uppercased(), name: String(letter))) }
        let digits: [(Character, UInt16)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29)]
        for (digit, code) in digits { result.append(Key(code: code, label: String(digit), name: String(digit))) }
        let functionCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (index, code) in functionCodes.enumerated() { result.append(Key(code: code, label: "F\(index + 1)", name: "f\(index + 1)")) }
        result += [
            Key(code: 36, label: "Return", name: "return"), Key(code: 76, label: "Enter", name: "enter"),
            Key(code: 48, label: "Tab", name: "tab"), Key(code: 49, label: "Space", name: "space"),
            Key(code: 53, label: "Escape", name: "esc"), Key(code: 51, label: "Delete", name: "delete"),
            Key(code: 117, label: "Forward Delete", name: "forwarddelete"),
            Key(code: 123, label: "←", name: "left"), Key(code: 124, label: "→", name: "right"),
            Key(code: 126, label: "↑", name: "up"), Key(code: 125, label: "↓", name: "down"),
            Key(code: 115, label: "Home", name: "home"), Key(code: 119, label: "End", name: "end"),
            Key(code: 116, label: "Page Up", name: "pageup"), Key(code: 121, label: "Page Down", name: "pagedown"),
            Key(code: 43, label: ",", name: ","), Key(code: 47, label: ".", name: "."), Key(code: 44, label: "/", name: "/"),
            Key(code: 41, label: ";", name: ";"), Key(code: 39, label: "'", name: "'"), Key(code: 33, label: "[", name: "["),
            Key(code: 30, label: "]", name: "]"), Key(code: 42, label: "\\", name: "\\"), Key(code: 27, label: "-", name: "-"),
            Key(code: 24, label: "=", name: "="), Key(code: 50, label: "`", name: "`")
        ]
        return result
    }()

    static let keyAliases: [String: Key] = {
        var table: [String: Key] = [:]
        for key in keys { table[key.name] = key }
        func alias(_ names: [String], _ name: String) { for value in names { table[value] = table[name] } }
        alias(["escape"], "esc"); alias(["backspace"], "delete"); alias(["fwddelete", "del"], "forwarddelete")
        alias(["spacebar"], "space"); alias(["comma"], ","); alias(["period", "dot"], "."); alias(["slash"], "/")
        alias(["semicolon"], ";"); alias(["quote", "apostrophe"], "'"); alias(["backslash"], "\\")
        alias(["minus", "hyphen"], "-"); alias(["equals", "equal", "plus"], "="); alias(["backtick", "grave"], "`")
        alias(["leftbracket"], "["); alias(["rightbracket"], "]")
        alias(["arrowleft", "leftarrow", "←"], "left"); alias(["arrowright", "rightarrow", "→"], "right")
        alias(["arrowup", "uparrow", "↑"], "up"); alias(["arrowdown", "downarrow", "↓"], "down")
        alias(["pgup"], "pageup"); alias(["pgdn", "pgdown"], "pagedown")
        return table
    }()

    /// Symbols that need Shift on the US layout, for a useful error.
    private static let shiftedSymbols: [String: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-",
        "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`"
    ]

    static func parse(_ text: String) -> RecordedShortcut? { try? parseStrictly(text) }

    /// A chord with a specific reason when it is malformed.
    static func parseStrictly(_ text: String) throws -> RecordedShortcut {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MacroPackError("the chord is empty") }
        var tokens = trimmed.split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        if trimmed.hasSuffix("++") { throw MacroPackError("“\(trimmed)” is ambiguous; write the + key as shift+=") }
        if tokens.contains("") { throw MacroPackError("“\(trimmed)” has an empty part; join modifiers and one key with “+”, such as cmd+shift+k") }
        // Glued symbol modifiers ("⌘⇧K") count as separate parts.
        if tokens.count == 1 {
            var glued: [String] = []
            var rest = Substring(tokens[0])
            while let first = rest.first, ["⌘", "⇧", "⌥", "⌃"].contains(String(first)), rest.count > 1 {
                glued.append(String(first)); rest = rest.dropFirst()
            }
            tokens = glued + [String(rest)]
        }
        var modifiers: UInt64 = 0
        for token in tokens.dropLast() {
            guard let flag = modifierAliases[token] else {
                throw MacroPackError(keyAliases[token] != nil
                    ? "“\(trimmed)” names the key “\(token)” before its modifiers; put the key last"
                    : "unknown modifier “\(token)” in “\(trimmed)”; use cmd, shift, opt or ctrl")
            }
            guard modifiers & flag == 0 else { throw MacroPackError("“\(trimmed)” repeats the modifier “\(token)”") }
            modifiers |= flag
        }
        let last = tokens[tokens.count - 1]
        guard modifierAliases[last] == nil else { throw MacroPackError("“\(trimmed)” has no key after its modifiers") }
        guard let key = keyAliases[last] else {
            var message = "unknown key “\(last)” in “\(trimmed)”"
            if let base = shiftedSymbols[last] { message += "; write it as shift+\(base)" }
            else if last.contains(where: { $0 == " " || $0 == "," }) { message += "; press several keys with a list, such as steps: [g, i]" }
            throw MacroPackError(message)
        }
        return RecordedShortcut(keyCode: key.code, modifiers: modifiers, keyLabel: key.label)
    }

    /// The canonical pack spelling of a recorded shortcut, or nil for keys
    /// outside the pack vocabulary.
    static func format(_ shortcut: RecordedShortcut) -> String? {
        guard shortcut.isPhysicalShortcut, let key = keys.first(where: { $0.code == shortcut.keyCode }) else { return nil }
        let names: [(UInt64, String)] = [(1 << 18, "ctrl"), (1 << 19, "opt"), (1 << 17, "shift"), (1 << 20, "cmd")]
        return (names.compactMap { shortcut.modifiers & $0.0 != 0 ? $0.1 : nil } + [key.name]).joined(separator: "+")
    }
}

struct MacroPackError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A YAML file of macros for one app or website. See docs/macro-packs.md.
struct MacroPack: Equatable {
    static let format = "rota-macro-pack/1"
    static let maximumMacros = 500

    struct Macro: Equatable {
        var name: String
        /// Keystroke chords and typed-text steps; open-app steps have no pack spelling.
        var steps: [MacroStep]
        var delay: Int? = nil
    }

    var name: String
    var appBundleID: String? = nil
    var appName: String? = nil
    var website: String? = nil
    var notes: String? = nil
    var macros: [Macro]

    init(name: String, appBundleID: String? = nil, appName: String? = nil, website: String? = nil, notes: String? = nil, macros: [Macro]) {
        self.name = name; self.appBundleID = appBundleID; self.appName = appName
        self.website = website; self.notes = notes; self.macros = macros
    }

    var scope: MacroScope? {
        if let appBundleID { return .app(bundleID: appBundleID, name: appName ?? name) }
        if let website, let url = NamedHotkey.websiteURL(website) { return .website(url) }
        return nil
    }

    // MARK: Parsing

    static func parse(contentsOf url: URL) throws -> MacroPack {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw MacroPackError("Could not read “\(url.lastPathComponent)” as UTF-8 text.")
        }
        return try parse(text)
    }

    /// Checks the whole file and reports every problem (up to `PackProblem.maximumShown`)
    /// with its line, so a hand-written pack can be fixed in one pass.
    static func parse(_ yaml: String) throws -> MacroPack {
        let root = try PackNode.document(yaml)
        guard case .mapping(let pairs) = root.content else { throw MacroPackError("A macro pack is a YAML mapping with a name and macros.") }
        if let declared = root["format"], declared.text != format {
            throw PackProblem(declared.line, "Unsupported format. This version of Rota reads format: \(format)").error
        }
        var problems: [PackProblem] = []
        func check(_ work: () throws -> Void) rethrows {
            do { try work() } catch let problem as PackProblem { problems.append(problem) }
        }
        problems += unknownKeys(pairs, allowed: ["format", "name", "app", "appName", "website", "notes", "macros"], at: "the pack")
        var pack = MacroPack(name: "", macros: [])
        try check {
            guard let node = root["name"] else { throw PackProblem(nil, "The pack needs a name.") }
            guard let name = node.trimmed, isLabel(name, maximum: 120) else { throw PackProblem(node.line, "The pack name must be 1–120 characters.") }
            pack.name = name
        }
        try check {
            guard let node = root["app"] else { return }
            guard let bundleID = node.trimmed, MacroStep.app(bundleID: bundleID, name: "App").isValid else {
                throw PackProblem(node.line, "app must be an application bundle ID such as com.tinyspeck.slackmacgap.")
            }
            pack.appBundleID = bundleID
        }
        try check {
            guard let node = root["website"] else { return }
            guard root["app"] == nil else { throw PackProblem(node.line, "A pack is scoped to an app or a website, not both.") }
            guard let text = node.trimmed, text.count <= 512, NamedHotkey.websiteURL(text) != nil else {
                throw PackProblem(node.line, "website must be an http(s) URL with a host, such as https://mail.google.com.")
            }
            pack.website = text
        }
        try check {
            guard let node = root["appName"] else { return }
            guard root["app"] != nil else { throw PackProblem(node.line, "appName only applies with app.") }
            guard let text = node.trimmed, isLabel(text, maximum: 128) else { throw PackProblem(node.line, "appName must be 1–128 characters.") }
            pack.appName = text
        }
        try check {
            guard let node = root["notes"] else { return }
            guard let text = node.trimmed, text.count <= 2000 else { throw PackProblem(node.line, "notes must be text of at most 2000 characters.") }
            pack.notes = text.isEmpty ? nil : text
        }
        try check {
            let entries = try macroEntries(root["macros"])
            guard entries.count <= maximumMacros else { throw PackProblem(root["macros"]?.line, "A pack holds at most \(maximumMacros) macros.") }
            var lines: [String: Int] = [:]
            for (index, entry) in entries.enumerated() {
                try check {
                    let macro = try parseMacro(entry, index: index)
                    let id = macroID(pack: pack.name, macro: macro.name)
                    if let line = lines[id] {
                        throw PackProblem(entry.line, "Macro \(index + 1) “\(macro.name)” repeats another macro's name (line \(line)); names must be unique within a pack.")
                    }
                    lines[id] = entry.line
                    pack.macros.append(macro)
                }
            }
        }
        guard problems.isEmpty else { throw MacroPackError(PackProblem.summary(problems)) }
        return pack
    }

    /// One macro before validation, from either spelling of `macros`.
    private struct Entry { let line: Int; let name: PackNode?; let body: PackNode; let named: Bool }

    /// `macros` is a list of `{name, keys | steps, delay}`, or the short form:
    /// a mapping of each macro's name to its chord, steps or `{steps, delay}`.
    private static func macroEntries(_ node: PackNode?) throws -> [Entry] {
        switch node?.content {
        case .list(let items)? where !items.isEmpty:
            return items.map { Entry(line: $0.line, name: $0["name"], body: $0, named: false) }
        case .mapping(let pairs)? where !pairs.isEmpty:
            return pairs.map { Entry(line: $0.key.line, name: $0.key, body: $0.value, named: true) }
        default: throw PackProblem(node?.line, "macros must list at least one macro, such as “New tab: cmd+t”.")
        }
    }

    private static func parseMacro(_ entry: Entry, index: Int) throws -> Macro {
        let position = "Macro \(index + 1)"
        if !entry.named, case .mapping = entry.body.content {} else if !entry.named {
            throw PackProblem(entry.line, "\(position) must be a mapping with name and keys or steps.")
        }
        guard let name = entry.name?.trimmed, !name.isEmpty else { throw PackProblem(entry.line, "\(position) needs a name.") }
        let label = "\(position) “\(name)”"
        guard isLabel(name, maximum: 120) else { throw PackProblem(entry.name?.line, "\(label): the name must be at most 120 characters.") }
        let keys: PackNode?, steps: PackNode?
        switch entry.body.content {
        case .mapping(let pairs):
            if let unknown = unknownKeys(pairs, allowed: entry.named ? ["keys", "steps", "delay"] : ["name", "keys", "steps", "delay"], at: label).first { throw unknown }
            (keys, steps) = (entry.body["keys"], entry.body["steps"])
        case .list: (keys, steps) = (nil, entry.body)
        case .scalar: (keys, steps) = (entry.body, nil)
        case .blank: (keys, steps) = (nil, nil)
        }
        func chord(_ text: String, line: Int, step: Int? = nil) throws -> MacroStep {
            do { return .key(try KeyChord.parseStrictly(text)) }
            catch { throw PackProblem(line, "\(label)\(step.map { " step \($0)" } ?? ""): \(error.localizedDescription)") }
        }
        var parsed: [MacroStep] = []
        switch (keys, steps) {
        case (nil, nil): throw PackProblem(entry.line, "\(label) needs keys (one chord) or steps (a list of chords and typed text).")
        case (.some(let keys), .some): throw PackProblem(keys.line, "\(label) has both keys and steps; use one.")
        case (.some(let keys), nil):
            guard let text = keys.text else { throw PackProblem(keys.line, "\(label): keys must be one chord such as cmd+k; use steps for a list.") }
            parsed = [try chord(text, line: keys.line)]
        case (nil, .some(let steps)):
            guard case .list(let list) = steps.content, !list.isEmpty else { throw PackProblem(steps.line, "\(label): steps must be a list of chords and typed text, such as [cmd+n, {type: hello}].") }
            guard list.count <= 32 else { throw PackProblem(steps.line, "\(label) has \(list.count) steps; the limit is 32.") }
            for (offset, step) in list.enumerated() {
                if let text = step.text { parsed.append(try chord(text, line: step.line, step: offset + 1)); continue }
                guard case .mapping(let pairs) = step.content else {
                    throw PackProblem(step.line, "\(label) step \(offset + 1) must be a chord such as cmd+k or typed text such as {type: claude}.")
                }
                if let unknown = unknownKeys(pairs, allowed: ["type"], at: "\(label) step \(offset + 1)").first { throw unknown }
                guard let typed = step["type"]?.text, MacroStep.isValidText(typed) else {
                    throw PackProblem(step.line, "\(label) step \(offset + 1): type must be 1–\(MacroStep.maximumTextLength) characters of text to type, with no control characters other than newlines (sent as Return).")
                }
                parsed.append(.text(typed))
            }
        }
        var delay: Int?
        if let node = entry.body["delay"] {
            guard let number = node.text.flatMap(Double.init), number.rounded() == number, (0...2000).contains(number) else {
                throw PackProblem(node.line, "\(label): delay must be a whole number of milliseconds from 0 to 2000.")
            }
            delay = Int(number)
        }
        return Macro(name: name, steps: parsed, delay: delay)
    }

    private static func isLabel(_ text: String, maximum: Int) -> Bool {
        !text.isEmpty && text.count <= maximum && !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func unknownKeys(_ pairs: [PackNode.Pair], allowed: [String], at position: String) -> [PackProblem] {
        pairs.compactMap { pair in
            let key = pair.key.text ?? ""
            guard !allowed.contains(key) else { return nil }
            let lowered = key.lowercased()
            let close = lowered.isEmpty ? nil : allowed.first { $0.lowercased() == lowered }
                ?? allowed.first { $0.lowercased().hasPrefix(lowered) || lowered.hasPrefix($0.lowercased()) }
            let hint = close.map { "Did you mean “\($0)”?" } ?? "Allowed: \(allowed.joined(separator: ", "))."
            return PackProblem(pair.key.line, "Unknown key “\(key)” in \(position). \(hint)")
        }
    }

    // MARK: Identity

    /// Lowercase ASCII letters and digits separated by single dashes.
    static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var result = ""
        var pendingDash = false
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                if pendingDash, !result.isEmpty { result.append("-") }
                pendingDash = false
                result.unicodeScalars.append(scalar)
            } else { pendingDash = true }
        }
        return result.isEmpty ? "macro" : result
    }

    /// Deterministic, so re-importing a pack updates its macros in place.
    static func macroID(pack: String, macro: String) -> String {
        "pack:" + identifier(pack, maximum: 40) + ":" + identifier(macro, maximum: 80)
    }

    /// The slug, plus a stable hash when the slug alone would lose letters
    /// (non-Latin names) or be cut short, so different names stay different.
    private static func identifier(_ text: String, maximum: Int) -> String {
        let base = slug(text)
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let losesLetters = folded.unicodeScalars.contains { !$0.isASCII && CharacterSet.alphanumerics.contains($0) }
        guard losesLetters || base.count > maximum else { return base }
        let hash = text.lowercased().precomposedStringWithCanonicalMapping.utf8
            .reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } // FNV-1a
        return base.prefix(maximum - 9) + "-" + String(format: "%08x", hash)
    }

    func namedHotkeys() -> [NamedHotkey] {
        macros.map { macro in
            // The legacy first-step field is the first chord; a macro that only
            // types text records Return there, as the saved-action editor does.
            let first = macro.steps.compactMap(\.shortcut).first ?? RecordedShortcut(keyCode: 36, modifiers: 0, keyLabel: "Return")
            var entry = NamedHotkey(id: Self.macroID(pack: name, macro: macro.name), name: macro.name, shortcut: first)
            // Always a sequence: single-chord macros from different packs may
            // share a chord, which the legacy first-step uniqueness rule forbids.
            entry.sequence = macro.steps
            entry.stepDelayMilliseconds = macro.delay
            entry.packName = name
            entry.appBundleID = appBundleID
            entry.appName = appBundleID == nil ? nil : appName ?? name
            entry.website = website
            return entry
        }
    }

    // MARK: Export

    /// A pack rebuilt from saved macros, for export. Every macro must consist of
    /// keystrokes in the pack vocabulary or typed text; open-app steps have no
    /// pack spelling.
    init(name: String, exporting entries: [NamedHotkey]) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { throw MacroPackError("A pack needs a name of at most 120 characters.") }
        guard !entries.isEmpty, entries.count <= Self.maximumMacros else { throw MacroPackError("A pack holds 1–\(Self.maximumMacros) macros.") }
        var macros: [Macro] = []
        for entry in entries {
            var steps: [MacroStep] = []
            for step in entry.resolvedSequence {
                switch step.kind {
                case .openApp: throw MacroPackError("“\(entry.name)” opens an app; packs hold keystroke and typed-text macros only.")
                case .text:
                    guard let text = step.text, MacroStep.isValidText(text) else { throw MacroPackError("“\(entry.name)” has an invalid typed-text step.") }
                    steps.append(.text(text))
                case .keystroke:
                    guard let shortcut = step.shortcut, KeyChord.format(shortcut) != nil else {
                        throw MacroPackError("“\(entry.name)” uses a key (\(step.shortcut?.readableCombination ?? step.title)) that has no pack spelling.")
                    }
                    steps.append(.key(shortcut))
                }
            }
            macros.append(Macro(name: entry.name, steps: steps, delay: entry.stepDelayMilliseconds))
        }
        if let first = entries.first, let other = entries.first(where: { $0.appBundleID != first.appBundleID || $0.website != first.website }) {
            throw MacroPackError("“\(first.name)” and “\(other.name)” belong to different apps or websites; a pack holds one.")
        }
        guard Set(macros.map { Self.macroID(pack: trimmed, macro: $0.name) }).count == macros.count else {
            throw MacroPackError("Two macros would share a name in the pack; rename one first.")
        }
        self.name = trimmed
        self.macros = macros
        let scoped = entries.first
        appBundleID = scoped?.appBundleID
        appName = scoped?.appBundleID == nil ? nil : scoped?.appName
        website = scoped?.appBundleID == nil ? scoped?.website : nil
    }

    private struct File: Encodable {
        /// A chord spelled as a string, or typed text as a `{type: …}` mapping.
        enum Step: Encodable {
            case chord(String), text(String)
            func encode(to encoder: Encoder) throws {
                switch self {
                case .chord(let chord): var box = encoder.singleValueContainer(); try box.encode(chord)
                case .text(let text): var box = encoder.container(keyedBy: Key.self); try box.encode(text, forKey: .type)
                }
            }
            private enum Key: String, CodingKey { case type }
        }
        struct Entry: Encodable { var name: String; var keys: String?; var steps: [Step]?; var delay: Int? }
        var format = MacroPack.format
        var name: String
        var app: String?
        var appName: String?
        var website: String?
        var notes: String?
        var macros: [Entry]
    }

    func yaml() throws -> String {
        let entries = try macros.map { macro -> File.Entry in
            let steps = try macro.steps.map { step -> File.Step in
                if step.kind == .text, let text = step.text { return .text(text) }
                guard let shortcut = step.shortcut, let chord = KeyChord.format(shortcut) else { throw MacroPackError("“\(macro.name)” uses a key with no pack spelling.") }
                return .chord(chord)
            }
            if steps.count == 1, case .chord(let chord) = steps[0] {
                return File.Entry(name: macro.name, keys: chord, steps: nil, delay: macro.delay)
            }
            return File.Entry(name: macro.name, keys: nil, steps: steps, delay: macro.delay)
        }
        let file = File(name: name, app: appBundleID, appName: appName, website: website, notes: notes, macros: entries)
        let body = try ConfigurationYAML.encode(file)
        let round = try Self.parse(body)
        guard round.macros == macros else { throw MacroPackError("The exported pack did not round-trip.") }
        return "# Rota macro pack · import from Settings → Actions → Add action → Import macro pack…\n" + body
    }

    // MARK: Built-in packs

    struct BuiltIn: Identifiable, Equatable {
        let name: String
        let url: URL
        var id: String { url.path }
    }

    static func builtInPackDirectory(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent("MacroPacks", isDirectory: true)
    }

    /// Packs shipped in Contents/Resources/MacroPacks, by display name. Files
    /// that fail to parse are skipped so one bad pack never hides the rest.
    static func builtInPacks(directory: URL? = builtInPackDirectory()) -> [BuiltIn] {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { ["yaml", "yml"].contains($0.pathExtension.lowercased()) }
            .compactMap { url in (try? parse(contentsOf: url)).map { BuiltIn(name: $0.name, url: url) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct MacroPackImportResult: Equatable {
    let pack: MacroPack
    /// Library ids of the pack's macros, in pack order.
    var macroIDs: [String] = []
    var added = 0
    var updated = 0
    var unchanged = 0
    /// Macros from an earlier version of the pack that this one no longer
    /// lists. They stay, because a hotkey or tile may still use them.
    var kept: [String] = []

    var message: String {
        guard added + updated > 0 else { return "\(pack.name) is already up to date" }
        let counts = [(added, "new"), (updated, "updated"), (unchanged, "unchanged")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return "Imported \(pack.name): " + counts.joined(separator: ", ")
    }
}

extension Array where Element == NamedHotkey {
    /// Merge a pack into the macro library. A macro already imported from the
    /// pack is replaced in place, keeping its id and assigned global hotkey;
    /// new macros are appended.
    func importing(_ pack: MacroPack) throws -> (macros: [NamedHotkey], result: MacroPackImportResult) {
        var library = self
        var result = MacroPackImportResult(pack: pack)
        let incoming = pack.namedHotkeys()
        let packIDs = Set(incoming.map(\.id))
        for var macro in incoming {
            // Ids for some names changed, so fall back to pack and macro name.
            if let index = library.firstIndex(where: { $0.id == macro.id }) ?? library.firstIndex(where: {
                $0.id.hasPrefix("pack:") && !packIDs.contains($0.id) && $0.packName == pack.name && $0.name == macro.name
            }) {
                macro.id = library[index].id
                macro.activationShortcut = library[index].activationShortcut
                if library[index] == macro { result.unchanged += 1 } else { result.updated += 1 }
                library[index] = macro
            } else {
                library.append(macro)
                result.added += 1
            }
            result.macroIDs.append(macro.id)
        }
        result.kept = library.filter { $0.packName == pack.name && !result.macroIDs.contains($0.id) }.map(\.name)
        guard library.count <= 500 else {
            throw MacroPackError("Importing \(pack.name) would exceed the limit of 500 macros. Remove some macros first.")
        }
        guard library.isValidDictionary else {
            throw MacroPackError(isValidDictionary ? "Importing \(pack.name) would leave the macro library invalid."
                : "Your saved macros contain an invalid or repeated entry. Fix it in Actions, then import \(pack.name) again.")
        }
        return (library, result)
    }
}

/// A mistake in a pack file and the line it is on, when it has one.
private struct PackProblem: Error {
    static let maximumShown = 6
    let line: Int?
    let message: String
    init(_ line: Int?, _ message: String) { self.line = line; self.message = message }

    var text: String { line.map { "Line \($0): \(message)" } ?? message }
    var error: MacroPackError { MacroPackError(text) }

    static func summary(_ problems: [PackProblem]) -> String {
        let sorted = problems.enumerated().sorted { ($0.element.line ?? 0, $0.offset) < ($1.element.line ?? 0, $1.offset) }.map(\.element.text)
        let hidden = sorted.count - maximumShown
        return (sorted.prefix(maximumShown) + (hidden > 0 ? ["…and \(hidden) more."] : [])).joined(separator: "\n")
    }
}

/// Data-only view of the YAML document that remembers line numbers. Scalars
/// keep the text as written, so `type: 007` types 007 and a macro can be named 1.
private struct PackNode {
    typealias Pair = (key: PackNode, value: PackNode)
    indirect enum Content { case mapping([Pair]), list([PackNode]), scalar(String), blank }
    let line: Int
    let content: Content

    /// The value for a key; a key left blank counts as missing.
    subscript(key: String) -> PackNode? {
        guard case .mapping(let pairs) = content, let node = pairs.first(where: { $0.key.text == key })?.value else { return nil }
        if case .blank = node.content { return nil }
        return node
    }
    var text: String? {
        if case .scalar(let text) = content { return text }
        return nil
    }
    var trimmed: String? { text?.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func document(_ yaml: String) throws -> PackNode {
        guard yaml.utf8.count <= 1_048_576 else { throw MacroPackError("The pack is larger than 1 MB.") }
        if let line = YAMLAnchors.firstLine(in: yaml) { throw PackProblem(line, "YAML anchors and aliases are not supported.").error }
        do {
            // Nodes hold their anchors weakly, so the parser must outlive the walk
            // for anchors (and the aliases that expand them) to be refused.
            let parser = try Parser(yaml: yaml)
            return try withExtendedLifetime(parser) {
                guard let root = try parser.singleRoot() else { throw MacroPackError("The file is empty.") }
                return try PackNode(root, line: 1)
            }
        }
        catch let error as YamlError { throw syntaxProblem(error).error }
        catch let problem as PackProblem { throw problem.error }
    }

    private init(_ node: Node, line fallback: Int) throws {
        line = node.mark?.line ?? fallback
        guard node.anchor == nil else { throw PackProblem(line, "YAML anchors and aliases are not supported.") }
        switch node {
        case .mapping(let mapping):
            var pairs: [Pair] = []
            for (key, value) in mapping { pairs.append((try PackNode(key, line: line), try PackNode(value, line: line))) }
            content = .mapping(pairs)
        case .sequence(let sequence): content = .list(try sequence.map { [line] in try PackNode($0, line: line) })
        case .scalar(let scalar): content = scalar.string.isEmpty && scalar.style == .plain ? .blank : .scalar(scalar.string)
        case .alias: throw PackProblem(line, "YAML anchors and aliases are not supported.")
        }
    }

    private static func syntaxProblem(_ error: YamlError) -> PackProblem {
        switch error {
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _), .composer(_, let problem, let mark, _):
            let hint: String
            if problem.contains("mapping values are not allowed") { hint = " Put quotes around text that contains “: ”, and check the indentation." }
            else if problem.contains("cannot start any token") || problem.contains("tab character") { hint = " Indent with spaces, not tabs, and put quotes around text that starts with a symbol." }
            else if problem.contains("did not find expected") { hint = " Check the indentation, brackets and quotes here and on the line above." }
            else { hint = "" }
            return PackProblem(mark.line, "This isn’t valid YAML: \(problem).\(hint)")
        case .duplicatedKeysInMapping(let duplicates, let context):
            return PackProblem(context.mark.line, "This isn’t valid YAML: “\(duplicates.joined(separator: "”, “"))” appears more than once.")
        default: return PackProblem(nil, "This isn’t valid YAML: \(error)")
        }
    }
}
