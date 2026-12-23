import AppKit
import SwiftUI

@main struct ActionPickerTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let macro = NamedHotkey(name: "Research workspace", shortcut: RecordedShortcut(keyCode: 8, modifiers: 1 << 20, keyLabel: "C"))
        // Use an installed system icon without launching the application.
        let iconURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let apps = [ExplorerApplication(bundleID: "test.slack", name: "Slack", url: iconURL)]
        let items = ActionPickerCatalog.make(dictionary: [macro], layers: [], destinations: [], applications: apps, allowPointer: true)
        precondition(Set(items.map(\.id)).count == items.count)
        precondition(items.allSatisfy { !$0.detail.isEmpty && $0.action.isValid })
        precondition(items.filter { $0.action == .command(.activateVoiceMode) }.count == 1)
        precondition(ActionPickerCatalog.search(items, query: "voice", category: .hud).first?.action == .command(.activateVoiceMode))
        precondition(ActionPickerCatalog.search(items, query: "research", category: .all).first?.action.macroID == macro.id)
        // Pack macros name their pack and scope in the detail text, and are searchable by pack.
        var packed = NamedHotkey(id: "pack:slack:jump", name: "Jump to a conversation", shortcut: RecordedShortcut(keyCode: 40, modifiers: 1 << 20, keyLabel: "K"))
        packed.sequence = [.key(packed.shortcut)]; packed.packName = "Slack"; packed.appBundleID = "com.tinyspeck.slackmacgap"; packed.appName = "Slack"
        precondition(ActionPickerCatalog.macroDetail(packed) == "Slack pack · Cmd+K")
        packed.appBundleID = nil; packed.appName = nil; packed.website = "https://mail.google.com"; packed.packName = "Gmail"
        precondition(ActionPickerCatalog.macroDetail(packed) == "Gmail pack · runs in mail.google.com · Cmd+K")
        precondition(ActionPickerCatalog.macroDetail(macro) == macro.summary, "Hand-made macros keep their plain summary")
        let packedItems = ActionPickerCatalog.make(dictionary: [macro, packed], layers: [], destinations: [], applications: [], allowPointer: false)
        precondition(ActionPickerCatalog.search(packedItems, query: "gmail", category: .macros).first?.action.macroID == packed.id)
        precondition(ActionPickerCatalog.search(items, query: "slack", category: .apps).first?.action.bundleID == "test.slack")
        precondition(ActionPickerCatalog.search(items, query: "slack", category: .apps).first?.applicationURL == iconURL,
            "Application rows must preserve their local indexed path for icon loading")
        precondition(items.filter { $0.category != .apps }.allSatisfy { $0.applicationURL == nil })
        precondition(ActionPickerCatalog.search(items, query: "volume", category: .media).count == 2)
        precondition(ActionPickerCatalog.search(items, query: "volume", category: .macros).isEmpty)
        precondition(ActionPickerCatalog.search(items, query: "zzzz-no-match", category: .all).isEmpty)
        precondition(!ActionPickerCatalog.make(dictionary: [], layers: [], destinations: [], applications: [], allowPointer: false)
            .contains { $0.category == .pointer })
        // Ranking: whole name, name prefix, word prefix, initials, inside a name, description.
        func app(_ name: String) -> ExplorerApplication {
            ExplorerApplication(bundleID: "test." + name.filter(\.isLetter), name: name, url: iconURL)
        }
        let ranked = ActionPickerCatalog.make(dictionary: [], layers: [], destinations: [],
            applications: ["Bluenotes", "Google Chrome", "Notes", "Notes Backup", "Quick Notes", "Visual Studio Code"].map(app), allowPointer: false)
        func titles(_ query: String) -> [String] { ActionPickerCatalog.search(ranked, query: query, category: .apps).map(\.title) }
        precondition(titles("notes") == ["Open Notes", "Open Notes Backup", "Open Quick Notes", "Open Bluenotes"])
        precondition(titles("open notes").first == "Open Notes")
        precondition(titles("vsc").first == "Open Visual Studio Code" && titles("gchr") == ["Open Google Chrome"])
        precondition(titles("NÓTES").first == "Open Notes")
        // Typed addresses are actions; ordinary words are not.
        let typed = ActionPickerCatalog.search(ranked, query: "https://example.com/a", category: .all)
        precondition(typed.first?.action == .openURL("https://example.com/a"))
        precondition(ActionPickerCatalog.search(ranked, query: "example.com", category: .all).last?.action == .openURL("https://example.com"))
        precondition(ActionPickerCatalog.search(ranked, query: "example.com", category: .apps).isEmpty)
        for text in ["mail", "3.5", "notes.", "two words.com", ""] { precondition(ActionPickerCatalog.website(text) == nil, text) }
        // Tile editors get a Built-in HUDs category holding every generated HUD exactly
        // once; the same HUDs then leave the HUD layers category so there is one way to assign.
        precondition(!items.contains { $0.builtIn != nil })
        let tileItems = ActionPickerCatalog.make(dictionary: [], layers: [], destinations: [], applications: [], allowPointer: true, builtInHUDs: true)
        precondition(Set(tileItems.map(\.id)).count == tileItems.count)
        precondition(tileItems.filter { $0.category == .builtInHUDs }.compactMap(\.builtIn) == ExplorerReservedGroup.allCases)
        precondition(tileItems.allSatisfy { ($0.category == .builtInHUDs) == ($0.builtIn != nil) })
        precondition(!tileItems.contains { $0.action == .command(.mediaControls) || $0.action == .command(.windowManager) })
        precondition(ActionPickerCatalog.search(tileItems, query: "chrome", category: .builtInHUDs).first?.builtIn == .chromeTabs)
        precondition(ActionPickerCatalog.search(tileItems, query: "slack", category: .all).contains { $0.builtIn == .slackChannels })
        // Assignment dialogs have only a bundle ID, not a catalog row's URL.
        // They must render the same real icon as the indexed picker and refresh
        // when the selected action changes, without launching an application.
        let finder = BindingAction.openApp(bundleID: "com.apple.finder", name: "Finder")
        let iconHost = NSHostingView(rootView: ActionPickerItemIcon(item:
            ActionPickerItem(action: finder, category: .apps, title: "Finder", detail: "", applicationURL: iconURL)))
        let iconPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 34, height: 34), styleMask: [.titled], backing: .buffered, defer: false)
        iconPanel.isReleasedWhenClosed = false; iconPanel.contentView = iconHost
        iconPanel.makeKeyAndOrderFront(nil)
        func iconPixels() -> Data {
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            iconHost.layoutSubtreeIfNeeded()
            let bitmap = iconHost.bitmapImageRepForCachingDisplay(in: iconHost.bounds)!
            iconHost.cacheDisplay(in: iconHost.bounds, to: bitmap)
            return Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        let indexedIcon = iconPixels()
        iconHost.rootView = ActionPickerItemIcon(item:
            ActionPickerItem(action: finder, category: .apps, title: "Finder", detail: ""))
        precondition(iconPixels() == indexedIcon, "Selected app must resolve its real icon from its bundle ID")
        iconHost.rootView = ActionPickerItemIcon(item:
            ActionPickerItem(action: .media(.mute), category: .media, title: "Mute", detail: ""))
        precondition(iconPixels() != indexedIcon, "Changing to a non-app action must clear the prior app icon")
        iconPanel.orderOut(nil); iconPanel.close()
        for dark in [false, true] {
            var chosen: BindingAction?
            var cancelled = false
            let picker = ActionPickerModal(current: .media(.mute), dictionary: [macro], layers: [], destinations: [],
                loadApplications: { apps }, onSelect: { chosen = $0 }, onCancel: { cancelled = true })
            let host = NSHostingView(rootView: picker.environment(\.colorScheme, dark ? .dark : .light))
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false; panel.contentView = host
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.center(); panel.makeKeyAndOrderFront(nil); NSApp.activate()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            precondition(chosen == nil && !cancelled, "Opening or browsing must not change an assignment")
            precondition(host.fittingSize.width <= 760 && host.fittingSize.height <= 620)
            func capture(_ suffix: String) throws {
                host.layoutSubtreeIfNeeded()
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/picker-\(dark ? "dark" : "light")-\(suffix).png"))
            }
            try capture("all")
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let field = descendants(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString?.contains("Search actions") == true }!
            panel.makeFirstResponder(field)
            let editor = field.currentEditor() as! NSTextView
            editor.selectAll(nil); editor.insertText("slack", replacementRange: editor.selectedRange())
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            precondition(chosen == nil, "Loading an app icon never executes its action")
            try capture("app-icon")
            editor.selectAll(nil); editor.insertText("volume", replacementRange: editor.selectedRange())
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            precondition(chosen == nil)
            try capture("search")
            let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
                charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125)!
            panel.sendEvent(down)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            panel.sendEvent(enter)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            precondition(chosen?.media == .volumeUp, "Arrow keys navigate search results and Enter confirms the selected action")
            chosen = nil
            // One click on a result picks it.
            editor.selectAll(nil); editor.insertText("volume", replacementRange: editor.selectedRange())
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let rowPoint = host.convert(NSPoint(x: 460, y: host.isFlipped ? 215 : host.bounds.height - 215), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                panel.sendEvent(NSEvent.mouseEvent(with: type, location: rowPoint, modifierFlags: [], timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            precondition(chosen?.media == .volumeDown, "Clicking a result must use it at once")
            chosen = nil
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
            panel.sendEvent(escape)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            precondition(cancelled && chosen == nil, "Escape cancels without changing the assignment")
            panel.orderOut(nil); panel.close()
        }
        // The reusable control must present the modal directly, not a giant menu
        // or an intermediate popover, even from a smaller assignment editor.
        let launcher = NSHostingView(rootView: BindingActionPicker(action: .constant(.media(.mute)))
            .padding(20).frame(width: 500, height: 100))
        let parent = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false; parent.contentView = launcher
        parent.center(); parent.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let point = launcher.convert(NSPoint(x: 250, y: 50), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            parent.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: parent.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        precondition(parent.sheets.count == 1, "The action control must open one shared modal sheet")
        let sheet = parent.sheets[0]
        precondition(sheet.frame.width >= 760 && sheet.frame.height >= 620)
        parent.endSheet(sheet); parent.orderOut(nil); parent.close()
        print("Action picker passed: catalog coverage, search, categories, pointer restriction, native keyboard confirmation, light/dark renders")
    }
}
