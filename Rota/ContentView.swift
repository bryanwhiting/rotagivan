import ServiceManagement
import SwiftUI

/// The sidebar rows, in ⌘1…⌘7 order. Raw values are the visible titles.
enum SettingsSection: String, CaseIterable, Identifiable {
    case devices = "Devices", hud = "HUD", actions = "Actions", voice = "Voice mode"
    case pointer = "Pointer & scrolling", general = "General", sync = "Sync & backup"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .devices: return "computermouse"
        case .hud: return "safari"
        case .actions: return "bolt.circle"
        case .voice: return "waveform"
        case .pointer: return "cursorarrow.motionlines"
        case .general: return "gearshape"
        case .sync: return "arrow.triangle.2.circlepath"
        }
    }
    /// The first five belong to the selected profile, the rest to the app.
    var belongsToApp: Bool { self == .general || self == .sync }

    /// Accepts current titles and the names older builds used.
    static func named(_ name: String) -> SettingsSection {
        switch name {
        case "Hotkeys", "Keybindings and Macros", "Macros", "App overrides": return .actions
        case "Profiles", "Pointer layers": return .pointer
        default: return SettingsSection(rawValue: name) ?? .hud
        }
    }
}

/// One row of settings search: where a control lives and the words people use for it.
/// `anchor` matches a `.settingsAnchor(_:)` on the page; a HUD destination opens a pane instead.
struct SettingsDestination: Identifiable, Equatable {
    let title: String
    let section: SettingsSection
    var keywords = ""
    var anchor: String?
    var hudFocus: HUDWorkspaceFocus?
    var pointerDevice: GestureDevice?
    var id: String { section.rawValue + "/" + title }

    static let all: [SettingsDestination] = [
        .init(title: "Use ZSA Navigator", section: .devices, keywords: "voyager trackpad driver", anchor: "devices.navigator"),
        .init(title: "Device diagnostics", section: .devices, keywords: "debug troubleshoot raw input", anchor: "devices.diagnostics"),
        .init(title: "Use Apple trackpad actions", section: .devices, keywords: "macbook magic trackpad built-in", anchor: "devices.apple"),
        .init(title: "Allow Apple input on this Mac", section: .devices, keywords: "magic trackpad multitouch permission", anchor: "devices.apple-input"),

        .init(title: "HUD tiles", section: .hud, keywords: "launcher starburst layers favorites tile hold shortcut layout edit", hudFocus: .hud),
        .init(title: "Default taps", section: .hud, keywords: "tap gestures click double triple two-finger enable actions", hudFocus: .defaultTaps),
        .init(title: "Share tap and swipe actions across devices", section: .hud, keywords: "apple navigator same gestures customize", hudFocus: .defaultTaps),
        .init(title: "Swipe directions", section: .hud, keywords: "natural reverse invert navigation", hudFocus: .swipes),
        .init(title: "Tap calibration", section: .hud, keywords: "double-tap speed timing sensitivity threshold recognition", hudFocus: .calibration)
    ] + ExplorerReservedGroup.allCases.map {
        .init(title: $0.title + " HUD", section: .hud, keywords: "built-in default " + $0.summary, hudFocus: .builtInDefault($0))
    } + [
        .init(title: "Actions and macros", section: .actions, keywords: "keystrokes websites bookmarks commands voice keywords vocabulary import"),
        .init(title: "Gestures and hotkeys", section: .actions, keywords: "shortcuts keybindings keyboard assignments conflicts"),
        .init(title: "App overrides", section: .actions, keywords: "per-app application settings chrome back forward"),

        .init(title: "Voice provider", section: .voice, keywords: "openai openrouter speech transcription", anchor: "voice.provider"),
        .init(title: "Microphone", section: .voice, keywords: "audio input device", anchor: "voice.microphone"),
        .init(title: "Start listening when HUD opens", section: .voice, keywords: "auto start microphone", anchor: "voice.auto-start"),
        .init(title: "Auto-select", section: .voice, keywords: "run best match confirm", anchor: "voice.auto-select"),
        .init(title: "Temporary intention", section: .voice, keywords: "focus goal reminder", anchor: "voice.intention"),

        .init(title: "Cursor speed", section: .pointer, keywords: "pointer acceleration curve sensitivity tracking mouse", anchor: "pointer.cursor", pointerDevice: .navigator),
        .init(title: "Scroll speed", section: .pointer, keywords: "scrolling curve acceleration", anchor: "pointer.scroll", pointerDevice: .navigator),
        .init(title: "Invert scrolling", section: .pointer, keywords: "natural reverse direction horizontal vertical", anchor: "pointer.invert", pointerDevice: .navigator),
        .init(title: "After-scroll coasting", section: .pointer, keywords: "kinetic momentum inertia glide", anchor: "pointer.coast", pointerDevice: .navigator),
        .init(title: "Keyboard drag shortcut", section: .pointer, keywords: "dragging hold hotkey", anchor: "pointer.drag-shortcut", pointerDevice: .navigator),
        .init(title: "Tap and hold to drag", section: .pointer, keywords: "dragging touch re-grip window", anchor: "pointer.drag-touch", pointerDevice: .navigator),
        .init(title: "Click and layer keys", section: .pointer, keywords: "keyboard shortcut hotkey click double-click cursor precision activate switch", anchor: "pointer.keys"),
        .init(title: "macOS trackpad settings", section: .pointer, keywords: "apple system settings accessibility pointer control", anchor: "pointer.macos", pointerDevice: .apple),

        .init(title: "Enable Rota", section: .general, keywords: "turn on off pause disable", anchor: "general.enable"),
        .init(title: "Launch at login", section: .general, keywords: "startup start open automatically", anchor: "general.login"),
        .init(title: "Reconnect Navigator", section: .general, keywords: "status connection restart device not working", anchor: "general.reconnect"),
        .init(title: "Permissions", section: .general, keywords: "accessibility input monitoring set up this mac privacy security", anchor: "general.setup"),
        .init(title: "Welcome tour", section: .general, keywords: "onboarding help tutorial introduction", anchor: "general.setup"),
        .init(title: "Search Chrome history", section: .general, keywords: "launcher browser pages", anchor: "general.chrome-history"),
        .init(title: "Application index", section: .general, keywords: "reindex apps missing refresh launcher", anchor: "general.app-index"),
        .init(title: "Agents (MCP)", section: .general, keywords: "ai claude local api automation", anchor: "general.mcp"),
        .init(title: "Uninstall Rota", section: .general, keywords: "remove delete app data", anchor: "general.uninstall"),

        .init(title: "Sync", section: .sync, keywords: "cloud account sign in password local file git encrypted", anchor: "sync.home"),
        .init(title: "API keys", section: .sync, keywords: "openai openrouter token secret", anchor: "sync.home"),
        .init(title: "Load or save settings", section: .sync, keywords: "yaml export import backup copy paste file undo restore", anchor: "sync.configuration"),
        .init(title: "Restore defaults", section: .sync, keywords: "reset factory", anchor: "sync.configuration")
    ]

