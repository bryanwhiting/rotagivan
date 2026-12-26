import Foundation

/// Shared by the stdio helper and the app. The helper speaks MCP (JSON-RPC 2.0,
/// newline-delimited) to an agent and forwards only `tools/call` to the running
/// app over a same-user Unix socket. Nothing here touches settings directly.
enum MCPBridgeEndpoint {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Rota/MCP", isDirectory: true)
    static var socketURL: URL { directory.appendingPathComponent("bridge.sock") }
    static let enabledKey = "mcp.localAgentsEnabled"
    static let maximumLineBytes = 1_048_576
    static let maximumResponseBytes = 8 * 1_048_576
    static let helperPath = "/Applications/Rota.app/Contents/MacOS/rota-mcp"
    static var claudeCodeCommand: String { "claude mcp add --scope user rota -- " + helperPath }
    static var jsonConfiguration: String {
        "{\n  \"mcpServers\": {\n    \"rota\": {\n      \"command\": \"\(helperPath)\"\n    }\n  }\n}"
    }
    static let unavailableMessage = "Rota is not accepting agent connections. Open Rota, go to General › Agents (MCP), and turn on “Allow local agents (MCP)”."
    static let noAnswerMessage = "Rota did not answer. Make sure the app is running and try again."
}

/// Raw POSIX socket helpers so both processes share one framing and peer check.
enum MCPSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    static func peerIsCurrentUser(_ descriptor: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(descriptor, &uid, &gid) == 0 && uid == getuid()
    }

    static func setTimeout(_ descriptor: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Reads one newline-terminated line. Nil on EOF before a newline, timeout or overflow.
    /// The socket's own timeout restarts with every byte; `within` bounds the whole line.
    static func readLine(_ descriptor: Int32, limit: Int, within seconds: TimeInterval = .infinity) -> Data? {
        let started = ProcessInfo.processInfo.systemUptime
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return nil }
            if let newline = buffer[0..<count].firstIndex(of: 10) {
                result.append(contentsOf: buffer[0..<newline])
                return result.count <= limit ? result : nil
            }
            result.append(contentsOf: buffer[0..<count])
            guard result.count <= limit, ProcessInfo.processInfo.systemUptime - started < seconds else { return nil }
        }
    }

    static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }
}

/// Wire format between helper and app: one request line, one response line.
/// Request `{"tool": name, "arguments": {...}}`; response `{"ok": Bool, "text": String}`.
enum MCPBridgeClient {
    static func call(tool: String, arguments: [String: Any], socketPath: String = MCPBridgeEndpoint.socketURL.path) -> (ok: Bool, text: String) {
        guard let request = try? JSONSerialization.data(withJSONObject: ["tool": tool, "arguments": arguments]),
              request.count <= MCPBridgeEndpoint.maximumLineBytes else { return (false, "The request is too large.") }
        guard var address = MCPSocket.address(socketPath) else { return (false, "The Rota socket path is too long.") }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return (false, "Could not create a local socket.") }
        defer { close(descriptor) }
        MCPSocket.setTimeout(descriptor, seconds: 15)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return (false, MCPBridgeEndpoint.unavailableMessage) }
        guard MCPSocket.peerIsCurrentUser(descriptor) else { return (false, "The Rota socket belongs to another user.") }
        guard MCPSocket.writeAll(descriptor, request + Data([10])),
              let line = MCPSocket.readLine(descriptor, limit: MCPBridgeEndpoint.maximumResponseBytes),
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let ok = object["ok"] as? Bool, let text = object["text"] as? String else {
            return (false, MCPBridgeEndpoint.noAnswerMessage)
        }
        return (ok, text)
    }
}

/// One adjustable setting. The tool schema, `get_settings` and the validation
/// in `update_settings` are all generated from this list.
struct MCPSettingField {
    enum Kind { case bool, number(ClosedRange<Double>), choice([String]) }
    let section: String, name: String, kind: Kind, note: String
    var id: String { section + "." + name }
    init(_ section: String, _ name: String, _ kind: Kind, _ note: String) {
        self.section = section; self.name = name; self.kind = kind; self.note = note
    }
    var schema: [String: Any] {
        switch kind {
        case .bool: return ["type": "boolean", "description": note]
        case .number(let range): return ["type": "number", "minimum": range.lowerBound, "maximum": range.upperBound, "description": note]
        case .choice(let values): return ["type": "string", "enum": values, "description": note]
        }
    }

