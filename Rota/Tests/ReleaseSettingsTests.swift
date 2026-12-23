import AppKit
import SwiftUI

@main struct ReleaseSettingsTests {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // SwiftUI creates its semantic AX nodes only when accessibility is requested.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let suite = "Rota.ReleaseSettings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "migration.rota.v1")
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.settings.enabled = false
        store.settings.appExplorer = AppExplorerSettings()
        store.settings.appOverrides = []
        let hid = NavigatorHIDManager(store: store)
        let sync = SettingsSync(store: store, hid: hid) // Never start input, microphone, or sync.

        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        func elements(_ object: Any) -> [AnyObject] {
            // SwiftUI.AccessibilityNode implements these ObjC methods without declaring
            // NSAccessibilityProtocol conformance, so a protocol cast loses real controls.
            let element = object as AnyObject
            return [element] + (element.accessibilityChildren?() ?? []).flatMap(elements)
        }
        func semanticElements(in host: NSView) -> [AnyObject] {
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            return views(host).flatMap(elements)
        }
        func find(_ identifier: String, in host: NSView) -> AnyObject? {
            let accessible = semanticElements(in: host)
            if ProcessInfo.processInfo.environment["DEBUG_RELEASE_AX"] == "1" {
                for element in accessible {
                    let line = "AX \(element.accessibilityRole?()?.rawValue ?? "nil") | \(element.accessibilityIdentifier?() ?? "nil") | \(element.accessibilityLabel?() ?? "nil")\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
            return accessible.first { $0.accessibilityIdentifier?() == identifier }
        }
        func render(_ section: String, width: CGFloat = 940, height: CGFloat = 740, check: (NSView) -> Void) {
            let host = NSHostingView(rootView: ContentView(store: store, hid: hid, sync: sync,
                initialSection: section).defaultAppStorage(defaults))
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate()
            settle()
            host.layoutSubtreeIfNeeded()
            check(host)
            if let directory = CommandLine.arguments.dropFirst().first,
               ["Voice mode", "Actions", "Sync & backup", "General", "Devices", "Pointer & scrolling"].contains(section),
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let destination = URL(fileURLWithPath: directory).appendingPathComponent("release-\(section)-\(Int(width))x\(Int(height)).png")
                try! bitmap.representation(using: .png, properties: [:])!.write(to: destination)
            }
            panel.orderOut(nil)
            panel.close()
        }
        render("Voice mode") { host in
            precondition(find("voice-provider", in: host) != nil,
                "Voice settings must expose the OpenAI Realtime provider selector")
            precondition(find("settings-section-Voice mode", in: host) != nil)
            precondition(find("settings-section-Calibration", in: host) == nil)
            precondition(find("settings-section-App overrides", in: host) == nil)
            guard let autoSelect = find("voice-auto-select", in: host) else {
                preconditionFailure("Voice mode must render its confirmation setting")
            }
            precondition(find("voice-auto-start", in: host) != nil,
                "Voice mode must render automatic listening without starting the microphone")
            precondition(store.settings.appExplorer?.resolvedVoiceAutoSelect ?? true, "Auto-select defaults on")
            precondition(autoSelect.accessibilityPerformPress?() == true)
            settle()
            precondition(store.settings.appExplorer?.resolvedVoiceAutoSelect == false,
                "The rendered toggle must update the selected profile")
            precondition(store.settings.appExplorer?.resolvedVoiceAutoStart == false)
        }
        render("Sync & backup") { host in
            precondition(find("settings-section-Sync & backup", in: host) != nil)
            precondition(find("sync-choose-cloud", in: host) != nil && find("sync-choose-local", in: host) != nil,
                "Until a sync home is chosen the pane must offer exactly the two choices")
            precondition(find("sync-now", in: host) == nil && find("sync-sign-in", in: host) == nil,
                "Nothing syncs before the user chooses cloud or local")
        }
        render("General") { host in
            precondition(find("sync-save", in: host) == nil, "Sync must have one home rather than duplicate controls")
            precondition(find("voice-auto-select", in: host) == nil)
            precondition(find("voice-auto-start", in: host) == nil)
        }
        for section in ["Actions", "App overrides"] {
            render(section) { host in
                precondition(find("actions-options", in: host) != nil,
                    "Overrides must remain reachable with no application rows, including legacy navigation")
                precondition(find("tap-calibration", in: host) == nil,
                    "Tap calibration has one home, under HUD › Taps & swipes")
            }
        }
        // Legacy "Calibration" navigation lands on the HUD page's Calibration tab.
        render("Calibration") { host in
            precondition(find("hud-calibration", in: host) != nil && find("hud-swipes", in: host) != nil,
                "The HUD page lists Calibration and Swipes under Taps & swipes")
            precondition(find("tap-calibration", in: host) != nil,
                "Legacy calibration navigation opens the Calibration tab")
        }
        store.settings.appOverrides = [AppGestureOverride(bundleID: "test.disabled", name: "Disabled", enabled: false)]
        func tableViewport(in view: NSView) -> NSScrollView? {
            if let table = view as? NSTableView { return table.enclosingScrollView }
            return view.subviews.lazy.compactMap { tableViewport(in: $0) }.first
        }
        var compactTableSize = CGSize.zero
        render("Actions") { host in
            guard let table = tableViewport(in: host) else { preconditionFailure("Missing Actions table") }
            compactTableSize = table.bounds.size
            precondition(compactTableSize.width >= 700, "Compact Actions must retain usable table width")
        }
        render("Actions", width: 1492, height: 1000) { host in
            guard let table = tableViewport(in: host) else { preconditionFailure("Missing expanded Actions table") }
            precondition(table.bounds.width > compactTableSize.width + 450,
                "Actions table must grow with the settings window width")
            precondition(table.bounds.height > compactTableSize.height + 100,
                "Actions table must grow with the settings window height")
        }
        render("Actions") { host in
            precondition(find("actions-options", in: host) != nil,
                "Disabled overrides must remain manageable")
        }
        let savedProfile = store.addProfile()
        store.setActiveProfile(savedProfile)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let settingsBefore = try encoder.encode(store.settings)
        let activeBefore = store.activeProfileID
        let motionBefore = store.activeProfile
        let shortcutsBefore = ShortcutSettings.shared.additional
        let actionShortcutsBefore = ShortcutSettings.shared.profileActions
        for section in ["Pointer & scrolling", "Pointer layers", "Profiles", "Unknown legacy section"] {
            render(section) { host in
                let labels = semanticElements(in: host).compactMap { $0.accessibilityLabel?() }
                precondition(!labels.contains("Pointer layers"),
                    "Pointer settings and legacy routes must not expose the pointer-layer editor")
                if section != "Unknown legacy section" {
                    precondition(!labels.contains("Add layer"), "Pointer settings must not expose pointer layer creation")
                    precondition(find("pointer-device-picker", in: host) != nil && find("pointer-pane-navigator", in: host) != nil,
                        "Pointer settings must retain device-specific motion controls")
                }
            }
            let settingsAfter = try encoder.encode(store.settings)
            precondition(settingsAfter == settingsBefore,
                "Removing the pointer-layer editor must preserve saved profiles and settings")
            precondition(store.activeProfileID == activeBefore && store.activeProfile == motionBefore,
                "Rendering current and legacy settings routes must preserve effective pointer behavior")
            precondition(ShortcutSettings.shared.additional == shortcutsBefore && ShortcutSettings.shared.profileActions == actionShortcutsBefore,
                "Saved profile activation and action shortcuts must remain intact")
        }
        // The only editor for click keys and keys that switch layers.
        render("Pointer & scrolling", height: 1400) { host in
            precondition(find("pointer-keys-layer", in: host) != nil, "Click and layer keys must stay editable in Settings")
        }
        // Settings search: matching, and a jump that lands on the control itself.
        func titles(_ query: String) -> [String] { SettingsDestination.search(query).map(\.title) }
        precondition(titles("").isEmpty && titles("  ").isEmpty && titles("zzzz").isEmpty)
        precondition(titles("launch").first == "Launch at login" && titles("STARTUP") == ["Launch at login"],
            "Titles and keywords match without case")
        precondition(titles("scroll invert") == ["Invert scrolling"], "Every word must match, in any order")
        precondition(titles("mcp").first == "Agents (MCP)" && titles("yaml") == ["Load or save settings"])
        precondition(titles("share tap").first == "Share tap and swipe actions across devices")
        precondition(Set(SettingsDestination.all.map(\.id)).count == SettingsDestination.all.count, "Result ids must be unique")
        let source = try String(contentsOfFile: "Rota/ContentView.swift", encoding: .utf8)
        for item in SettingsDestination.all {
            if let anchor = item.anchor {
                precondition(source.contains(".settingsAnchor(\"\(anchor)\")"), "\(item.title) points at a missing control")
            } else {
                precondition(item.hudFocus != nil || item.section == .actions, "\(item.title) has nowhere to jump")
            }
        }
        precondition(SettingsSection.allCases.map(\.rawValue) == ["Devices", "HUD", "Actions", "Voice mode",
            "Pointer & scrolling", "General", "Sync & backup"], "⌘1…⌘7 follow this order")

        defaults.set(true, forKey: "settings.sidebarCollapsed")
        render("Devices", width: 1160, height: 740) { host in
            let window = host.window!
            @MainActor func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
                if !flags.contains(.command) || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
                settle()
            }
            @MainActor func search(_ text: String) {
                key(3, "f", .command)
                guard let editor = window.firstResponder as? NSTextView else {
                    preconditionFailure("⌘F must focus the search field, got \(String(describing: window.firstResponder))")
                }
                editor.insertText(text, replacementRange: editor.selectedRange()); settle()
            }
            @MainActor func title() -> String? {
                SettingsSection.allCases.map(\.rawValue).first {
                    find("settings-section-\($0)", in: host)?.isAccessibilitySelected?() == true
                }
            }
            @MainActor func visible(_ identifier: String) -> Bool {
                guard let element = find(identifier, in: host) else { return false }
                return window.convertToScreen(host.convert(host.bounds, to: nil)).contains(element.accessibilityFrame?() ?? .zero)
            }
            precondition(find("settings-search", in: host) == nil, "The icon rail shows only the search button")
            precondition(find("share-tap-actions", in: host) == nil, "Tap sharing has one home, under HUD › Default taps")
            search("uninstall")
            precondition(find("settings-search-result-General/Uninstall Rota", in: host) != nil)
            key(36, "\r"); settle()
            precondition(title() == "General", "Return opens the first result, got \(String(describing: title()))")
            precondition(visible("uninstall-rota"), "The jump must scroll the control into view")
            precondition(find("settings-search", in: host) == nil && defaults.bool(forKey: "settings.sidebarCollapsed"),
                "Searching from the icon rail returns to it")
            key(18, "1", .command); key(22, "6", .command)
            precondition(title() == "General" && !visible("uninstall-rota"), "Ordinary navigation starts a page at its top")
            search("tap")
            let second = SettingsDestination.search("tap")[1]
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)); key(36, "\r"); settle()
            precondition(title() == second.section.rawValue, "Down arrow selects the next result")
            search("default taps"); key(36, "\r"); settle()
            precondition(title() == "HUD" && find("default-tap-settings", in: host) != nil
                && find("share-tap-actions", in: host) != nil, "HUD results open their pane")
            search("calibration"); key(36, "\r"); settle()
            precondition(find("tap-calibration", in: host) != nil, "A second HUD result switches panes in place")
            search("nothing like this")
            precondition(find("settings-search-empty", in: host) != nil)
            key(53, "\u{1b}")
            precondition(find("settings-search", in: host) == nil && title() == "HUD", "Escape cancels without navigating")
        }
        defaults.set(false, forKey: "settings.sidebarCollapsed")

        // The trigger is still as wide as its widest choice.
        func width(_ options: [String], fill: Bool = false) -> CGFloat {
            NSHostingView(rootView: RotaSelect("Key", selection: .constant("A"), options: options.map { RotaOption($0, value: $0) }, fill: fill)).fittingSize.width
        }
        precondition(width(["A", "A much longer choice"]) > width(["A", "B"]) + 60, "Changing the choice must not resize the trigger")
        precondition(hid.calibrationSession == nil)
        print("Release settings native UI passed: Voice controls, calibration and overrides routes, pointer-layer editor removal, legacy navigation, settings search, and preserved pointer settings/profiles/shortcuts. No microphone, live input, or sync started.")
    }
}