    /// Every typed word must begin a word of the title, page or keywords. Title
    /// matches come first; ties keep page order.
    static func search(_ query: String) -> [SettingsDestination] {
        let terms = words(query)
        guard !terms.isEmpty else { return [] }
        let phrase = terms.joined(separator: " ")
        return all.enumerated().compactMap { index, item -> (Int, Int, SettingsDestination)? in
            let title = words(item.title), other = words(item.section.rawValue + " " + item.keywords)
            var score = title.joined(separator: " ").hasPrefix(phrase) ? 0 : 1
            for term in terms {
                if title.contains(where: { $0.hasPrefix(term) }) { continue }
                guard other.contains(where: { $0.hasPrefix(term) }) else { return nil }
                score += 1
            }
            return (score, index, item)
        }
        .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

private struct SettingsHighlightKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    /// The anchor that settings search just jumped to.
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: String
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        let lit = highlight == id
        content
            .background {
                RoundedRectangle(cornerRadius: RotaTokens.Radius.l, style: .continuous)
                    .fill(RotaTokens.accent.opacity(lit ? 0.22 : 0)).padding(-RotaTokens.Space.s)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: lit)
            }
            .id(id)
    }
}
extension View {
    /// Marks a control that settings search can scroll to and highlight.
    func settingsAnchor(_ id: String) -> some View { modifier(SettingsAnchor(id: id)) }
}

struct ApplicationIndexCard: View {
    @ObservedObject private var index = VoiceApplicationIndex.shared
    var body: some View {
        RotaCard("Application index", systemImage: "square.grid.2x2",
                 subtitle: "Installed apps for search, voice and app pickers. Refreshes automatically.") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if index.isRefreshing {
                        ProgressView().controlSize(.small)
                        Text("Indexing applications…")
                    } else {
                        Text("\(index.applications.count) applications")
                    }
                    Spacer()
                    Button("Reindex now") { Task { await index.refresh(force: true) } }
                        .disabled(index.isRefreshing)
                }
                if let date = index.lastRefreshedAt {
                    Text("Last indexed \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = index.refreshError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = index.observationError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await index.load() }
    }
}

struct VoiceModeSettingsView: View {
    @ObservedObject var store: SettingsStore
    @AppStorage(LauncherVoiceProvider.preferenceKey) private var localProvider = LauncherVoiceProvider.openRouter.rawValue
    @ObservedObject var intentionStore: TemporaryIntentionStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
        RotaCard("Action matching", systemImage: "waveform") {
            VStack(alignment: .leading, spacing: 12) {
                RotaSelect("Voice provider", selection: $localProvider,
                    options: LauncherVoiceProvider.allCases.map { RotaOption($0.label, value: $0.rawValue) })
                    .accessibilityIdentifier("voice-provider").settingsAnchor("voice.provider")
                VoiceInputDeviceSelect().settingsAnchor("voice.microphone")
                Text("OpenAI turns speech into text, which searches local apps and menus; press Return to run the selected action. OpenRouter sends audio to OpenRouter / xAI, and text plus action names to Jev. Rota never saves audio or transcripts.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Start listening when HUD opens", isOn: Binding(
                    get: { store.settings.appExplorer?.resolvedVoiceAutoStart ?? false },
                    set: { enabled in
                        var settings = store.settings.appExplorer ?? AppExplorerSettings()
                        settings.voiceAutoStart = enabled
                        store.settings.appExplorer = settings
                    }))
                    .accessibilityIdentifier("voice-auto-start").settingsAnchor("voice.auto-start")
                Text("Turns on the microphone each time the main HUD opens.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Auto-select", isOn: Binding(
                    get: { store.settings.appExplorer?.resolvedVoiceAutoSelect ?? true },
                    set: { enabled in
                        var settings = store.settings.appExplorer ?? AppExplorerSettings()
                        settings.voiceAutoSelect = enabled
                        store.settings.appExplorer = settings
                    }))
                    .accessibilityIdentifier("voice-auto-select").settingsAnchor("voice.auto-select")
                Text("OpenRouter only. Shows the top matches, then runs the best one after a moment; swipe left or press Escape to cancel, or swipe to another match. When off, you always choose from the top three.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Assign Activate voice mode and edit voice keywords in Actions.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        RotaCard("Temporary intention", systemImage: "scope") {
            TemporaryIntentionControl(store: intentionStore)
        }.settingsAnchor("voice.intention")
        }
        .font(.system(size: 12))
        .accessibilityIdentifier("voice-mode-settings")
    }
}

struct ProfileNameEditor: View {
    @State var name: String
    var onSave: (String) -> Bool
    var onCancel: () -> Void
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !trimmedName.isEmpty && trimmedName.count <= 80 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename profile").font(.headline)
            TextField("Profile name", text: $name)
                .textFieldStyle(.roundedBorder).focused($nameFocused)
                .accessibilityIdentifier("profile-name-field")
            Text("Names can contain up to 80 characters. Your devices, layers, HUD and other settings stay unchanged.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if trimmedName.count > 80 {
                Text("Use 80 characters or fewer.").font(.caption).foregroundStyle(.red)
            }
            if saveFailed {
                Text("This profile is no longer available. Cancel and select a profile again.")
                    .font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { saveFailed = !onSave(trimmedName) }
                    .keyboardShortcut(.defaultAction).disabled(!valid)
                    .buttonStyle(.rotaPrimary)
            }
        }.padding(24).frame(width: 380)
            .onAppear { nameFocused = true }
    }
}