    static let sections: [(name: String, note: String)] = [
        ("general", "Whether Rota runs and which trackpads it uses."),
        ("hud", "How the HUD looks and responds."),
        ("cursor", "ZSA Navigator cursor speed. macOS controls the pointer on Apple trackpads."),
        ("scroll", "ZSA Navigator scrolling. macOS controls scrolling on Apple trackpads."),
        ("dragging", "ZSA Navigator tap-and-hold dragging."),
        ("gestures", "Tap and swipe recognition, applied to every trackpad. Times are in seconds.")
    ]
    static let all: [Self] = [
        Self("general", "enabled", .bool, "Turn Rota on or off. When off, HUDs, hotkeys and gestures stop; agents can still turn it back on."),
        Self("general", "navigator_enabled", .bool, "Use the ZSA Navigator."),
        Self("general", "apple_trackpad_enabled", .bool, "Use tap and swipe actions on Apple trackpads."),
        Self("general", "share_tap_actions", .bool, "Use the same taps and swipes on every trackpad. Turn off to give Apple trackpads their own."),
        Self("hud", "animations", .bool, "Animate the HUD."),
        Self("hud", "center_cursor_on_app_switch", .bool, "Move the cursor to the middle of an app chosen in the HUD."),
        Self("hud", "swipe_navigation", .choice(["regular", "inverted"]), "Two-finger swipes between HUDs: regular follows the swipe, inverted drags the map."),
        Self("hud", "invert_picker_direction", .bool, "Reverse the direction that selects a tile."),
        Self("hud", "voice_auto_start", .bool, "Start voice when the main HUD opens."),
        Self("hud", "voice_auto_select", .bool, "Run the best voice match without confirming."),
        Self("cursor", "fine_gain", .number(0...3.36), "Speed for slow finger movement. Cannot exceed fast_gain."),
        Self("cursor", "fast_gain", .number(0...3.36), "Speed for fast finger movement."),
        Self("cursor", "transition_speed", .number(100...4000), "Finger speed midway between fine and fast."),
        Self("cursor", "transition_width", .number(0.35...1.25), "How gradually fine becomes fast."),
        Self("cursor", "smoothing", .number(0...100), "Cursor smoothing."),
        Self("cursor", "fine_release", .number(0...0.45), "Glide after a slow movement, in seconds."),
        Self("cursor", "fast_release", .number(0...0.45), "Glide after a fast movement, in seconds."),
        Self("cursor", "release_shape", .number(0...100), "Shape of the glide."),
        Self("scroll", "slow_multiplier", .number(0...6), "Speed for slow scrolling. Cannot exceed fast_multiplier."),
        Self("scroll", "fast_multiplier", .number(0...6), "Speed for fast scrolling."),
        Self("scroll", "transition_speed", .number(100...4000), "Finger speed midway between slow and fast."),
        Self("scroll", "invert_horizontal", .bool, "Reverse horizontal scrolling."),
        Self("scroll", "invert_vertical", .bool, "Reverse vertical scrolling."),
        Self("scroll", "coasting", .bool, "Keep scrolling after the fingers lift."),
        Self("scroll", "coast_decay", .number(0...1), "How long coasting lasts: 0 stops at once, 1 keeps going."),
        Self("dragging", "tap_and_hold", .bool, "Tap, then touch and hold to drag. Needs oneFingerTap set to left click."),
        Self("dragging", "regrip", .bool, "Allow lifting and repositioning the finger while dragging."),
        Self("dragging", "regrip_window", .number(0...2), "Seconds allowed to touch again while dragging."),
        Self("gestures", "tap_actions_enabled", .bool, "Recognize taps and tap + swipes."),
        Self("gestures", "tap_max_duration", .number(0...1), "Longest touch that counts as a tap."),
        Self("gestures", "tap_max_movement", .number(0...160), "Most movement that counts as a tap, in trackpad units."),
        Self("gestures", "keep_cursor_still_for_taps", .bool, "Hold the cursor still while tapping."),
        Self("gestures", "double_tap_interval", .number(0.05...0.6), "Longest wait for the second tap."),
        Self("gestures", "triple_tap_first_interval", .number(0.05...0.6), "Triple tap: longest wait for the second tap."),
        Self("gestures", "triple_tap_second_interval", .number(0.05...0.6), "Triple tap: longest wait for the third tap."),
        Self("gestures", "tap_swipe_window", .number(0.1...0.8), "Tap + swipe: longest wait for the swipe."),
        Self("gestures", "tap_swipe_duration", .number(0.06...0.3), "Tap + swipe: longest swipe."),
        Self("gestures", "tap_swipe_distance", .number(20...240), "Tap + swipe: shortest swipe, in trackpad units."),
        Self("gestures", "double_tap_swipe_window", .number(0.1...0.8), "Double-tap + swipe: longest wait for the swipe."),
        Self("gestures", "double_tap_swipe_distance", .number(20...240), "Double-tap + swipe: shortest swipe, in trackpad units.")
    ]
    static var updateSchema: [String: Any] {
        Dictionary(uniqueKeysWithValues: sections.map { section in
            let fields = all.filter { $0.section == section.name }
            return (section.name, ["type": "object", "description": section.note, "additionalProperties": false,
                                   "properties": Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.schema) })] as [String: Any])
        })
    }
}

