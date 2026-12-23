import AppKit
import SwiftUI

/// Renders every setup step with injected state: no permission prompts,
/// no live input, no network, no Keychain. Checks identifiers, live status,
/// navigation, persistence and the pack import.
@main struct OnboardingUISmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let suite = "Rota.OnboardingUISmoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "migration.rota.v1")
        let store = SettingsStore(defaults: defaults)
        store.settings.enabled = false
        store.settings.appExplorer = AppExplorerSettings()
        let hid = NavigatorHIDManager(store: store, inputPreferences: defaults) // Never starts input.
        let sync = SettingsSync(store: store, hid: hid, defaults: defaults, server: "https://fixture.test",
            credentials: SyncCredentials(read: { _ in fatalError("The tour must not touch the Keychain") },
                save: { _, _ in fatalError("No credential writes") }, remove: { _ in fatalError("No credential deletes") }),
            transport: { _ in fatalError("No network") })

        // Injected state. Nothing here asks macOS for anything.
        var trusted = false
        var inputMonitoring: Bool? = nil
        var hudVisible = false
        var reconnects = 0
        var problem: String? = nil
        var accessibilityOpens = 0, inputMonitoringOpens = 0
        var appliedDevices: [GestureDevice] = []
        var importedPacks: [[String]] = []
        let packs = MacroPack.builtInPacks(directory: URL(fileURLWithPath: "Rota/MacroPacks", isDirectory: true))
        let names = Set(packs.map(\.name))
        precondition(OnboardingEnvironment.starterPackNames.isSubset(of: names), "Starter packs ship in the bundle: \(names)")
        let starterIDs = Set(packs.filter { OnboardingEnvironment.starterPackNames.contains($0.name) }.map(\.id))
        var environment = OnboardingEnvironment()
        environment.accessibilityTrusted = { trusted }
        environment.inputMonitoringGranted = { inputMonitoring }
        environment.openAccessibilitySettings = { accessibilityOpens += 1; return accessibilityOpens < 2 }
        environment.openInputMonitoringSettings = { inputMonitoringOpens += 1; return true }
        environment.hudVisible = { hudVisible }
        environment.applyDevice = { appliedDevices.append($0) }
        environment.builtInPacks = packs
        environment.importPacks = { chosen in
            importedPacks.append(chosen.map(\.name))
            return OnboardingEnvironment.importPacks(chosen, into: store)
        }
        environment.appURL = output.appendingPathComponent("Rota.app")
        environment.hudShortcut = { OnboardingEnvironment.hudShortcut(store.settings) }
        environment.inputProblem = { _ in problem }
        environment.reconnect = { reconnects += 1 }
        environment.pollInterval = 3600 // Tests drive refresh() by hand.
        precondition(environment.hudShortcut() == "Option+Space", "Default launcher label: \(environment.hudShortcut() ?? "nil")")
        var rebound = store.settings
        rebound.actionBindings = [ActionBinding(trigger: BindingTrigger(keyboard: RecordedShortcut(keyCode: 40, modifiers: 1 << 20, keyLabel: "K")),
            action: BindingAction(kind: .hudLayer, hudPath: [], name: "Main HUD"))]
        precondition(OnboardingEnvironment.hudShortcut(rebound) == "Cmd+K", "A custom launcher is named")
        rebound.actionBindings = [.defaultVoiceLauncher]
        precondition(OnboardingEnvironment.hudShortcut(rebound) == nil, "A missing launcher is never invented")

        precondition(OnboardingModel.shouldPresent(defaults: defaults), "A fresh install shows the tour")
        let model = OnboardingModel(defaults: defaults, environment: environment)
        var dismissed = 0
        model.onDismiss = { dismissed += 1 }
        precondition(model.step == .start && model.isFirst && !model.isLast)
        precondition(model.selectedPackIDs == starterIDs && starterIDs.count == 3, "Only the starter packs start checked: \(model.selectedPackIDs)")

        func elements(_ object: Any) -> [AnyObject] {
            let element = object as AnyObject
            return [element] + (element.accessibilityChildren?() ?? []).flatMap(elements)
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func identifiers(_ host: NSView) -> [String] {
            views(host).flatMap(elements).compactMap { $0.accessibilityIdentifier?() }
        }
        func labels(_ host: NSView) -> [String] {
            views(host).flatMap(elements).flatMap { element -> [String] in
                let value = element.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String
                return [element.accessibilityLabel?(), value].compactMap { $0 }
            }
        }
        func render(_ name: String, model: OnboardingModel, sync: SettingsSync, check: (NSView) -> Void) {
            let host = NSHostingView(rootView: OnboardingView(model: model, sync: sync).defaultAppStorage(defaults))
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: OnboardingView.width, height: OnboardingView.height),
                styleMask: [.titled], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            panel.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try! bitmap.representation(using: NSBitmapImageRep.FileType.png, properties: [:])!.write(to: output.appendingPathComponent("onboarding-\(name).png"))
            check(host)
            panel.orderOut(nil); panel.close()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            model.stopMonitoring() // The controller does this from windowWillClose.
        }
        func render(_ name: String, check: (NSView) -> Void) { render(name, model: model, sync: sync, check: check) }
        func swipe() { NotificationCenter.default.post(name: .hudSwipeSelected, object: nil) }
        func expect(_ host: NSView, step: OnboardingStep) {
            let ids = identifiers(host)
            precondition(ids.contains(step.identifier), "Step content carries \(step.identifier): \(ids)")
            for other in OnboardingStep.allCases where other != step {
                precondition(!ids.contains(other.identifier), "Only the current step is rendered")
            }
            if ProcessInfo.processInfo.environment["DEBUG_ONBOARDING_AX"] == "1" {
                for element in views(host).flatMap(elements) {
                    let value = element.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue()
                    let line = "AX \(element.accessibilityRole?()?.rawValue ?? "nil") | \(element.accessibilityIdentifier?() ?? "nil") | \(element.accessibilityLabel?() ?? "nil") | \(value.map { String(describing: $0) } ?? "nil")\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
            for id in ["onboarding-progress", "onboarding-tour-continue", "onboarding-tour-back"] {
                precondition(ids.contains(id), "Chrome has \(id): \(ids)")
            }
            precondition(labels(host).contains(model.progressLabel), "Progress dots announce \(model.progressLabel): \(labels(host))")
        }

        // 1 Set up: one screen, one permission.
        render("1-start") { host in
            expect(host, step: .start)
            let ids = identifiers(host), text = labels(host)
            for id in ["onboarding-tour-skip", "onboarding-device-apple", "onboarding-device-navigator",
                       "onboarding-accessibility-status", "onboarding-transfer-open"] {
                precondition(ids.contains(id), "Start has \(id): \(ids)")
            }
            precondition(text.contains("Open System Settings"), "The one button asks for access: \(text)")
            precondition(!ids.contains("onboarding-input-monitoring-status") && !text.contains { $0.contains("Microphone") },
                "Permissions nobody needs yet are not mentioned")
        }
        precondition(!model.isMonitoring, "Polling is stopped between renders")

        // A grant before the button is pressed never switches input on by itself.
        trusted = true; model.refresh()
        precondition(model.step == .start && appliedDevices.isEmpty && reconnects == 1)
        trusted = false; model.refresh()

        // Second Mac: a side route that returns to the same step.
        model.showTransfer()
        precondition(sync.mode == nil)
        render("1-transfer") { host in
            let ids = identifiers(host)
            precondition(ids.contains("onboarding-transfer") && !ids.contains(OnboardingStep.start.identifier))
            precondition(ids.contains("sync-choose-cloud") && ids.contains("sync-choose-local"), "Reuses SyncModeChooser: \(ids)")
            precondition(!ids.contains("onboarding-tour-continue"), "Nothing to continue with until settings are loaded")
        }
        sync.choose(.local)
        render("1-transfer-local") { host in
            let ids = identifiers(host)
            precondition(ids.contains("onboarding-transfer-folder") && ids.contains("onboarding-tour-continue"), "\(ids)")
        }
        sync.leaveMode()
        var requests = 0
        let cloud = SettingsSync(store: store, hid: hid, defaults: defaults, server: "https://fixture.test",
            credentials: .none, transport: { _ in requests += 1; throw URLError(.notConnectedToInternet) })
        cloud.start(); await cloud.awaitLoginRestore()
        cloud.choose(.cloud)
        render("1-transfer-cloud", model: model, sync: cloud) { host in
            let ids = identifiers(host)
            for id in ["onboarding-transfer-email", "onboarding-transfer-password", "onboarding-transfer-sign-in"] {
                precondition(ids.contains(id), "Sign-in has \(id): \(ids)")
            }
            precondition(!ids.contains("onboarding-tour-continue"), "Signed out is not ready")
        }
        await cloud.authenticate(email: "someone@example.com", password: "fixture-password", create: false)
        precondition(requests > 0 && cloud.error != nil)
        render("1-transfer-cloud-error", model: model, sync: cloud) { host in
            precondition(identifiers(host).contains("onboarding-transfer-error"))
        }
        cloud.leaveMode()
        let folder = output.appendingPathComponent("transfer", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        precondition(OnboardingModel.settingsFolder(for: folder) == nil, "An empty folder would be filled with defaults, so refuse it")
        let file = folder.appendingPathComponent("settings.yaml")
        try Data().write(to: file)
        precondition(OnboardingModel.settingsFolder(for: folder)?.path == folder.path && OnboardingModel.settingsFolder(for: file)?.path == folder.path)
        model.back()
        precondition(model.step == .start && !model.showingTransfer)

        // One press applies the trackpad and opens System Settings; the grant moves on.
        var ready = 0
        model.onReady = { ready += 1 }
        model.device = .navigator
        model.next()
        precondition(model.step == .start && accessibilityOpens == 1 && !model.accessibilityOpenFailed)
        precondition(appliedDevices == [.navigator] && defaults.string(forKey: OnboardingModel.deviceKey) == "navigator")
        model.next()
        precondition(accessibilityOpens == 2 && model.accessibilityOpenFailed, "A failed open shows the manual path")
        render("1-start-waiting") { host in
            precondition(labels(host).contains { $0.contains("Waiting") })
        }
        trusted = true; model.refresh()
        precondition(model.step == .swipe && ready == 1 && reconnects == 2, "A grant reconnects input and advances without a click")

        // 2 First swipe. Input Monitoring appears here, and only for a Navigator.
        render("2-swipe-input-monitoring") { host in
            expect(host, step: .swipe)
            precondition(identifiers(host).contains("onboarding-input-monitoring-open"))
            precondition(labels(host).contains { $0.contains("Option") && $0.contains("Space") }, "Names the shortcut: \(labels(host))")
        }
        model.openInputMonitoringSettings()
        precondition(inputMonitoringOpens == 1 && !model.inputMonitoringOpenFailed)
        inputMonitoring = true; model.refresh(); model.refresh()
        precondition(reconnects == 3 && !model.needsInputMonitoring, "An Input Monitoring grant reconnects once")
        inputMonitoring = nil; model.refresh(); model.device = .apple
        precondition(!model.needsInputMonitoring, "Apple trackpads never need Input Monitoring")
        problem = "Looking for an Apple trackpad…"; model.refresh()
        render("2-swipe-problem") { host in
            precondition(identifiers(host).contains("onboarding-input-problem") && identifiers(host).contains("onboarding-reconnect"))
        }
        problem = nil; model.reconnect()
        precondition(reconnects == 4 && model.inputProblem == nil)
        render("2-swipe-waiting") { host in
            let ids = identifiers(host)
            precondition(!ids.contains("onboarding-input-problem") && !ids.contains("onboarding-input-monitoring-status"))
            precondition(labels(host).contains { $0.contains("Waiting for the HUD") })
        }
        hudVisible = true; model.refresh(); hudVisible = false
        render("2-swipe-hud-open") { host in
            precondition(labels(host).contains { $0.contains("Now flick") })
        }
        precondition(!model.completed && !model.swiped, "Opening the HUD is not a swipe")

        // The real HUD reports a swipe onto a tile, and nothing for an empty direction.
        model.startMonitoring()
        let explorer = AppExplorerController(defaults: defaults)
        explorer.contextIsValid = { true }
        explorer.chromeTabsProvider = { [] }
        explorer.chromeHistoryProvider = { [] }
        var opened = 0
        explorer.openWebURL = { _ in opened += 1; return true }
        let hud = AppExplorerSettings(favorites: [AppExplorerFavorite(direction: .right, name: "Fixture", url: "https://example.test/", iconSymbol: "link")])
        explorer.configuration = { hud }
        func flick(_ dx: Double) {
            explorer.show(waitingForLift: false)
            for x in [500, 500 + dx] {
                explorer.process(TrackpadReport(contacts: [FingerContact(id: 1, x: x, y: 500, touching: true, confident: true)], buttonDown: false, scanTime: 0))
            }
            explorer.process(TrackpadReport(contacts: [], buttonDown: false, scanTime: 0))
            explorer.dismiss()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        flick(-150)
        precondition(!model.swiped && opened == 0, "An empty direction is not a successful swipe")
        flick(150)
        precondition(model.swiped && model.completed && dismissed == 0, "The first swipe completes setup and keeps the window")
        render("2-swipe-done") { host in
            precondition(labels(host).contains { $0.contains("Rota is ready") })
        }
        trusted = false; model.refresh()
        precondition(model.step == .start, "Losing Accessibility returns to the step that fixes it")
        trusted = true; model.refresh()
        precondition(model.step == .swipe)
        model.next()

        // 3 Extras: checkboxes, then Finish imports through MacroPackImport.apply.
        precondition(model.step == .extras && model.isLast)
        let gmail = packs.first { $0.name == "Gmail" }!
        render("3-extras") { host in
            expect(host, step: .extras)
            let ids = identifiers(host)
            for pack in packs { precondition(ids.contains("onboarding-pack-" + MacroPack.slug(pack.name)), "Checkbox for \(pack.name): \(ids)") }
            precondition(!ids.contains("onboarding-tour-skip"), "The last step offers Finish, not Skip")
        }
        model.togglePack(gmail.id)
        precondition(!model.selectedPackIDs.contains(gmail.id) && model.selectedPacks.count == 2)
        precondition(store.settings.resolvedHotkeyDictionary.isEmpty, "Nothing is imported before Finish")
        model.next()
        precondition(importedPacks == [["Google Chrome", "Slack"]], "Finish imports only the checked packs: \(importedPacks)")
        let library = store.settings.resolvedHotkeyDictionary
        precondition(library.contains { $0.packName == "Slack" } && library.contains { $0.packName == "Google Chrome" })
        precondition(Set(library.compactMap(\.packName)) == ["Slack", "Google Chrome"], "Unchecked packs stay out: \(Set(library.compactMap(\.packName)))")
        precondition(model.packImport?.failed.isEmpty == true && model.packImport?.imported == ["Google Chrome", "Slack"])
        precondition(model.completed && dismissed == 1 && OnboardingModel.isCompleted(defaults))
        precondition(!OnboardingModel.shouldPresent(defaults: defaults), "Completion persists")
        render("3-extras-imported") { host in
            precondition(identifiers(host).contains("onboarding-pack-result"))
            precondition(labels(host).contains { $0.contains("Imported Google Chrome, Slack") })
        }

        // Back never leaves the range; Skip completes without importing.
        model.back(); precondition(model.step == .swipe)
        model.go(to: .start); model.back(); precondition(model.step == .start)
        defaults.removeObject(forKey: OnboardingModel.completedKey)
        let skipped = OnboardingModel(defaults: defaults, environment: environment)
        var skipDismissed = 0
        skipped.onDismiss = { skipDismissed += 1 }
        skipped.skip()
        precondition(skipped.completed && skipDismissed == 1 && OnboardingModel.isCompleted(defaults))
        precondition(importedPacks.count == 1, "Skip imports nothing")

        // Relaunched by macOS mid-setup: continue at the swipe. A finished tour starts over.
        defaults.removeObject(forKey: OnboardingModel.completedKey)
        precondition(OnboardingModel(defaults: defaults, environment: environment).step == .swipe)
        trusted = false
        precondition(OnboardingModel(defaults: defaults, environment: environment).step == .start)
        trusted = true

        // A swipe outside the swipe step is ordinary use.
        defaults.removeObject(forKey: OnboardingModel.deviceKey)
        let idle = OnboardingModel(defaults: defaults, environment: environment)
        idle.startMonitoring(); swipe(); idle.stopMonitoring()
        precondition(!idle.swiped && !idle.completed)
        // Already trusted: a single Continue reaches the swipe, with no settings trip.
        idle.next()
        precondition(idle.step == .swipe && accessibilityOpens == 2)
        idle.startMonitoring(); idle.stopMonitoring(); swipe()
        precondition(!idle.swiped, "A closed tour stops listening")
        defaults.removeObject(forKey: OnboardingModel.deviceKey)

        // The controller: one non-floating window; closing it counts as done.
        defaults.removeObject(forKey: OnboardingModel.completedKey)
        let controller = OnboardingController.shared
        controller.attach(store: store, hid: hid, sync: sync, defaults: defaults, environment: environment)
        precondition(controller.shouldPresentAtLaunch)
        controller.present()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let window = controller.window!
        precondition(window.identifier?.rawValue == "onboarding" && window.level == .normal && !window.styleMask.contains(.utilityWindow))
        precondition(controller.model?.step == .start && controller.model?.isMonitoring == true)
        controller.present() // Idempotent: the same window comes forward.
        precondition(controller.window === window)
        window.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(controller.window == nil && controller.model == nil)
        precondition(OnboardingModel.isCompleted(defaults) && !controller.shouldPresentAtLaunch, "Closing the window never re-shows the tour at launch")
        controller.present() // General → "Show welcome tour…" reopens it after completion.
        precondition(controller.window != nil && controller.model?.step == .start)
        controller.window?.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        print("Onboarding passed: three steps rendered, one permission up front, grant detection and reconnect, second-Mac route, real HUD swipe detection, resume after relaunch, pack import, persistence")
    }
}