struct ContentView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var hid: NavigatorHIDManager
    @ObservedObject var sync: SettingsSync
    @ObservedObject var intentionStore: TemporaryIntentionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: SettingsSection
    @State private var actionDevice: GestureDevice = .apple
    @State private var pointerDevice: GestureDevice = .navigator
    @State private var keyLayerID: UInt32?
    @State private var renamingProfile: ConfigurationProfile?
    @State private var deletingProfile: ConfigurationProfile?
    /// Persisted, user-controlled sidebar state (toggle button or ⌃⌘S).
    @AppStorage("settings.sidebarCollapsed") private var sidebarCollapsed = false
    /// The pane the HUD page opens on; a new visit number rebuilds the page there.
    @State private var hudFocus: HUDWorkspaceFocus?
    @State private var hudVisit = 0
    @State private var query = ""
    @State private var results: [SettingsDestination] = []
    @State private var highlightedResult = 0
    /// Shows the full sidebar while searching from the icon rail, without changing the saved choice.
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var pendingAnchor: String?
    @State private var highlightedAnchor: String?
    private var iconRail: Bool { sidebarCollapsed && !searching }

    private var editingAppleActions: Bool { selection == .hud && actionDevice == .apple && !store.settings.resolvedDevices.shareTapActions }

    init(store: SettingsStore, hid: NavigatorHIDManager, sync: SettingsSync,
         initialSection: String = "HUD", initialDevice: GestureDevice = .apple,
         intentionStore: TemporaryIntentionStore = .shared) {
        self.store = store; self.hid = hid; self.sync = sync
        self.intentionStore = intentionStore
        _selection = State(initialValue: initialSection == "Calibration" ? .hud : SettingsSection.named(initialSection))
        _hudFocus = State(initialValue: initialSection == "Window Manager" ? .builtInDefault(.windowManager)
            : initialSection == "Calibration" ? .calibration : nil)
        _actionDevice = State(initialValue: initialDevice)
        _pointerDevice = State(initialValue: .navigator)   // Pointer motion controls are Navigator-specific.
    }

    private var settingsLayout: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                page
            }
            Spacer(minLength: 0)
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toggleStyle(.rotaCheckbox)
        .buttonStyle(.rotaSecondary)
        .tint(.primary)
        .environment(\.hotkeyDictionary, store.settings.resolvedHotkeyDictionary)
        .environment(\.actionPickerMacroTools, ActionPickerMacroTools.live(store: store))
        .environment(\.hudActionLayers, store.settings.appExplorer?.holdLayers ?? [])
        .environment(\.hudActionDestinations, store.settings.appExplorer?.hudActionDestinations() ?? [])
        // The HUD workspace needs room for its list, canvas and inspector.
        .frame(minWidth: selection == .hud ? 1100 : 860, idealWidth: selection == .hud ? 1220 : 940, maxWidth: .infinity,
               minHeight: 680, idealHeight: 740, maxHeight: .infinity)
    }

    private var profileEditingContent: some View {
        settingsLayout
        .sheet(item: $renamingProfile) { profile in
            ProfileNameEditor(name: profile.name, onSave: { name in
                guard store.renameConfiguration(name, for: profile.id) else { return false }
                renamingProfile = nil
                return true
            }, onCancel: { renamingProfile = nil })
        }
        .confirmationDialog("Delete profile “\(deletingProfile?.name ?? "")”?",
            isPresented: Binding(get: { deletingProfile != nil }, set: { if !$0 { deletingProfile = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Profile", role: .destructive) {
                if let id = deletingProfile?.id { deleteProfile(id) }
                deletingProfile = nil
            }
            Button("Cancel", role: .cancel) { deletingProfile = nil }
        } message: {
            Text("Its devices, layers, HUD and shortcuts are removed. Other profiles are unchanged.")
        }
    }

    var body: some View {
        profileEditingContent
        .sheet(item: Binding(get: { hid.calibrationSession }, set: { value in
            if value == nil { hid.endCalibration() }
        })) { session in
            GestureCalibrationView(session: session,
                onApply: { hid.applyCalibration() }, onCancel: { hid.endCalibration() })
                .onDisappear { hid.endCalibration() }
        }
        .onDisappear { hid.endCalibration() }
        .onReceive(NotificationCenter.default.publisher(for: .openHUDSettingsRequested)) { _ in
            select(.hud)
            HUDSettingsNavigation.pending = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hid.endCalibration()
        }
        .onAppear {
            if HUDSettingsNavigation.pending {
                select(.hud)
                HUDSettingsNavigation.pending = false
            }
            DispatchQueue.main.async {
                store.recenterSliderBaselines(revision: 6)
            }
        }
    }

    private var header: some View {
        HStack(spacing: RotaTokens.Space.l) {
            Button {
                if reduceMotion { sidebarCollapsed.toggle() }
                else { withAnimation(.snappy(duration: 0.22)) { sidebarCollapsed.toggle() } }
            } label: {
                Label(sidebarCollapsed ? "Show sidebar" : "Hide sidebar", systemImage: "sidebar.left")
            }
            .buttonStyle(.rotaIcon)
            .keyboardShortcut("s", modifiers: [.control, .command])
            .help(sidebarCollapsed ? "Show sidebar (⌃⌘S)" : "Hide sidebar (⌃⌘S)")
            .accessibilityIdentifier("toggle-sidebar")
            VStack(alignment: .leading, spacing: 2) {
                Text("ROTA").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(2).foregroundStyle(.secondary)
                Text(selection.rawValue)
                    .font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("settings-header-title")
            }
            Spacer()
            RotaProfileSwitcher(profiles: store.configurationProfiles, activeID: store.activeConfigurationID,
                onSelect: { switchProfile($0) },
                onAdd: { switchProfile(nil, fresh: true) },
                onRename: { renamingProfile = store.configurationProfiles.first { $0.id == store.activeConfigurationID } },
                onDuplicate: { switchProfile(nil) },
                onDelete: { deletingProfile = store.configurationProfiles.first { $0.id == store.activeConfigurationID } })
        }
        .padding(.horizontal, RotaTokens.Space.l + 2).padding(.vertical, RotaTokens.Space.xl)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: RotaTokens.Space.xxs + 1) {
            searchField.padding(.bottom, RotaTokens.Space.s)
            if query.isEmpty {
                sidebarHeading("Profile")
                ForEach(SettingsSection.allCases) { section in
                    if section == .general { sidebarHeading("App").padding(.top, RotaTokens.Space.m) }
                    sidebarRow(section)
                }
                Spacer()
            } else {
                searchResults
            }
            SidebarUpdateButton(collapsed: iconRail)
        }
        .padding(iconRail ? RotaTokens.Space.m : RotaTokens.Space.l).padding(.top, RotaTokens.Space.xs)
        .frame(width: iconRail ? 56 : 196)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.4))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    @ViewBuilder private func sidebarHeading(_ title: String) -> some View {
        if iconRail {
            if title == "App" { Divider() }
        } else {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.horizontal, RotaTokens.Space.m + 2).padding(.bottom, RotaTokens.Space.xxs)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func sidebarRow(_ section: SettingsSection) -> some View {
        let selected = selection == section
        let number = SettingsSection.allCases.firstIndex(of: section)! + 1
        return Button { select(section) } label: {
            HStack(spacing: RotaTokens.Space.m + 1) {
                Image(systemName: section.symbol)
                    .font(.system(size: iconRail ? 14 : 12.5, weight: .medium))
                    .foregroundStyle(selected ? RotaTokens.accent : Color.secondary)
                    .frame(width: 18)
                if !iconRail {
                    Text(section.rawValue).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .frame(maxWidth: .infinity, alignment: iconRail ? .center : .leading)
            .padding(.horizontal, iconRail ? 0 : RotaTokens.Space.m + 2).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: RotaTokens.Radius.m + 1, style: .continuous)
                .fill(selected ? RotaTokens.accent.opacity(0.14) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(section.rawValue) (⌘\(number))")
        .accessibilityLabel(section.rawValue)
        .accessibilityIdentifier("settings-section-\(section.rawValue)")
    }

    // MARK: Search

    @ViewBuilder private var searchField: some View {
        if iconRail {
            searchButton.buttonStyle(.rotaIcon).frame(maxWidth: .infinity)
        } else {
            HStack(spacing: RotaTokens.Space.s) {
                searchButton.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                TextField("Search settings", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit(openHighlightedResult)
                    .onKeyPress(.downArrow) { moveHighlight(1) }
                    .onKeyPress(.upArrow) { moveHighlight(-1) }
                    .onKeyPress(.escape) { endSearch(); return .handled }
                    .accessibilityIdentifier("settings-search")
                if !query.isEmpty {
                    Button { query = "" } label: { Label("Clear search", systemImage: "xmark.circle.fill") }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, RotaTokens.Space.m)
            .frame(height: RotaTokens.controlHeight(.regular))
            .background(RotaControlChrome(active: searchFocused))
            .onChange(of: query) { _, query in
                results = SettingsDestination.search(query)
                highlightedResult = 0
            }
            .onChange(of: searchFocused) { _, focused in if !focused && query.isEmpty { searching = false } }
        }
    }

    private var searchButton: some View {
        Button {
            searching = true
            DispatchQueue.main.async { searchFocused = true }   // The field may only now be appearing.
        } label: { Label("Search settings", systemImage: "magnifyingglass") }
            .keyboardShortcut("f", modifiers: .command)
            .help("Search settings (⌘F)")
            .accessibilityIdentifier("settings-search-button")
    }

    private var searchResults: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: RotaTokens.Space.xxs) {
                    if results.isEmpty {
                        Text("No matching settings").font(.system(size: 12)).foregroundStyle(.secondary)
                            .padding(RotaTokens.Space.m)
                            .accessibilityIdentifier("settings-search-empty")
                    }
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                        let lit = index == highlightedResult
                        Button { open(item) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 12.5)).multilineTextAlignment(.leading)
                                Text(item.section.rawValue).font(.system(size: 10.5)).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, RotaTokens.Space.m).padding(.vertical, RotaTokens.Space.xs + 1)
                            .background(RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous)
                                .fill(lit ? RotaTokens.accent.opacity(0.14) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { highlightedResult = index } }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(lit ? [.isButton, .isSelected] : .isButton)
                        .accessibilityLabel("\(item.title), \(item.section.rawValue)")
                        .accessibilityAction { open(item) }
                        .accessibilityIdentifier("settings-search-result-\(item.id)")
                    }
                }
            }
            .onChange(of: highlightedResult) { _, index in
                if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func moveHighlight(_ delta: Int) -> KeyPress.Result {
        guard !results.isEmpty else { return .ignored }
        highlightedResult = min(max(highlightedResult + delta, 0), results.count - 1)
        return .handled
    }

    private func openHighlightedResult() {
        if results.indices.contains(highlightedResult) { open(results[highlightedResult]) }
    }

    private func endSearch() {
        query = ""
        searchFocused = false
        searching = false
    }

    private func select(_ section: SettingsSection) {
        if section != selection { hudFocus = nil }
        pendingAnchor = nil
        highlightedAnchor = nil
        selection = section
        endSearch()
    }

    private func open(_ item: SettingsDestination) {
        select(item.section)
        if let focus = item.hudFocus { hudFocus = focus; hudVisit += 1 }
        if let device = item.pointerDevice { pointerDevice = device }
        pendingAnchor = item.anchor
        AccessibilityNotification.Announcement("\(item.title), \(item.section.rawValue)").post()
    }

    private var page: some View {
        Group {
            if selection == .hud {
                hudAndTapSettings
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id("\(store.activeConfigurationID)#\(hudVisit)")
            } else {
                GeometryReader { viewport in
                ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 20) {
                        Text(pageSubtitle)
                            .font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings-page-heading")
                        pageContent
                    }
                    .frame(width: pageWidth(viewport.size.width - 44), alignment: .leading).padding(22)
                    .environment(\.actionsTableHeight, max(520, viewport.size.height - 240))
                    .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
                    .environment(\.settingsHighlight, highlightedAnchor)
                    .id(store.activeConfigurationID)
                }
                // Each page starts at its top instead of the previous page's scroll offset.
                .onChange(of: selection) { proxy.scrollTo(store.activeConfigurationID, anchor: .topLeading) }
                .task(id: pendingAnchor) {
                    guard let anchor = pendingAnchor else { return }
                    // The page may have been built in this same update; scroll once it has a layout.
                    try? await Task.sleep(for: .milliseconds(30))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(anchor, anchor: .center)
                    highlightedAnchor = anchor
                    pendingAnchor = nil
                }
                .task(id: highlightedAnchor) {
                    guard highlightedAnchor != nil else { return }
                    try? await Task.sleep(for: .seconds(1.6))
                    if !Task.isCancelled { highlightedAnchor = nil }
                }
                }
                }
            }
        }
        .background {
            if selection == .hud {
                ExplorerSettingsBackdrop(theme: store.settings.appExplorer?.resolvedTheme ?? .starburstAir)
            }
        }
    }

    /// Reading pages follow the window up to a comfortable width; the Actions table keeps growing.
    private func pageWidth(_ available: CGFloat) -> CGFloat {
        switch selection {
        case .actions: return max(708, available)
        case .pointer: return min(708, max(660, available))   // Two fixed-width curve editors.
        default: return min(708, max(600, available))
        }
    }

    private var pageSubtitle: String {
        switch selection {
        case .sync: return "Keep settings and API keys in the cloud (encrypted) or in a local settings.yaml you can put in git."
        case .general: return "These settings apply to every profile unless noted."
        case .pointer: return "Settings for \(store.activeConfigurationName), shared by all its layers."
        default: return "Settings for \(store.activeConfigurationName)"
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch selection {
        case .general: general
        case .sync:
            SyncSettingsView(sync: sync).settingsAnchor("sync.home")
            ConfigurationSettingsView(sync: sync).settingsAnchor("sync.configuration")
        case .devices: devices
        case .hud: EmptyView()   // Laid out by `page`, outside the scroll view.
        case .actions: HotkeyOrganizerView(store: store)
        case .voice: VoiceModeSettingsView(store: store, intentionStore: intentionStore)
        case .pointer: pointerSettings
        }
    }

    private var hudAndTapSettings: some View {
        HUDSettingsView(store: store, initialFocus: hudFocus,
                        defaultTaps: { AnyView(defaultTapSettings.accessibilityIdentifier("default-tap-settings")) },
                        calibration: { AnyView(CalibrationSettingsView(store: store, hid: hid, initialDevice: actionDevice)) })
    }

    private var defaultTapSettings: some View {
            RotaCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Default").font(.headline)
                            Text("Used whenever no HUD layer is active. This base layer has no on-screen HUD.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label("Tap layer", systemImage: "hand.tap")
                            .font(.caption.weight(.semibold)).foregroundStyle(.teal)
                    }
                    Divider()
                    Toggle("Share tap and swipe actions across devices", isOn: deviceBinding(\.shareTapActions))
                        .accessibilityIdentifier("share-tap-actions")
                    if !store.settings.resolvedDevices.shareTapActions {
                        HStack(spacing: 8) {
                            Text("Edit actions for")
                            RotaSegmented("Edit actions for", selection: $actionDevice, values: GestureDevice.allCases) { $0.title }
                        }
                    } else {
                        Label("One set of actions for Navigator and Apple trackpads", systemImage: "link")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    gestures(store.defaultProfileID)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
    }

    private var footer: some View {
        HStack {
            Text("\(store.activeConfigurationName)  /  \(store.activeProfileName)")
            Spacer()
            Text(AppVersion.display)
                .help(AppVersion.buildDetails)
                .accessibilityIdentifier("rota-settings-version")
            Text("Changes save automatically")
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 24).padding(.vertical, 12)
    }

    private func columnSlider(_ title: String, value: Binding<Double>, scale: SettingsScale) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            profileSlider(title, name: "", value: value, scale: scale)
        }
    }

    private func profileSlider(_ title: String, name: String, value: Binding<Double>, scale: SettingsScale) -> some View {
        let percentage = Binding(get: { scale.percentage(for: value.wrappedValue) }, set: {
            value.wrappedValue = scale.value(for: $0.rounded())
        })
        return HStack(spacing: 10) {
            Slider(value: percentage, in: 0...100)
                .accessibilityLabel("\(name) \(title)")
            TextField(title, value: percentage, format: .number.precision(.fractionLength(0)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 52)
                .accessibilityLabel("\(name) \(title) value")
        }.frame(width: 270)
    }

    private var pointerBinding: Binding<MotionProfile> {
        Binding(get: { store.activeProfile }, set: { store.updatePointerMotion($0) })
    }

    private var pointerSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            RotaSegmented("Device", selection: $pointerDevice, options: [
                RotaOption("ZSA Navigator", value: GestureDevice.navigator, systemImage: "computermouse"),
                RotaOption("macOS Trackpad", value: GestureDevice.apple, systemImage: "rectangle.and.hand.point.up.left")])
                .accessibilityIdentifier("pointer-device-picker")
            if pointerDevice == .navigator {
                navigatorPointerSettings.id(store.activeConfigurationID) // Preset Undo stays in its profile.
                    .accessibilityIdentifier("pointer-pane-navigator")
            } else {
                macOSPointerSettings.accessibilityIdentifier("pointer-pane-macos")
            }
            clickAndLayerKeys
        }.font(.system(size: 12))
    }

    /// Keyboard keys that click, and keys that switch layers.
    private var clickAndLayerKeys: some View {
        let layer = store.profiles.first { $0.id == keyLayerID } ?? store.profiles.first { $0.id == store.defaultProfileID } ?? store.profiles[0]
        let isDefault = layer.id == store.defaultProfileID
        return pointerWideCard("Click and layer keys", icon: "keyboard") {
            VStack(alignment: .leading, spacing: 14) {
                if store.profiles.count > 1 {
                    RotaSelect("Layer", selection: Binding(get: { layer.id }, set: { keyLayerID = $0 }),
                        options: store.profiles.map { RotaOption($0.name, value: $0.id) })
                        .accessibilityIdentifier("pointer-keys-layer")
                    if !isDefault { ShortcutEditor(profile: "Switch to \(layer.name)", profileID: layer.id) }
                }
                if isDefault || (store.settings.customTapProfiles ?? []).contains(layer.id) {
                    ShortcutEditor(showBehavior: false, actionIndex: 0, showError: false, profileID: layer.id)
                    ShortcutEditor(showBehavior: false, actionIndex: 1, showError: store.profiles.count < 2 || isDefault, profileID: layer.id)
                } else {
                    Text("Click keys follow the default layer.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.settingsAnchor("pointer.keys")
    }

    private var navigatorPointerSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                pointerCard("Pointer", icon: "cursorarrow.motionlines") {
                    MotionCurveEditor(curve: Binding(get: { store.activeProfile.resolvedCursorResponse }, set: { curve in
                        var motion = store.activeProfile
                        motion.cursorResponse = curve.sanitized
                        store.updatePointerMotion(motion)
                    }), telemetry: store.cursorTelemetry, profileID: store.activeProfileID, isActive: true)
                }.settingsAnchor("pointer.cursor")
                pointerCard("Scrolling", icon: "arrow.up.and.down") {
                    ScrollCurveEditor(profile: pointerBinding).settingsAnchor("pointer.scroll")
                    Divider()
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Invert horizontal", isOn: pointerBinding.invertScrollX)
                        Toggle("Invert vertical", isOn: pointerBinding.invertScrollY)
                    }.settingsAnchor("pointer.invert")
                    Toggle("After-scroll coasting", isOn: pointerBinding.kineticScroll).settingsAnchor("pointer.coast")
                    columnSlider("Coast coefficient", value: pointerBinding.kineticDecay,
                        scale: .centered(minimum: 0, maximum: ProfileMaximum.coastCoefficient,
                                         baseline: store.settings.resolvedPointerCoastBaseline))
                        .disabled(!store.activeProfile.kineticScroll)
                    Text("After lift-off, speed decays exponentially. 0 stops immediately; 100 keeps gliding until you touch again or turn it off.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            pointerWideCard("Dragging", icon: "hand.draw") { navigatorDragging }
        }
    }

    private var macOSPointerSettings: some View {
        pointerWideCard("macOS Trackpad", icon: "rectangle.and.hand.point.up.left") {
            Text("macOS owns pointer motion, scrolling and dragging for built-in and Magic Trackpads. These machine-wide settings are not stored in Rota profiles.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Trackpad Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!)
                }
                Button("Open Accessibility Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess")!)
                }
            }
            Text("For native dragging: Accessibility → Pointer Control → Trackpad Options. Tap and swipe actions are configured in HUD.")
                .font(.caption).foregroundStyle(.secondary)
        }.settingsAnchor("pointer.macos")
    }

    private func pointerWideCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        RotaCard(title, systemImage: icon) {
            VStack(alignment: .leading, spacing: 14) { content() }
        }
    }

    private func pointerCard<Content: View>(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        RotaCard(title, systemImage: icon) {
            VStack(alignment: .leading, spacing: 14) { content() }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func gestures(_ id: UInt32) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if editingAppleActions {
                Toggle("Customize Apple actions", isOn: Binding(get: {
                    store.settings.devices?.appleLayerGestures?[id] != nil
                }, set: { enabled in
                    store.updateAppleGestures(enabled ? store.settings.effectiveGestures(for: id) : nil, for: id)
                }))
                if store.settings.devices?.appleLayerGestures?[id] == nil {
                    Text("Uses this layer’s shared actions. Enable customization to override them on Apple trackpads.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !editingAppleActions || store.settings.devices?.appleLayerGestures?[id] != nil {
                Toggle("Enable tap actions", isOn: gesture(id, \.tapToClick))
                LayerActionAssignmentsEditor(gestures: gestureBinding(id),
                    globalBindings: Binding(get: { store.settings.actionBindings ?? [] }, set: { updated in
                        guard updated.isValidBindings(global: true) else { return }
                        store.settings.actionBindings = updated
                    }), resolveGestures: { store.settings.applyingActionBindings(to: $0) })
                Text("Double and triple taps replace shorter tap actions. Triple taps use the double-tap delay between taps; enabling them delays double-tap actions while waiting for a third tap.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Tune tap timing, movement thresholds, and all tap + swipe families under Taps & swipes › Calibration.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
    }

    private var navigatorDragging: some View {
        let dragging = Binding(get: { store.navigatorDragging }, set: { store.updateNavigatorDragging($0) })
        return VStack(alignment: .leading, spacing: 12) {
            ShortcutEditor(showBehavior: false, showError: false, editProfileDragShortcut: true).settingsAnchor("pointer.drag-shortcut")
            Text("Hold the shortcut and move the cursor to drag. Release the key to drop. You can lift and reposition your finger while holding the shortcut.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Tap, then touch and hold to drag", isOn: dragging.touchAndHoldDrag).settingsAnchor("pointer.drag-touch")
            Text("The second touch can land anywhere on the trackpad. You have at least 400 ms to touch again, then hold or move to drag. Lift to drop. This works in layers whose one-finger tap is Left click.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Allow re-grip while dragging", isOn: dragging.dragRegrip)
            columnSlider("Re-grip window", value: dragging.dragRegripWindow,
                scale: .centered(minimum: 0, maximum: ProfileMaximum.regripWindow,
                                 baseline: store.settings.resolvedNavigatorRegripBaseline))
                .disabled(!store.navigatorDragging.dragRegrip)
        }
        .font(.system(size: 12))
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            RotaCard("Rota", systemImage: "power") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Enable Rota", isOn: enabledBinding).toggleStyle(.rotaSwitch).settingsAnchor("general.enable")
                    Toggle("Launch at login", isOn: launchAtLoginBinding).toggleStyle(.rotaSwitch).settingsAnchor("general.login")
                    Divider()
                    HStack {
                        Text("Navigator")
                        Text(statusText).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reconnect") { hid.stop(); if store.settings.enabled { hid.start() } }
                    }.settingsAnchor("general.reconnect")
                    Text("Quit ZSA’s own Navigator app before using Rota with a Navigator.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            RotaCard("Setup and permissions", systemImage: "hand.raised") {
                HStack(spacing: 8) {
                    Button("Set up this Mac…") { hid.presentOnboarding() }
                        .accessibilityIdentifier("open-accessibility-setup")
                    Button("Input Monitoring…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                    }.help("Open Input Monitoring in System Settings")
                    Button("Welcome tour…") { OnboardingController.shared.present() }
                        .accessibilityIdentifier("show-welcome-tour")
                }
            }.settingsAnchor("general.setup")
            RotaCard("Launcher", systemImage: "magnifyingglass") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Search Chrome history", isOn: searchChromeHistoryBinding).toggleStyle(.rotaSwitch)
                        .accessibilityIdentifier("search-chrome-history")
                    Text("Adds your 3,000 most recent Chrome pages when you type in the HUD. Rota reads a local copy of Chrome’s History file only while this is on, and never syncs it. Saved per profile.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.settingsAnchor("general.chrome-history")
            ApplicationIndexCard().settingsAnchor("general.app-index")
            MCPSettingsCard().settingsAnchor("general.mcp")
            UninstallSettingsCard(stopDevices: { hid.stop() }).settingsAnchor("general.uninstall")
        }
        .font(.system(size: 12))
    }

    private func gestureBinding(_ id: UInt32) -> Binding<ProfileGestures> {
        Binding(get: { editableGestures(id) }, set: { updateEditableGestures($0, for: id) })
    }

    private func editableGestures(_ id: UInt32) -> ProfileGestures {
        editingAppleActions ? store.gestures(for: id, device: .apple) : store.settings.gestures(for: id)
    }

    private func updateEditableGestures(_ value: ProfileGestures, for id: UInt32) {
        if editingAppleActions { store.updateAppleGestures(value, for: id) }
        else { store.updateGestures(value, for: id) }
    }

    private func deleteProfile(_ id: String) {
        NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
        hid.stop()
        store.deleteConfiguration(id)
        actionDevice = .navigator
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
            if store.settings.enabled { hid.start() }
        }
    }

    private func switchProfile(_ id: String?, fresh: Bool = false) {
        NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
        let before = store.settings
        if let id { store.selectConfiguration(id) } else { store.addConfiguration(fresh: fresh) }
        actionDevice = .apple
        // Same devices on both profiles: keep the trackpad open and only reset
        // gesture state. Otherwise reopen the devices for the new settings.
        // The light reload re-reads Apple input settings itself, so the Navigator
        // only needs reopening when its own enablement changes.
        let sameDevices = before.enabled == store.settings.enabled
            && before.resolvedDevices.navigatorEnabled == store.settings.resolvedDevices.navigatorEnabled
        if sameDevices && store.settings.enabled {
            hid.reloadProfile()
            DispatchQueue.main.async { NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil) }
        } else {
            hid.stop()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
                if store.settings.enabled { hid.start() }
            }
        }
    }

    private func deviceBinding(_ key: WritableKeyPath<ProfileDevices, Bool>) -> Binding<Bool> {
        Binding(get: { store.settings.resolvedDevices[keyPath: key] }, set: { enabled in
            hid.stop()
            var devices = store.settings.resolvedDevices
            devices[keyPath: key] = enabled
            store.settings.devices = devices
            if store.settings.enabled { hid.start() }
        })
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 18) {
            RotaCard("ZSA Navigator", systemImage: "computermouse") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Use ZSA Navigator", isOn: deviceBinding(\.navigatorEnabled)).toggleStyle(.rotaSwitch).settingsAnchor("devices.navigator")
                    Text("Cursor, scrolling, tap actions, layers and Explorer. When off, Rota releases the Navigator driver.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    DeviceDiagnosticsButton(store: store, hid: hid).settingsAnchor("devices.diagnostics")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            RotaCard("Apple trackpads", systemImage: "rectangle.and.hand.point.up.left") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Use Apple trackpad actions", isOn: deviceBinding(\.appleEnabled)).toggleStyle(.rotaSwitch).settingsAnchor("devices.apple")
                    Text("Built-in and Magic Trackpads. Tap actions require two nearby fingers landing together and lifting quickly without sliding. Typing briefly blocks activation. Native pointer and scrolling remain controlled by macOS.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow Apple input on this Mac", isOn: Binding(get: { hid.appleTrackpadEnabled }, set: { hid.setAppleTrackpadEnabled($0) }))
                        .settingsAnchor("devices.apple-input")
                    Text(hid.appleTrackpadStatus).font(.caption).foregroundStyle(.secondary)
                    Text("Experimental private macOS touch interface. Clicks take priority over touch actions. The pointer pauses only while an Apple-controlled HUD is active.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Tap and swipe actions, and sharing them across devices, are under HUD › Default taps") {
                select(.hud); hudFocus = .defaultTaps; hudVisit += 1
            }
            .buttonStyle(.rotaLink).font(.callout)
            .accessibilityIdentifier("open-default-taps")
        }
    }

    private func gesture<Value>(_ id: UInt32, _ keyPath: WritableKeyPath<GestureSettings, Value>) -> Binding<Value> {
        gestureBinding(id).gestures[dynamicMember: keyPath]
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { store.settings.enabled }, set: { enabled in
            store.settings.enabled = enabled
            enabled ? hid.start() : hid.stop()
        })
    }

    /// The one entry point for Chrome history search; the index stops reading
    /// the History file as soon as this is off.
    private var searchChromeHistoryBinding: Binding<Bool> {
        Binding(get: { store.settings.resolvedSearchChromeHistory }, set: { enabled in
            store.settings.searchChromeHistory = enabled ? true : nil
            Task { await ChromeHistoryIndex.shared.setEnabled(enabled) }
        })
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(get: { store.settings.launchAtLogin }, set: { enabled in
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                store.settings.launchAtLogin = enabled
            } catch {
                store.settings.launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        })
    }

    private var statusText: String {
        switch hid.state {
        case .stopped: return "Stopped"
        case .looking: return "Looking for ZSA trackpad…"
        case .connected(let name): return "Connected to \(name)"
        case .error(let message): return message
        }
    }
}