/// Static tool catalogue so agents can list tools even while the app is closed.
enum MCPToolCatalog {
    static let maximumBatchEdits = 100
    static let positions = ["left", "right", "top", "bottom", "topLeft", "topRight", "bottomLeft", "bottomRight"]
    static let hudKinds = ["empty", "macActions", "mediaControls", "editingActions", "recentApps", "windowManager",
                           "chromeTabs", "recentAppsAndTabs", "slackChannels"]
    static let gestures: [String] = {
        let directions = ["left", "right", "up", "down", "topLeft", "topRight", "bottomLeft", "bottomRight"]
        return ["oneFingerTap", "twoFingerTap", "oneFingerDoubleTap", "twoFingerDoubleTap", "oneFingerTripleTap", "twoFingerTripleTap"] +
            directions.prefix(4).map { "twoFinger." + $0 } +
            ["single", "double", "oneTapTwo", "twoSingle", "twoDouble"].flatMap { family in directions.map { family + "." + $0 } }
    }()

    private static func object(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
        if !required.isEmpty { schema["required"] = required }
        return schema
    }
    private static func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static func flag(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    private static func choice(_ values: [String], _ description: String) -> [String: Any] {
        ["type": "string", "enum": values, "description": description]
    }
    private static func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        ["name": name, "title": title, "description": description, "inputSchema": object(properties, required: required),
         "annotations": readOnly ? ["readOnlyHint": true] : ["readOnlyHint": false, "destructiveHint": destructive]]
    }

    private static let string: [String: Any] = ["type": "string"]
    private static let hud = text("\"main\", a HUD id, or a HUD name from list_huds.")
    private static let direction = text("A slot from list_huds, e.g. up, topRight, right, bottomRight, down, bottomLeft, left, topLeft. Use a path such as topLeft/up for a tile inside a group.")
    private static let browser = choice(["chrome", "safari", "default"], "Browser for url. Defaults to the system browser.")
    private static let macro = text("A macro id or name from list_macros.")
    private static let keys = text("Modifiers and one key joined with +, e.g. cmd+shift+k, opt+space, f13. Modifiers: cmd, ctrl, opt, shift.")
    private static let slotCount: [String: Any] = ["type": "integer", "minimum": 2, "maximum": 16, "description": "Number of tile slots."]
    private static let confirm = flag("Must be true to delete.")
    private static let replace = flag("Pass true to replace a different action already assigned here.")
    private static let inHUD = text("Limit this to while one HUD is open: \"main\", a HUD id or a HUD name. Omit for everywhere.")
    private static let inApp = text("Limit this to one app by bundle id, e.g. com.google.Chrome. Omit for everywhere.")
    private static let device = choice(["navigator", "apple"], "Needed only while general.share_tap_actions is off and Apple trackpads have their own actions.")
    private static let gesture = choice(gestures, "single.* is tap then swipe, double.* double-tap then swipe, oneTapTwo.* one-finger tap then two-finger swipe, twoSingle.* two-finger tap then swipe, twoDouble.* two-finger double-tap then swipe, twoFinger.* a plain two-finger swipe.")
    /// What a tile, hotkey or gesture does. Exactly one of the first six.
    private static let destination: [String: Any] = [
        "action_id": text("An id from list_actions or list_bookmarks."), "url": text("An http(s) address to open."),
        "app_bundle_id": text("An app to open, e.g. com.apple.Notes."), "macro": text("A saved macro to run, by id or name."),
        "open_hud": text("A HUD to open: \"main\", an id or a name."), "send_keys": text("Keys to send when the user triggers it, e.g. cmd+shift+4."),
        "name": text("Optional label."), "browser": browser]
    private static let destinationHelp = "exactly one of action_id, url, app_bundle_id, macro, open_hud or send_keys"
    private static func withDestination(_ properties: [String: Any]) -> [String: Any] { destination.merging(properties) { _, new in new } }
    private static let steps: [String: Any] = ["type": "array", "minItems": 1, "maxItems": 32,
        "description": "Steps in order. Each step has exactly one of keys, open_app or text.",
        "items": object(["keys": keys, "open_app": text("Bundle id of an app to open."), "app_name": text("Label for open_app."),
                         "text": text("Up to 512 characters to type. Never store passwords or keys here.")])]
    private static let macroFields: [String: Any] = [
        "steps": steps, "step_delay_ms": ["type": "integer", "minimum": 0, "maximum": 2000, "description": "Pause between steps. Default 35."],
        "hotkey": text("Global hotkey that runs the macro, e.g. ctrl+opt+m. An empty string removes it."),
        "app_bundle_id": text("Bring this app to the front before typing. An empty string removes it. Not with website."),
        "app_name": text("Label for app_bundle_id."),
        "website": text("Bring this http(s) site to the front before typing. An empty string removes it. Not with app_bundle_id.")]

