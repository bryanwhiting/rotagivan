import Foundation

@main struct MCPTests {
    static func json(_ text: String?) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data((text ?? "").utf8))) as? [String: Any] ?? [:]
    }
    static func line(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    @MainActor static func main() throws {
        FileHandle.standardError.write(Data("p\n".utf8)); try protocolTests()
        FileHandle.standardError.write(Data("t\n".utf8)); try toolTests()
        FileHandle.standardError.write(Data("c\n".utf8)); try customizationTests()
        FileHandle.standardError.write(Data("s\n".utf8)); try settingTests()
        FileHandle.standardError.write(Data("e\n".utf8)); try batchTests()
        FileHandle.standardError.write(Data("b\n".utf8)); try bridgeTests()
        print("MCPTests passed")
    }

    @MainActor static func protocolTests() throws {
        var forwarded: [(String, [String: Any])] = []
        let server = MCPStdioServer(version: "9.9.9") { tool, arguments in
            forwarded.append((tool, arguments))
            return tool == "list_bookmarks" ? (true, "{\"bookmarks\":[]}") : (false, "nope")
        }
        let initialize = json(server.handle(line: line(["jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]])))
        let result = initialize["result"] as! [String: Any]
        precondition(initialize["id"] as? Int == 1 && result["protocolVersion"] as? String == "2025-06-18")
        precondition((result["serverInfo"] as? [String: Any])?["version"] as? String == "9.9.9")
        precondition((result["capabilities"] as? [String: Any])?["tools"] != nil)
        let future = json(server.handle(line: line(["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2099-01-01"]])))
        precondition((future["result"] as? [String: Any])?["protocolVersion"] as? String == MCPStdioServer.protocolVersion && future["id"] as? String == "a")
        precondition(server.handle(line: line(["jsonrpc": "2.0", "method": "notifications/initialized"])) == nil, "Notifications get no reply")
        precondition(server.handle(line: line(["jsonrpc": "2.0", "id": 5, "result": [:]])) == nil, "Client responses get no reply")
        precondition((json(server.handle(line: line(["jsonrpc": "2.0", "id": 2, "method": "ping"])))["result"] as? [String: Any])?.isEmpty == true)

        let list = json(server.handle(line: line(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])))
        let tools = (list["result"] as! [String: Any])["tools"] as! [[String: Any]]
        let names = Set(tools.compactMap { $0["name"] as? String })
        precondition(names == ["get_settings_summary", "list_bookmarks", "add_bookmarks", "remove_bookmark", "list_actions",
                               "set_action_keywords", "list_huds", "set_hud_tile", "clear_hud_tile", "move_hud_tile", "create_hud", "update_hud", "delete_hud",
                               "list_macros", "create_macro", "update_macro", "delete_macro", "list_hotkeys", "set_hotkey", "remove_hotkey",
                               "list_gestures", "set_gesture", "clear_gesture", "get_settings", "update_settings",
                               "list_profiles", "create_profile", "switch_profile", "export_settings", "import_settings", "sync_status", "sync_now", "batch_edit"])
        precondition(tools.allSatisfy { JSONSerialization.isValidJSONObject($0) })
        precondition(tools.allSatisfy { ($0["inputSchema"] as? [String: Any])?["type"] as? String == "object" && $0["description"] is String })
        precondition(!names.contains { $0.contains("run") || $0.contains("send") || $0.contains("press") }, "No tool executes actions")

        let call = json(server.handle(line: line(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "list_bookmarks", "arguments": [:]]])))
        let callResult = call["result"] as! [String: Any]
        precondition(callResult["isError"] as? Bool == false && forwarded.last?.0 == "list_bookmarks")
        precondition(((callResult["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("bookmarks") == true)
        let failing = json(server.handle(line: line(["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "list_huds"]])))
        precondition((failing["result"] as? [String: Any])?["isError"] as? Bool == true, "Tool failures are results, not protocol errors")
        let count = forwarded.count
        let unknown = json(server.handle(line: line(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "send_keys"]])))
        precondition((unknown["error"] as? [String: Any])?["code"] as? Int == -32602 && forwarded.count == count, "Unknown tools are never forwarded")
        let badArguments = json(server.handle(line: line(["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": ["name": "list_huds", "arguments": [1]]])))
        precondition((badArguments["error"] as? [String: Any])?["code"] as? Int == -32602)
        precondition((json(server.handle(line: line(["jsonrpc": "2.0", "id": 9, "method": "resources/list"])))["error"] as? [String: Any])?["code"] as? Int == -32601)
        precondition((json(server.handle(line: Data("{not json".utf8)))["error"] as? [String: Any])?["code"] as? Int == -32700)
        precondition((json(server.handle(line: Data("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]".utf8)))["error"] as? [String: Any])?["code"] as? Int == -32600)
        let huge = Data(repeating: 32, count: MCPBridgeEndpoint.maximumLineBytes + 1)
        precondition((json(server.handle(line: huge))["error"] as? [String: Any])?["code"] as? Int == -32600)
        precondition(MCPBridgeEndpoint.claudeCodeCommand == "claude mcp add --scope user rota -- /Applications/Rota.app/Contents/MacOS/rota-mcp")
        precondition(json(MCPBridgeEndpoint.jsonConfiguration)["mcpServers"] != nil, "The JSON snippet parses")
    }

    @MainActor static func toolTests() throws {
        let tools = MCPSettingsTools(applications: [ExplorerApplication(bundleID: "com.apple.Notes", name: "Notes", url: URL(fileURLWithPath: "/System/Applications/Notes.app"))])
        var settings = StoredSettings()
        func call(_ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
            let outcome = try tools.call(name, arguments: arguments, settings: &settings)
            let text = MCPSettingsTools.render(outcome.result)
            return json(text)
        }
        func fails(_ name: String, _ arguments: [String: Any], _ fragment: String) {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            let before = try! encoder.encode(settings)
            do {
                _ = try tools.call(name, arguments: arguments, settings: &settings)
                preconditionFailure("\(name) should fail with \(fragment)")
            } catch let error as MCPToolError {
                precondition(error.message.contains(fragment), "\(name): \(error.message)")
            } catch { preconditionFailure("unexpected error") }
            precondition(try! encoder.encode(settings) == before, "Failed calls leave settings unchanged")
        }

        // Bookmarks
        let added = try call("add_bookmarks", ["bookmarks": [
            ["url": "example.com/docs", "name": "Docs", "browser": "chrome"],
            ["url": "https://www.swift.org"],
            ["url": "https://example.com/docs"],
            ["url": "file:///etc/passwd"],
            ["url": "https://user:secret@example.com"],
            ["url": "https://example.org", "browser": "firefox"],
            "not an object"
        ]])
        let addedRows = added["added"] as! [[String: Any]]
        precondition(addedRows.count == 2 && (added["duplicates"] as! [String]) == ["https://example.com/docs"])
        precondition((added["rejected"] as! [[String: Any]]).count == 4)
        precondition(settings.resolvedWebsiteBookmarks.count == 2)
        let docs = settings.resolvedWebsiteBookmarks[0]
        precondition(docs.url == "https://example.com/docs" && docs.name == "Docs" && docs.targetBrowserBundleID == "com.google.Chrome")
        precondition(settings.resolvedWebsiteBookmarks[1].name == "swift.org" && settings.resolvedWebsiteBookmarks[1].targetBrowserBundleID == nil)
        let listed = try call("list_bookmarks")["bookmarks"] as! [[String: Any]]
        precondition(listed.count == 2 && listed[0]["browser"] as? String == "chrome" && listed[1]["browser"] as? String == "default")
        let docsActionID = listed[0]["action_id"] as! String
        precondition(docsActionID == VoiceRegisteredAction.id(for: docs))
        fails("add_bookmarks", ["bookmarks": []], "non-empty")
        fails("add_bookmarks", ["bookmarks": Array(repeating: ["url": "https://a.example"], count: 201)], "at most 200")
        fails("add_bookmarks", ["bookmarks": [["url": "https://a.example"]], "extra": 1], "Unknown argument")
        let rejectedOnly = try tools.call("add_bookmarks", arguments: ["bookmarks": [["url": "javascript:alert(1)"]]], settings: &settings)
        precondition(!rejectedOnly.changed)
        let summary = try call("get_settings_summary")
        precondition(summary["website_bookmarks"] as? Int == 2 && summary["huds"] as? Int == 1)
        precondition(!MCPSettingsTools.render(summary).lowercased().contains("key\":"), "Summary carries counts, not secrets")

        // Actions and voice keywords
        let websites = try call("list_actions", ["group": "Websites"])
        let websiteRows = websites["actions"] as! [[String: Any]]
        precondition(websiteRows.contains { $0["id"] as? String == docsActionID && $0["name"] as? String == "Docs" })
        let lock = (try call("list_actions", ["query": "lock screen", "limit": 5])["actions"] as! [[String: Any]]).first!
        let lockID = lock["id"] as! String
        precondition(lockID == VoiceRegisteredAction.id(for: .command(.lockScreen)) && lock["group"] as? String == "Mac controls")
        let page = try call("list_actions", ["limit": 3, "offset": 2])
        precondition((page["actions"] as! [Any]).count == 3 && (page["total"] as! Int) > 50 && (page["groups"] as! [String]).contains("HUDs"))
        fails("list_actions", ["limit": 0], "integer")
        fails("list_actions", ["limit": true], "integer")
        let keywords = try tools.call("set_action_keywords", arguments: ["action_id": lockID, "keyword_sets": [["lock it", " lock my mac "], ["goodnight"]]], settings: &settings)
        precondition(keywords.changed && settings.actionVocabulary == [ActionVocabulary(actionID: lockID, keywordSets: [["lock it", "lock my mac"], ["goodnight"]])])
        let searched = try call("list_actions", ["query": "goodnight"])["actions"] as! [[String: Any]]
        precondition(searched.count == 1 && searched[0]["id"] as? String == lockID, "Queries match voice keywords")
        let unchanged = try tools.call("set_action_keywords", arguments: ["action_id": lockID, "keyword_sets": [["lock it", "lock my mac"], ["goodnight"]]], settings: &settings)
        precondition(!unchanged.changed)
        fails("set_action_keywords", ["action_id": "action_missing", "keyword_sets": [["x"]]], "No action")
        fails("set_action_keywords", ["action_id": lockID, "keyword_sets": [["lock, now"]]], "commas")
        fails("set_action_keywords", ["action_id": lockID, "keyword_sets": [[String(repeating: "a", count: 121)]]], "1–120")
        fails("set_action_keywords", ["action_id": lockID, "keyword_sets": Array(repeating: ["a"], count: 21)], "20")
        fails("set_action_keywords", ["action_id": lockID, "keyword_sets": "lock"], "array")
        _ = try call("set_action_keywords", ["action_id": lockID, "keyword_sets": []])
        precondition(settings.actionVocabulary == nil, "An empty list clears keywords")

        // HUDs
        var main = try call("list_huds")["huds"] as! [[String: Any]]
        precondition(main.count == 1 && main[0]["id"] as? String == "main" && (main[0]["slots"] as! [String]).count == 8)
        let urlTile = try call("set_hud_tile", ["hud": "main", "direction": "up", "url": "news.example.com", "name": "News"])
        precondition((urlTile["tile"] as? [String: Any])?["kind"] as? String == "website")
        precondition(settings.appExplorer?.favorites.first { $0.direction == .up }?.url == "https://news.example.com")
        _ = try call("set_hud_tile", ["hud": "Main HUD", "direction": "right", "action_id": docsActionID])
        let rightTile = settings.appExplorer!.favorites.first { $0.direction == .right }!
        precondition(rightTile.shortcut?.assignedAction?.url == "https://example.com/docs", "Browser-targeted bookmarks keep their browser on a tile")
        _ = try call("set_hud_tile", ["hud": "main", "direction": "left", "app_bundle_id": "com.apple.Notes"])
        precondition(settings.appExplorer!.favorites.first { $0.direction == .left }?.name == "Notes")
        _ = try call("set_hud_tile", ["hud": "main", "direction": "down", "action_id": lockID])
        precondition(settings.appExplorer!.favorites.first { $0.direction == .down }?.action == .lockScreen)
        fails("set_hud_tile", ["hud": "main", "direction": "sideways", "url": "https://a.example"], "not a slot")
        fails("set_hud_tile", ["hud": "main", "direction": "angle100", "url": "https://a.example"], "not a slot")
        fails("set_hud_tile", ["hud": "main", "direction": "up"], "exactly one")
        fails("set_hud_tile", ["hud": "main", "direction": "up", "url": "https://a.example", "app_bundle_id": "com.apple.Notes"], "exactly one")
        fails("set_hud_tile", ["hud": "main", "direction": "up", "app_bundle_id": "local.rota"], "bundle id")
        fails("set_hud_tile", ["hud": "main", "direction": "up", "url": "ftp://a.example"], "not a valid")
        fails("set_hud_tile", ["hud": "nowhere", "direction": "up", "url": "https://a.example"], "No HUD")

        var explorer = settings.appExplorer!
        let custom = explorer.assignEmptyHUD(at: .right)!
        let window = explorer.assignBuiltIn(.windowManager, at: .left)!
        let media = explorer.assignTemplate(.mediaControls, at: .top)!
        var group = AppExplorerFavorite(direction: .topLeft, name: "Work")
        group.children = [AppExplorerFavorite(direction: .up, bundleID: "com.apple.Notes", name: "Notes")]
        precondition(explorer.setFavorite(group, at: .topLeft))
        settings.appExplorer = explorer
        main = try call("list_huds")["huds"] as! [[String: Any]]
        precondition(main.count == 4)
        let customRow = main.first { $0["id"] as? String == custom.uuidString }!
        precondition(customRow["position"] as? String == "right" && customRow["editable"] as? Bool == true)
        precondition(main.first { $0["id"] as? String == window.uuidString }?["editable"] as? Bool == false)
        let mainTiles = main[0]["tiles"] as! [[String: Any]]
        precondition(mainTiles.first { $0["direction"] as? String == "topLeft" }?["kind"] as? String == "group")
        precondition(mainTiles.map { $0["direction"] as! String }.first == "up", "Tiles follow slot order")

        _ = try call("set_hud_tile", ["hud": "Right HUD", "direction": "up", "url": "https://layer.example"])
        precondition(settings.appExplorer!.holdLayers!.first { $0.id == custom }!.favorites.first?.url == "https://layer.example")
        precondition(settings.appExplorer!.favorites.first { $0.direction == .up }?.url == "https://news.example.com", "Layer writes never touch the main HUD")
        _ = try call("set_hud_tile", ["hud": media.uuidString, "direction": "up", "app_bundle_id": "com.apple.Notes"])
        let mediaLayer = settings.appExplorer!.holdLayers!.first { $0.id == media }!
        precondition(mediaLayer.favorites.contains { $0.bundleID == "com.apple.Notes" } && mediaLayer.favorites.count > 1, "Template tiles stay when one slot changes")
        fails("set_hud_tile", ["hud": window.uuidString, "direction": "up", "url": "https://a.example"], "can't be edited")
        fails("set_hud_tile", ["hud": "main", "direction": "topLeft", "url": "https://a.example"], "replace_group")
        fails("clear_hud_tile", ["hud": "main", "direction": "topLeft"], "remove_group")
        let cleared = try call("clear_hud_tile", ["hud": "main", "direction": "topLeft", "remove_group": true])
        precondition(cleared["cleared"] as? Bool == true && settings.appExplorer!.favorites.first { $0.direction == .topLeft } == nil)
        let empty = try tools.call("clear_hud_tile", arguments: ["hud": "main", "direction": "topLeft"], settings: &settings)
        precondition(!empty.changed)
        precondition(settings.appExplorer!.hasValidFavorites)

        // Macros
        settings.hotkeyDictionary = [NamedHotkey(name: "Comment", shortcut: RecordedShortcut(keyCode: 44, modifiers: 1 << 20, keyLabel: "/"))]
        let macros = try call("list_macros")["macros"] as! [[String: Any]]
        precondition(macros.count == 1 && macros[0]["name"] as? String == "Comment" && macros[0]["action_id"] as? String == VoiceRegisteredAction.id(for: .macro(settings.hotkeyDictionary![0])))
        fails("list_macros", ["x": 1], "Unknown argument")
        fails("drop_settings", [:], "Unknown tool")
        let decoded = try JSONDecoder().decode(StoredSettings.self, from: JSONEncoder().encode(settings))
        precondition(decoded.appExplorer == settings.appExplorer && decoded.websiteBookmarks == settings.websiteBookmarks)
    }

    /// A small driver shared by the editing tests. Failures must leave settings untouched.
    @MainActor final class Harness {
        let tools: MCPSettingsTools
        var settings = StoredSettings()
        init() { tools = MCPSettingsTools(applications: [ExplorerApplication(bundleID: "com.apple.Notes", name: "Notes", url: URL(fileURLWithPath: "/System/Applications/Notes.app"))]) }
        func data() -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys; return try! encoder.encode(settings) }
        @discardableResult func call(_ name: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
            let before = data()
            do {
                let outcome = try tools.call(name, arguments: arguments, settings: &settings)
                precondition(outcome.changed || data() == before, "\(name) changed settings without saying so")
                let decoded = try JSONDecoder().decode(StoredSettings.self, from: data())
                let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                precondition(try! encoder.encode(decoded) == data(), "\(name) must survive a save and load")
                return MCPTests.json(MCPSettingsTools.render(outcome.result))
            } catch { preconditionFailure("\(name) \(arguments): \((error as? MCPToolError)?.message ?? "\(error)")") }
        }
        func fails(_ name: String, _ arguments: [String: Any], _ fragment: String) {
            let before = data()
            do { _ = try tools.call(name, arguments: arguments, settings: &settings) }
            catch let error as MCPToolError {
                precondition(error.message.contains(fragment), "\(name): expected “\(fragment)” in: \(error.message)")
                precondition(data() == before, "\(name) failed but changed settings")
                return
            } catch { preconditionFailure("\(error)") }
            preconditionFailure("\(name) \(arguments) should fail with \(fragment)")
        }
        func unchanged(_ name: String, _ arguments: [String: Any]) {
            let before = data(); call(name, arguments); precondition(data() == before, "\(name) should have changed nothing")
        }
    }

    @MainActor static func customizationTests() throws {
        // The helper can't import the models, so its copies of their names must match.
        precondition(MCPToolCatalog.gestures.sorted() == AppGestureTrigger.allCases.map(\.rawValue).sorted())
        precondition(Set(MCPToolCatalog.positions) == Set(HUDLayerPosition.allCases.map(\.rawValue)))
        precondition(MCPToolCatalog.hudKinds.allSatisfy { $0 == "empty" || HUDLayerTemplate(rawValue: $0) != nil || HUDLayerBuiltIn(rawValue: $0) != nil })

        let h = Harness()
        // HUD layers
        let work = h.call("create_hud", ["name": "Work", "position": "right", "slot_count": 6])["hud"] as! [String: Any]
        precondition(work["position"] as? String == "right" && work["slot_count"] as? Int == 6 && work["id"] is String)
        for kind in MCPToolCatalog.hudKinds.prefix(4) { h.call("create_hud", ["name": "Kind " + kind, "kind": kind]) }
        h.fails("create_hud", ["name": "work"], "already exists")
        h.fails("create_hud", ["name": "Main"], "reserved")
        h.fails("create_hud", ["name": "Other", "position": "right"], "“Work” is already at right")
        h.fails("create_hud", ["name": "Other", "position": "middle"], "Use one of")
        h.fails("create_hud", ["name": "Other", "slot_count": 99], "integer")
        h.settings.appExplorer = nil
        h.call("create_hud", ["name": "Work", "position": "right"]); h.call("create_hud", ["name": "Play", "position": "left"])
        h.fails("update_hud", ["hud": "Play"], "at least one")
        h.fails("update_hud", ["hud": "Play", "position": "right"], "swap=true")
        h.call("update_hud", ["hud": "Play", "position": "right", "swap": true])
        let layers = h.settings.appExplorer!.holdLayers!
        precondition(layers.first { $0.name == "Play" }?.position == .right && layers.first { $0.name == "Work" }?.position == .left)
        h.fails("update_hud", ["hud": "main", "name": "X"], "main HUD can't change")
        h.call("update_hud", ["hud": "Play", "computers": ["Studio"]])
        precondition(h.settings.appExplorer!.holdLayers!.first { $0.name == "Play" }?.computers == ["Studio"])

        // Tiles and groups
        h.call("set_hud_tile", ["hud": "Work", "direction": "up", "group": "Docs"])
        h.call("set_hud_tile", ["hud": "Work", "direction": "up/right", "url": "https://a.example", "name": "A"])
        h.call("set_hud_tile", ["hud": "Work", "direction": "down", "app_bundle_id": "com.apple.Notes"])
        h.call("move_hud_tile", ["hud": "Work", "from": "down", "to": "left"])
        h.call("move_hud_tile", ["hud": "Work", "from": "up/right", "to": "up/left"])
        func layer(_ name: String) -> ExplorerHoldLayer { h.settings.appExplorer!.holdLayers!.first { $0.name == name }! }
        precondition(layer("Work").favorites.first { $0.direction == .left }?.bundleID == "com.apple.Notes")
        precondition(layer("Work").favorites.first { $0.direction == .up }?.children?.first?.direction == .left)
        h.call("set_hud_tile", ["hud": "Work", "direction": "up", "group": "Papers"])
        precondition(layer("Work").favorites.first { $0.direction == .up }?.children?.count == 1, "Renaming a group keeps its tiles")
        h.fails("move_hud_tile", ["hud": "Work", "from": "right", "to": "left"], "is empty")
        h.fails("move_hud_tile", ["hud": "Work", "from": "up/left", "to": "down"], "same HUD or group")
        h.fails("set_hud_tile", ["hud": "Work", "direction": "left/up", "url": "https://a.example"], "not a group")
        h.fails("update_hud", ["hud": "Work", "slot_count": 1], "integer")

        // Macros
        let made = h.call("create_macro", ["name": "Greet", "hotkey": "ctrl+opt+g", "step_delay_ms": 50, "steps": [
            ["open_app": "com.apple.Notes"], ["keys": "cmd+n"], ["text": " Hello\n"]]])["macro"] as! [String: Any]
        let macro = h.settings.hotkeyDictionary![0]
        precondition(macro.resolvedSequence.map(\.kind) == [.openApp, .keystroke, .text] && macro.resolvedSequence[2].text == " Hello\n", "Typed text is kept exactly")
        precondition(made["activation_hotkey"] as? String == macro.activationShortcut?.readableCombination && (made["steps"] as? [Any])?.count == 3)
        h.fails("create_macro", ["name": "greet", "steps": [["keys": "cmd+n"]]], "already exists")
        h.fails("create_macro", ["name": "Bad", "steps": [["keys": "cmd+n"], ["keys": "cmd+wat"]]], "steps[1]: “wat”")
        h.fails("create_macro", ["name": "Bad", "steps": [["keys": "cmd+n", "text": "x"]]], "exactly one")
        h.fails("create_macro", ["name": "Bad", "steps": []], "1–32")
        h.fails("create_macro", ["name": "Bad", "hotkey": "ctrl+opt+g", "steps": [["text": "x"]]], "already does something")
        h.fails("create_macro", ["name": "Bad", "hotkey": "g", "steps": [["text": "x"]]], "capture normal typing")
        h.call("update_macro", ["macro": "Greet", "website": "https://a.example"])
        h.fails("update_macro", ["macro": "Greet", "app_bundle_id": "com.apple.Notes"], "not both")
        // Printed steps can be sent straight back.
        let printed = (h.call("list_macros")["macros"] as! [[String: Any]])[0]
        h.unchanged("update_macro", ["macro": "Greet", "steps": printed["steps"]!, "hotkey": printed["activation_hotkey"]!])

        // Hotkeys
        h.call("set_hotkey", ["keys": "cmd+opt+k", "macro": "Greet"])
        h.unchanged("set_hotkey", ["keys": "option+command+K", "macro": "Greet"])
        h.fails("set_hotkey", ["keys": "cmd+opt+k", "open_hud": "Work"], "replace=true")
        let replaced = h.call("set_hotkey", ["keys": "cmd+opt+k", "open_hud": "Work", "replace": true])
        precondition(replaced["replaced"] as? String == "Greet" && h.settings.actionBindings?.count == 1)
        h.fails("set_hotkey", ["keys": "ctrl+opt+g", "url": "https://a.example"], "already does something")
        h.fails("set_hotkey", ["keys": "k", "url": "https://a.example"], "capture normal typing")
        h.fails("set_hotkey", ["keys": "cmd+cmd+k", "url": "https://a.example"], "repeats")
        h.fails("set_hotkey", ["keys": "cmd+shift", "url": "https://a.example"], "no key")
        h.fails("set_hotkey", ["keys": "cmd+opt+j", "macro": "Nope"], "No macro")
        h.call("set_hotkey", ["keys": "n", "in_hud": "Work", "app_bundle_id": "com.apple.Notes"])
        precondition(layer("Work").actionBindings?.count == 1)
        h.fails("set_hotkey", ["keys": "e", "in_hud": "Work", "url": "https://a.example"], "reserved")
        let listed = h.call("list_hotkeys")
        precondition((listed["global"] as! [[String: Any]]).contains { $0["does"] as? String == "Open HUD · Work" && $0["editable"] as? Bool == true })
        precondition((listed["while_hud_open"] as! [[String: Any]]).contains { $0["hud"] as? String == "Work" })
        h.call("remove_hotkey", ["keys": "n", "in_hud": "Work"])
        h.fails("remove_hotkey", ["keys": "n", "in_hud": "Work"], "does nothing")
        h.call("remove_hotkey", ["keys": "ctrl+opt+g"])
        precondition(h.settings.hotkeyDictionary![0].activationShortcut == nil, "A macro's own hotkey can be removed")
        h.fails("remove_hotkey", ["keys": "ctrl+opt+g"], "not a global hotkey")
        // Every key the tools print can be read back.
        for text in ["Cmd+Shift+K", "Option+Space", "Ctrl+Page Up", "Cmd+←", "Cmd+Forward Delete", "F13", "Cmd+/", "Ctrl+Opt+`", "Shift+Tab", "Cmd+0"] {
            let key = try MCPSettingsTools.chord(text)
            precondition(try! MCPSettingsTools.chord(key.readableCombination) == key, text)
        }

        // Taps and swipes
        h.call("set_gesture", ["gesture": AppGestureTrigger.twoFingerLeft.rawValue, "send_keys": "cmd+["])
        precondition(h.settings.actionBindings?.contains { $0.trigger.gesture == .twoFingerLeft } == true)
        let trigger = AppGestureTrigger.allCases.last { $0 != .twoFingerLeft && $0 != .twoFingerRight && $0 != .twoFingerUp && $0 != .twoFingerDown }!
        h.call("set_gesture", ["gesture": trigger.rawValue, "url": "https://a.example", "replace": true])
        h.unchanged("set_gesture", ["gesture": trigger.rawValue, "url": "https://a.example"])
        h.fails("set_gesture", ["gesture": trigger.rawValue, "macro": "Greet"], "replace=true")
        let defaults = h.call("list_gestures")["default"] as! [[String: Any]]
        precondition(defaults.contains { $0["gesture"] as? String == trigger.rawValue } && defaults.contains { $0["gesture"] as? String == AppGestureTrigger.twoFingerLeft.rawValue })
        h.call("clear_gesture", ["gesture": trigger.rawValue])
        h.fails("clear_gesture", ["gesture": trigger.rawValue], "not assigned")
        h.call("set_gesture", ["gesture": trigger.rawValue, "in_app": "com.apple.Notes", "do_nothing": true])
        precondition(h.settings.resolvedAppOverrides.first { $0.bundleID == "com.apple.Notes" }?.bindings.first { $0.trigger == trigger }?.action == TapAction.none)
        h.call("set_gesture", ["gesture": trigger.rawValue, "in_app": "com.apple.Notes", "macro": "Greet", "replace": true])
        h.call("clear_gesture", ["gesture": trigger.rawValue, "in_app": "com.apple.Notes"])
        h.fails("set_gesture", ["gesture": trigger.rawValue, "do_nothing": true], "needs in_app")
        h.fails("set_gesture", ["gesture": "wave", "url": "https://a.example"], "Use one of")
        h.fails("set_gesture", ["gesture": trigger.rawValue, "in_app": "com.apple.Notes", "in_hud": "Work", "url": "https://a.example"], "not both")
        h.call("set_gesture", ["gesture": trigger.rawValue, "in_hud": "Work", "macro": "Greet"])
        h.call("clear_gesture", ["gesture": trigger.rawValue, "in_hud": "Work"])

        // Apple trackpads with their own taps must be named, and edited alone.
        let split = Harness()
        split.call("update_settings", ["general": ["share_tap_actions": false]])
        split.call("set_gesture", ["gesture": "double.up", "device": "apple", "url": "https://apple.example", "replace": true])
        split.fails("set_gesture", ["gesture": "double.up", "url": "https://a.example"], "device=navigator")
        split.call("set_gesture", ["gesture": "double.up", "device": "navigator", "url": "https://navigator.example", "replace": true])
        let both = split.call("list_gestures")
        func does(_ key: String) -> String? {
            (((both[key] as! [[String: Any]]).first { $0["gesture"] as? String == "double.up" })?["does"] as? String)
        }
        precondition(does("apple_trackpad") != nil && does("default") != nil && does("apple_trackpad") != does("default"))

        // Renames keep voice keywords; deletes need confirmation and name what breaks.
        h.call("set_hotkey", ["keys": "cmd+opt+m", "macro": "Greet"])
        let greetID = (h.call("list_macros")["macros"] as! [[String: Any]])[0]["action_id"] as! String
        h.call("set_action_keywords", ["action_id": greetID, "keyword_sets": [["say hi"]]])
        h.call("update_macro", ["macro": "Greet", "name": "Welcome"])
        precondition(h.settings.actionVocabulary?.first?.actionID == VoiceRegisteredAction.id(for: .macro(h.settings.hotkeyDictionary![0])))
        h.fails("delete_macro", ["macro": "Welcome"], "confirm=true")
        precondition((h.call("delete_macro", ["macro": "Welcome", "confirm": true])["no_longer_work"] as! [Any]).count == 1)
        h.fails("delete_hud", ["hud": "Work"], "confirm=true")
        h.fails("delete_hud", ["hud": "main", "confirm": true], "can't be deleted")
        let play = h.settings.appExplorer!.resolvedHUDPositions[layer("Play").id]
        precondition((h.call("delete_hud", ["hud": "Work", "confirm": true])["no_longer_work"] as! [Any]).count == 1)
        precondition(h.settings.appExplorer!.resolvedHUDPositions[layer("Play").id] == play, "Deleting one HUD never moves another")

        // Keys owned by click and drag settings are reported, never taken.
        h.fails("set_hotkey", ["keys": "f17", "url": "https://a.example", "replace": true], "Rota's settings")
    }

    @MainActor static func settingTests() throws {
        let h = Harness()
        // Every advertised setting can be read, moved to both ends, and put back.
        for field in MCPSettingField.all {
            let before = (h.call("get_settings", ["section": field.section])[field.section] as! [String: Any])[field.name]
            precondition(before != nil, field.id)
            let values: [Any]
            switch field.kind {
            case .bool: values = [true, false]
            case .choice(let choices): values = choices
            case .number(let range): values = [range.lowerBound, range.upperBound]
            }
            for value in values {
                var fields: [String: Any] = [field.name: value]
                // The paired end of a curve moves too, since slow can't exceed fast.
                switch field.name {
                case "fine_gain": fields["fast_gain"] = 3.36
                case "fast_gain": fields["fine_gain"] = 0
                case "slow_multiplier": fields["fast_multiplier"] = 6
                case "fast_multiplier": fields["slow_multiplier"] = 0
                default: break
                }
                h.call("update_settings", [field.section: fields])
                let now = (h.call("get_settings")[field.section] as! [String: Any])[field.name]!
                precondition((now as AnyObject).isEqual(value), "\(field.id): set \(value), read \(now)")
                h.unchanged("update_settings", [field.section: fields])
            }
            if case .number(let range) = field.kind {
                h.fails("update_settings", [field.section: [field.name: range.upperBound + 1]], "must be a number from")
                h.fails("update_settings", [field.section: [field.name: true]], "must be a number from")
            }
        }
        h.fails("update_settings", [:], "at least one")
        h.fails("update_settings", ["cursor": ["speed": 1]], "is not a setting")
        h.fails("update_settings", ["general": ["enabled": 1]], "true or false")
        h.fails("update_settings", ["cursor": ["fine_gain": 3, "fast_gain": 1]], "cannot exceed")
        h.fails("update_settings", ["sync": ["key": "x"]], "Unknown argument")
        // Several problems come back together.
        h.fails("update_settings", ["cursor": ["speed": 1, "smoothing": 500]], "cursor.smoothing")
        h.fails("get_settings", ["section": "vault"], "Use one of")
    }

    @MainActor static func batchTests() throws {
        let h = Harness()
        let edits: [[String: Any]] = [
            ["tool": "create_hud", "arguments": ["name": "Work"]],
            ["tool": "create_macro", "arguments": ["name": "Greet", "steps": [["text": "hi"]]]],
            ["tool": "set_hud_tile", "arguments": ["hud": "Work", "direction": "up", "macro": "Greet"]],
            ["tool": "set_hotkey", "arguments": ["keys": "cmd+opt+w", "open_hud": "Work"]],
            ["tool": "update_settings", "arguments": ["hud": ["animations": false]]]
        ]
        let before = h.data()
        let preview = h.call("batch_edit", ["edits": edits, "dry_run": true])
        precondition(h.data() == before && preview["would_change"] as? Bool == true && (preview["results"] as! [Any]).count == 5, "A dry run changes nothing")
        let bad = edits + [["tool": "set_hotkey", "arguments": ["keys": "k", "url": "https://a.example"]], ["tool": "delete_macro", "arguments": ["macro": "Greet"]]]
        h.fails("batch_edit", ["edits": bad], "edits[5] set_hotkey")
        h.fails("batch_edit", ["edits": bad], "edits[6] delete_macro")
        h.fails("batch_edit", ["edits": bad, "dry_run": true], "Nothing was changed")
        h.fails("batch_edit", ["edits": [["tool": "batch_edit", "arguments": ["edits": edits]]]], "can't be part of a batch")
        h.fails("batch_edit", ["edits": [["tool": "switch_profile", "arguments": ["profile": "x"]]]], "can't be part of a batch")
        h.fails("batch_edit", ["edits": [["tool": "nope", "arguments": [:]]]], "Unknown tool")
        h.fails("batch_edit", ["edits": []], "1–100")
        h.fails("batch_edit", ["edits": [["tool": "add_bookmarks", "arguments": ["bookmarks": [["url": "https://ok.example"], ["url": "ftp://no.example"]]]]]], "bookmarks[1]")
        precondition(h.call("batch_edit", ["edits": edits])["changed"] as? Bool == true)
        precondition(h.settings.appExplorer?.holdLayers?.first?.favorites.count == 1 && h.settings.hotkeyDictionary?.count == 1)

        // A full batch must not hold up the main thread for long.
        let large = Harness()
        let docs = VoiceRegisteredAction.id(for: .command(.lockScreen))
        let started = Date()
        large.call("batch_edit", ["edits": (0..<100).map { index -> [String: Any] in
            index % 2 == 0 ? ["tool": "create_macro", "arguments": ["name": "M\(index)", "steps": [["text": "\(index)"]]]]
                : ["tool": "set_hud_tile", "arguments": ["hud": "main", "direction": "up", "action_id": docs]]
        }])
        print("100-edit batch: \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    }

    @MainActor static func bridgeTests() throws {
        let suite = "mcp-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL(fileURLWithPath: "/private/tmp/rmcp-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("bridge.sock")
        let store = SettingsStore(defaults: defaults)
        let bridge = MCPBridgeServer(defaults: defaults, socketURL: socket)
        bridge.attach(store: store)
        precondition(!bridge.isEnabled && !bridge.isListening && !FileManager.default.fileExists(atPath: socket.path), "Off by default: no socket")
        let disabled = bridge.perform("list_bookmarks", arguments: [:])
        precondition(!disabled.ok && disabled.text == MCPBridgeEndpoint.unavailableMessage)
        let offline = MCPBridgeClient.call(tool: "list_bookmarks", arguments: [:], socketPath: socket.path)
        precondition(!offline.ok && offline.text == MCPBridgeEndpoint.unavailableMessage)

        bridge.setEnabled(true)
        precondition(bridge.isListening && defaults.bool(forKey: MCPBridgeEndpoint.enabledKey), bridge.error ?? "not listening")
        let socketMode = (try FileManager.default.attributesOfItem(atPath: socket.path)[.posixPermissions] as! NSNumber).intValue
        let directoryMode = (try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as! NSNumber).intValue
        precondition(socketMode & 0o777 == 0o600 && directoryMode & 0o777 == 0o700, "Socket 0600 inside a 0700 directory")

        func remote(_ tool: String, _ arguments: [String: Any]) -> (ok: Bool, text: String) {
            nonisolated(unsafe) var result: (ok: Bool, text: String)?
            nonisolated(unsafe) let payload = arguments
            let path = socket.path
            Thread.detachNewThread { result = MCPBridgeClient.call(tool: tool, arguments: payload, socketPath: path) }
            let deadline = Date().addingTimeInterval(10)
            while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return result ?? (false, "timeout")
        }
        let add = remote("add_bookmarks", ["bookmarks": [["url": "https://bridge.example", "name": "Bridge"]]])
        precondition(add.ok && json(add.text)["total_bookmarks"] as? Int == 1, add.text)
        precondition(store.settings.resolvedWebsiteBookmarks.first?.url == "https://bridge.example", "Writes reach SettingsStore")
        let saved = try JSONDecoder().decode(StoredSettings.self, from: defaults.data(forKey: "settings.v1")!)
        precondition(saved.resolvedWebsiteBookmarks.count == 1, "Writes persist like Settings edits")
        let invalid = remote("set_hud_tile", ["hud": "main", "direction": "nowhere", "url": "https://bridge.example"])
        precondition(!invalid.ok && invalid.text.contains("not a slot"))
        // Profiles live in the store, and one tool call is one saved change.
        var writes = 0
        let observer = store.$settings.dropFirst().sink { _ in writes += 1 }
        let batch = remote("batch_edit", ["edits": [["tool": "create_hud", "arguments": ["name": "Work"]], ["tool": "update_settings", "arguments": ["hud": ["animations": false]]]]])
        precondition(batch.ok && writes == 1, batch.text)
        observer.cancel()
        precondition(try! JSONDecoder().decode(StoredSettings.self, from: defaults.data(forKey: "settings.v1")!).appExplorer?.holdLayers?.first?.name == "Work")
        let original = store.activeConfigurationName, originalID = store.activeConfigurationID
        let created = remote("create_profile", ["name": "Travel", "start_from": "defaults"])
        precondition(created.ok && json(created.text)["active"] as? String == "Travel", created.text)
        precondition(store.activeConfigurationName == "Travel" && store.settings.resolvedWebsiteBookmarks.isEmpty)
        precondition(remote("create_profile", ["name": "travel"]).text.contains("already exists"))
        precondition(remote("switch_profile", ["profile": "Nope"]).text.contains("No profile matches"))
        precondition(remote("switch_profile", ["profile": originalID]).ok && store.activeConfigurationName == original)
        precondition(store.settings.resolvedWebsiteBookmarks.count == 1 && store.settings.appExplorer?.holdLayers?.count == 1, "Each profile keeps its own settings")
        precondition((json(remote("list_profiles", [:]).text)["profiles"] as? [Any])?.count == 2)
        // Changing which trackpads Rota uses releases them first; other edits don't.
        var events: [String] = []
        MCPSettingsTools.trackpads = (suspend: { events.append("suspend") }, resume: { events.append("resume") })
        defer { MCPSettingsTools.trackpads = nil }
        precondition(remote("update_settings", ["cursor": ["smoothing": 12]]).ok && events.isEmpty)
        precondition(remote("update_settings", ["general": ["navigator_enabled": false]]).ok && events == ["suspend", "resume"])
        // The settings file and sync are handed to the app.
        precondition(remote("export_settings", [:]).text.contains("still starting"))
        var home = "none", loaded: [String] = [], synced = 0
        MCPSettingsTools.access = .init(export: { "formatVersion: 1" }, load: { yaml, dryRun in
            guard yaml == "good" else { throw MCPToolError("bad yaml") }
            if !dryRun { loaded.append(yaml) }
            return ["Default › settings.enabled"]
        }, status: { ["home": home] }, syncNow: { synced += 1 })
        defer { MCPSettingsTools.access = nil }
        precondition(json(remote("export_settings", [:]).text)["yaml"] as? String == "formatVersion: 1")
        precondition(remote("import_settings", ["yaml": "nope"]).text == "bad yaml")
        precondition(json(remote("import_settings", ["yaml": "good", "dry_run": true]).text)["saved"] as? Bool == false && loaded.isEmpty)
        precondition(json(remote("import_settings", ["yaml": "good"]).text)["saved"] as? Bool == true && loaded == ["good"])
        precondition(remote("sync_now", [:]).text.contains("not set up") && synced == 0)
        home = "cloud"
        precondition(remote("sync_now", [:]).ok && synced == 1)
        // Every advertised tool is implemented.
        for tool in MCPToolCatalog.names { precondition(!remote(tool, ["zz": 1]).text.contains("Unknown tool"), tool) }

        // Clients that connect and say nothing can't use up the app's threads.
        var silent: [Int32] = []
        for _ in 0..<60 {
            let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            var address = MCPSocket.address(socket.path)!
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            if connected == 0 { silent.append(descriptor) } else { close(descriptor) }
            usleep(2_000)
        }
        let refused = silent.filter { descriptor in
            MCPSocket.setTimeout(descriptor, seconds: 1)
            var byte: UInt8 = 0
            return recv(descriptor, &byte, 1, MSG_DONTWAIT) == 0
        }
        precondition(silent.count - refused.count <= MCPBridgeServer.maximumClients, "\(silent.count) connected, \(refused.count) refused")
        for descriptor in silent { close(descriptor) }
        for _ in 0..<100 where !remote("list_bookmarks", [:]).ok { usleep(20_000) }
        // Nor can one that sends a byte at a time stay forever.
        var pair: [Int32] = [0, 0]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        MCPSocket.setTimeout(pair[0], seconds: 5); MCPSocket.setTimeout(pair[1], seconds: 5)
        let slow = pair[1]
        Thread.detachNewThread { for _ in 0..<60 { usleep(50_000); if !MCPSocket.writeAll(slow, Data([32])) { break } }; close(slow) }
        let trickling = Date()
        precondition(MCPSocket.readLine(pair[0], limit: 1_000, within: 0.3) == nil && Date().timeIntervalSince(trickling) < 2)
        close(pair[0])

        // Concurrent clients are served independently.
        let first = remote("list_bookmarks", [:]), second = remote("get_settings_summary", [:])
        precondition(first.ok && second.ok && first.text.contains("bridge.example"))

        bridge.setEnabled(false)
        precondition(!bridge.isListening && !FileManager.default.fileExists(atPath: socket.path), "Turning off removes the socket")
        let after = MCPBridgeClient.call(tool: "list_bookmarks", arguments: [:], socketPath: socket.path)
        precondition(!after.ok && after.text == MCPBridgeEndpoint.unavailableMessage)

        // A stale socket file from a crash is replaced; a live one is never stolen.
        bridge.setEnabled(true)
        let competitor = MCPBridgeServer(defaults: defaults, socketURL: socket)
        competitor.attach(store: store)
        precondition(!competitor.isListening && competitor.error?.contains("Another Rota") == true)
        bridge.stop()
        FileManager.default.createFile(atPath: socket.path, contents: Data())
        competitor.start()
        precondition(competitor.isListening, competitor.error ?? "stale socket was not replaced")
        competitor.stop()
    }
}