struct ShortcutEditor: View {
    @ObservedObject private var shortcuts = ShortcutSettings.shared
    var profile: String? = nil
    var showBehavior = true
    var actionIndex: Int? = nil
    var showError = true
    var profileID: UInt32? = nil
    var isDefaultProfile = false
    var editProfileDragShortcut = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editProfileDragShortcut {
                shortcutRow("Keyboard drag", value: $shortcuts.dragShortcut)
            } else if let index = actionIndex {
                shortcutRow(["Click at cursor", "Double-click at cursor", "Keyboard drag"][index], value: Binding(get: {
                    shortcuts.actions(for: profileID ?? 1)[index]
                }, set: { value in
                    var actions = shortcuts.actions(for: profileID ?? 1)
                    actions[index] = value
                    shortcuts.profileActions[profileID ?? 1] = actions
                }))
            } else {
                if isDefaultProfile { defaultProfileHeader }
                else if let id = profileID {
                    if id == 1 { shortcutRow(profile ?? "Normal", value: $shortcuts.normal) }
                    else if id == 2 { shortcutRow(profile ?? "Precision", value: $shortcuts.precision) }
                    else {
                        shortcutRow(profile ?? "Layer", value: Binding(get: { shortcuts.additional[id] ?? ProfileShortcut() }, set: { shortcuts.additional[id] = $0 }))
                    }
                } else {
                    if profile == nil || profile == "Normal" { shortcutRow("Normal", value: $shortcuts.normal) }
                    if profile == nil || profile == "Precision" { shortcutRow("Precision", value: $shortcuts.precision) }
                }
            }
            if showError, let error = shortcuts.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var defaultProfileHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(profile ?? "Default").fontWeight(.semibold)
            Text("Used automatically when no other layer is active.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }

    private func shortcutRow(_ title: String, value: Binding<ProfileShortcut>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Toggle("Hotkey", isOn: value.enabled).toggleStyle(.rotaSwitch).controlSize(.small)
            }
            if actionIndex == nil {
                ShortcutRecorder(title: value.wrappedValue.enabled ? value.wrappedValue.displayName : "Record shortcut…") { recorded in
                    var updated = value.wrappedValue
                    updated.assign(recorded)
                    value.wrappedValue = updated
                }
                .frame(maxWidth: .infinity).frame(height: 26)
            } else {
            HStack(spacing: 6) {
                RotaSelect("Key", selection: value.keyCode,
                    options: ShortcutSettings.keys.map { RotaOption($0.0, value: $0.1) }, fill: true)
                    .frame(width: 120)
                ForEach([( "⌃", UInt32(4096)), ("⌥", UInt32(2048)), ("⇧", UInt32(512)), ("⌘", UInt32(256))], id: \.1) { label, flag in
                    Toggle(label, isOn: Binding(get: { value.wrappedValue.modifiers & flag != 0 }, set: { on in
                        if on { value.wrappedValue.modifiers |= flag }
                        else { value.wrappedValue.modifiers &= ~flag }
                    }))
                    .toggleStyle(.rotaChip)
                    .help(flag == 4096 ? "Control" : flag == 2048 ? "Option" : flag == 512 ? "Shift" : "Command")
                }
            }.disabled(!value.wrappedValue.enabled)
            }
            if showBehavior && actionIndex == nil {
                RotaSegmented("\(title) activation", selection: Binding(get: { value.wrappedValue.holdToActivate ?? true }, set: { value.wrappedValue.holdToActivate = $0 }),
                    options: [RotaOption("Hold to activate", value: true), RotaOption("Tap to toggle", value: false)])
                .disabled(!value.wrappedValue.enabled)
            }
        }.padding(.vertical, 4)
    }
}