    private static let readTools: [[String: Any]] = [
        tool("get_settings_summary", "Settings summary", "Counts of bookmarks, HUDs, macros, actions and voice keywords. Never includes credentials.", readOnly: true),
        tool("list_bookmarks", "List website bookmarks", "Website bookmarks with their URL, browser and action_id (usable with set_hud_tile).", readOnly: true),
        tool("list_actions", "List actions", "Actions from the Actions list: id, name, group, detail and voice keyword sets. Filter with a case-insensitive query or exact group.",
             ["query": string, "group": string, "limit": ["type": "integer", "minimum": 1, "maximum": 500], "offset": ["type": "integer", "minimum": 0]], readOnly: true),
        tool("list_huds", "List HUDs", "The main HUD and each HUD layer: id, name, map position, slot directions and tiles, including tiles inside groups.", readOnly: true),
        tool("list_macros", "List macros", "Saved macros: id, name, steps, delay, scope and activation hotkey.", readOnly: true),
        tool("list_hotkeys", "List hotkeys", "Every keyboard hotkey Rota listens for: global ones, and ones that work while a HUD is open.", readOnly: true),
        tool("list_gestures", "List taps and swipes", "What each tap and swipe does by default, in specific apps, and while a HUD is open.", readOnly: true),
        tool("get_settings", "Read settings", "Current general, HUD, cursor, scroll, dragging and gesture settings, in the same shape update_settings accepts.",
             ["section": choice(MCPSettingField.sections.map(\.name), "Return only this section.")], readOnly: true),
        tool("list_profiles", "List profiles", "Settings profiles and which one is active. All other tools read and edit the active profile.", readOnly: true)
    ]