// MARK: - Profile switcher
// Built from RotaMenuButton (UIComponents.swift).

/// One compact control for the configuration profile library: switch, rename,
/// duplicate and delete live in a single menu instead of scattered buttons.
struct RotaProfileSwitcher: View {
    let profiles: [ConfigurationProfile]
    let activeID: String
    var onSelect: (String) -> Void
    var onAdd: () -> Void = {}
    var onRename: () -> Void
    var onDuplicate: () -> Void
    var onDelete: () -> Void
    var maximumProfiles = 20

    private var activeName: String { profiles.first { $0.id == activeID }?.name ?? "Default" }

    var body: some View {
        HStack(spacing: RotaTokens.Space.s) {
            Text(String(activeName.prefix(1)).uppercased())
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(RotaTokens.accent.gradient))
                .accessibilityHidden(true)
            RotaMenuButton(activeName, kind: .field) {
                Section("Profiles") {
                    ForEach(profiles) { profile in
                        Button { onSelect(profile.id) } label: {
                            if profile.id == activeID { Label(profile.name, systemImage: "checkmark") }
                            else { Text(profile.name) }
                        }
                    }
                }
                Divider()
                Button("Add profile", systemImage: "plus", action: onAdd)
                    .disabled(profiles.count >= maximumProfiles)
                    .accessibilityIdentifier("add-profile")
                Button("Duplicate", action: onDuplicate)
                    .disabled(profiles.count >= maximumProfiles)
                    .accessibilityIdentifier("duplicate-profile")
                Button("Rename…", action: onRename)
                    .accessibilityIdentifier("rename-profile")
                Button("Delete…", role: .destructive, action: onDelete)
                    .disabled(profiles.count <= 1)
                    .accessibilityIdentifier("delete-profile")
            }
            .accessibilityLabel("Profile")
            .accessibilityValue(activeName)
            .accessibilityIdentifier("profile-switcher")
        }
        .help("Switch, add, duplicate, rename or delete profiles")
    }
}