    /// Edits to the active profile. Only these can go in a batch.
    private static let editTools: [[String: Any]] = [
        tool("add_bookmarks", "Add website bookmarks", "Add up to 200 http(s) website bookmarks. Missing schemes default to https. Duplicates and invalid URLs are reported, not added.",
             ["bookmarks": ["type": "array", "maxItems": 200, "items": object(["url": string, "name": string, "browser": browser], required: ["url"])]], required: ["bookmarks"]),
        tool("remove_bookmark", "Remove a website bookmark", "Remove the bookmark with this URL (as shown by list_bookmarks).", ["url": string], required: ["url"], destructive: true),
        tool("set_action_keywords", "Set voice keywords", "Replace the voice keyword sets for an action id. Each set is a list of alternative phrases (max 20 sets, 12 phrases each, 120 characters per phrase). An empty list clears them.",
             ["action_id": string, "keyword_sets": ["type": "array", "maxItems": 20, "items": ["type": "array", "maxItems": 12, "items": string]]], required: ["action_id", "keyword_sets"]),
        tool("set_hud_tile", "Set a HUD tile", "Put something in a HUD slot: " + destinationHelp + ", or group to make an empty group (or rename the group already there). Replaces an existing tile and keeps its hotkey; replacing a group with something else needs replace_group=true.",
             withDestination(["hud": hud, "direction": direction, "group": text("Name of a group to create or rename in this slot."),
                              "replace_group": flag("Pass true to replace a group and lose its tiles.")]), required: ["hud", "direction"], destructive: true),
        tool("clear_hud_tile", "Clear a HUD tile", "Empty one HUD slot. Group tiles need remove_group=true because their nested tiles are removed too.",
             ["hud": hud, "direction": direction, "remove_group": flag("Pass true to remove a group and its tiles.")], required: ["hud", "direction"], destructive: true),
        tool("move_hud_tile", "Move a HUD tile", "Move a tile to another slot of the same HUD or group. If the slot is taken, the two tiles swap.",
             ["hud": hud, "from": direction, "to": direction], required: ["hud", "from", "to"]),
        tool("create_hud", "Create a HUD", "Add a HUD next to the main HUD, up to 8. Start empty, from editable tiles (macActions, mediaControls, editingActions), or as a generated list (the rest).",
             ["name": text("A unique name, up to 128 characters."), "position": choice(positions, "Place around the main HUD. Defaults to the first free one."),
              "kind": choice(hudKinds, "Starting content. Default empty."), "slot_count": slotCount], required: ["name"]),
        tool("update_hud", "Change a HUD", "Rename, move or resize a HUD, or choose the Macs it shows on. The main HUD can only be resized.",
             ["hud": hud, "name": text("New unique name."), "position": choice(positions, "New place around the main HUD."),
              "swap": flag("Pass true to trade places with the HUD already at that position."), "slot_count": slotCount,
              "computers": ["type": "array", "maxItems": 20, "items": string, "description": "Show only on Macs with these computer names. An empty list means every Mac."]], required: ["hud"]),
        tool("delete_hud", "Delete a HUD", "Delete a HUD and all its tiles. Reports hotkeys, gestures and tiles that pointed to it. Needs confirm=true.",
             ["hud": hud, "confirm": confirm], required: ["hud", "confirm"], destructive: true),
        tool("create_macro", "Create a macro", "Save a macro of keystrokes, app launches and typed text. It runs only when the user triggers it; this tool never runs it.",
             macroFields.merging(["name": text("A unique name, up to 120 characters.")]) { _, new in new }, required: ["name", "steps"]),
        tool("update_macro", "Change a macro", "Change only the fields given. steps replaces the whole list.",
             macroFields.merging(["macro": macro, "name": text("New unique name.")]) { _, new in new }, required: ["macro"], destructive: true),
        tool("delete_macro", "Delete a macro", "Delete a macro. Reports hotkeys, gestures and tiles that ran it. Needs confirm=true.",
             ["macro": macro, "confirm": confirm], required: ["macro", "confirm"], destructive: true),
        tool("set_hotkey", "Set a hotkey", "Make a keyboard hotkey do something: " + destinationHelp + ". Global letter and number keys need a modifier.",
             withDestination(["keys": keys, "in_hud": inHUD, "replace": replace]), required: ["keys"], destructive: true),
        tool("remove_hotkey", "Remove a hotkey", "Stop a hotkey from doing anything. What it ran stays saved.", ["keys": keys, "in_hud": inHUD], required: ["keys"], destructive: true),
        tool("set_gesture", "Set a tap or swipe", "Make a tap or swipe do something: " + destinationHelp + ", or do_nothing with in_app to switch it off in one app. Clicks are in list_actions under “Pointer & keys”.",
             withDestination(["gesture": gesture, "in_app": inApp, "in_hud": inHUD, "device": device, "replace": replace,
                              "do_nothing": flag("With in_app: switch this gesture off in that app.")]), required: ["gesture"], destructive: true),
        tool("clear_gesture", "Clear a tap or swipe", "Remove what a tap or swipe does. With in_app or in_hud, the default action applies there again.",
             ["gesture": gesture, "in_app": inApp, "in_hud": inHUD, "device": device], required: ["gesture"], destructive: true),
        tool("update_settings", "Change settings", "Change only the settings given, grouped by section. Values outside a range are rejected, not clamped.", MCPSettingField.updateSchema)
    ]

    private static let profileTools: [[String: Any]] = [
        tool("create_profile", "Create a profile", "Add a settings profile and switch to it (maximum 20). Later edits go to the new profile.",
             ["name": text("A unique name, up to 80 characters."), "start_from": choice(["current", "defaults"], "Copy the active profile, or start from Rota’s defaults. Default current.")], required: ["name"]),
        tool("switch_profile", "Switch profile", "Make another profile active. Nothing is lost; the previous profile stays saved.",
             ["profile": text("A profile id or name from list_profiles.")], required: ["profile"])
    ]

    private static let fileTools: [[String: Any]] = [
        tool("export_settings", "Export settings", "All settings as one YAML document: every profile, HUD, macro, hotkey and gesture. API keys are never included.", readOnly: true),
        tool("import_settings", "Import settings", "Replace all settings with a YAML document from export_settings, usually after editing it. Lists what changes; use dry_run first. The previous settings can be restored in Settings → Sync & backup. For a few changes, use the other tools or batch_edit.",
             ["yaml": text("The complete document. Anything left out goes back to its default or is removed."), "dry_run": flag("Check the document and list the changes without saving.")], required: ["yaml"], destructive: true),
        tool("sync_status", "Sync status", "Where settings sync, the last result, and any problem that needs attention.", readOnly: true),
        tool("sync_now", "Sync now", "Send and fetch settings now. Returns immediately; read sync_status for the result.")
    ]

    static let batchable: [String] = editTools.compactMap { $0["name"] as? String }
    static let tools: [[String: Any]] = readTools + editTools + profileTools + fileTools + [
        tool("batch_edit", "Edit in one step", "Apply up to \(maximumBatchEdits) edits in order as one change: all of them, or none if any fails, with every failure listed. Later edits can use things created by earlier ones; refer to them by name. Use dry_run first for large or destructive changes.",
             ["edits": ["type": "array", "minItems": 1, "maxItems": maximumBatchEdits, "items": object([
                "tool": choice(batchable, "The editing tool to use."),
                "arguments": ["type": "object", "description": "That tool’s arguments."]], required: ["tool", "arguments"])],
              "dry_run": flag("Check everything and return the results without saving. Ids of new items change on the real run.")],
             required: ["edits"], destructive: true)
    ]
    static let names = Set(tools.compactMap { $0["name"] as? String })
}

/// JSON-RPC state machine for the stdio helper. `forward` performs `tools/call`.
struct MCPStdioServer {
    static let protocolVersion = "2025-06-18"
    static let supportedVersions: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]
    var version = "1.0"
    var forward: (String, [String: Any]) -> (ok: Bool, text: String)

    private func response(_ id: Any?, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
    }
    private func failure(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }
    static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Returns the response line, or nil for notifications and responses.
    func handle(line: Data) -> String? {
        guard line.count <= MCPBridgeEndpoint.maximumLineBytes else { return Self.encode(failure(nil, -32600, "Request exceeds 1 MB.")) }
        guard let parsed = try? JSONSerialization.jsonObject(with: line) else { return Self.encode(failure(nil, -32700, "Parse error")) }
        guard let message = parsed as? [String: Any] else { return Self.encode(failure(nil, -32600, "Batch requests are not supported.")) }
        let id = message["id"]
        guard let method = message["method"] as? String else {
            // A client response (we never send requests) or malformed message.
            return id == nil || message["result"] != nil || message["error"] != nil ? nil : Self.encode(failure(id, -32600, "Invalid request"))
        }
        guard let id, id is String || id is NSNumber else {
            return message.keys.contains("id") ? Self.encode(failure(nil, -32600, "Invalid request id")) : nil
        }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return Self.encode(response(id, result: [
                "protocolVersion": requested.flatMap { Self.supportedVersions.contains($0) ? $0 : nil } ?? Self.protocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "rota", "title": "Rota", "version": version],
                "instructions": "Reads and edits Rota settings on this Mac: HUDs and their tiles, macros, hotkeys, taps and swipes, bookmarks, voice keywords, profiles and cursor, scroll and gesture settings. Read with list_* or get_settings before writing. Use batch_edit to make several changes at once, with dry_run to check them first. For a large rework, edit the YAML from export_settings and send it to import_settings. Changes save and sync like edits made in Settings. No tool runs an action or sends keys."
            ]))
        case "ping":
            return Self.encode(response(id, result: [:]))
        case "tools/list":
            return Self.encode(response(id, result: ["tools": MCPToolCatalog.tools]))
        case "tools/call":
            guard let name = params["name"] as? String, MCPToolCatalog.names.contains(name) else {
                return Self.encode(failure(id, -32602, "Unknown tool"))
            }
            if let arguments = params["arguments"], !(arguments is [String: Any]) {
                return Self.encode(failure(id, -32602, "Tool arguments must be an object."))
            }
            let outcome = forward(name, params["arguments"] as? [String: Any] ?? [:])
            return Self.encode(response(id, result: ["content": [["type": "text", "text": outcome.text]], "isError": !outcome.ok]))
        default:
            return Self.encode(failure(id, -32601, "Method not found: " + method))
        }
    }
}
