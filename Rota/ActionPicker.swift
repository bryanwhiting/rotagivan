import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ActionPickerCategory: String, CaseIterable, Identifiable {
    case all = "All actions", shortcuts = "Shortcuts", macros = "Macros", apps = "Applications"
    case mac = "Mac controls", windows = "Windows", media = "Audio & media", hud = "HUD layers", builtInHUDs = "Built-in HUDs", pointer = "Pointer"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .shortcuts: return "keyboard"
        case .macros: return "square.stack.3d.up"
        case .apps: return "app.dashed"
        case .mac: return "macbook"
        case .windows: return "macwindow"
        case .media: return "speaker.wave.2"
        case .hud: return "circle.hexagongrid"
        case .builtInHUDs: return "circle.hexagongrid.fill"
        case .pointer: return "cursorarrow"
        }
    }
}

/// How the picker's Macros tab creates and imports macros. Hosts that own a
/// settings store inject the live tools; previews and tests leave it nil and
/// the tab shows only existing macros. Every closure persists before reporting.
struct ActionPickerMacroTools {
    /// The saved-action editor for a new macro. `onSave` receives the macro
    /// after it has been stored.
    let editor: (_ onSave: @escaping (NamedHotkey) -> Void, _ onCancel: @escaping () -> Void) -> AnyView
    /// Runs the macro-pack import (file chooser, merge, confirmation) and
    /// reports the stored macros from that pack; nil when cancelled or failed.
    let importPack: (_ completion: @escaping ([NamedHotkey]?) -> Void) -> Void
}

extension ActionPickerMacroTools {
    /// Installed at launch by the settings layer (MacroPackImport), which owns
    /// the editor and the YAML import. Hosts compiled without that layer, such
    /// as focused tests, get nil and the picker shows only existing macros.
    @MainActor static var factory: ((SettingsStore) -> ActionPickerMacroTools)?
    @MainActor static func live(store: SettingsStore) -> ActionPickerMacroTools? { factory?(store) }
}

private struct ActionPickerMacroToolsKey: EnvironmentKey { static let defaultValue: ActionPickerMacroTools? = nil }
extension EnvironmentValues {
    var actionPickerMacroTools: ActionPickerMacroTools? {
        get { self[ActionPickerMacroToolsKey.self] }
        set { self[ActionPickerMacroToolsKey.self] = newValue }
    }
}

struct ActionPickerItem: Identifiable {
    let action: BindingAction
    let category: ActionPickerCategory
    let title: String
    let detail: String
    let applicationURL: URL?
    /// A generated HUD (Recent Apps, Chrome tabs…) offered to tile editors only;
    /// `action` is a placeholder for these rows.
    let builtIn: ExplorerReservedGroup?
    /// Stored: an action's identity is encoded JSON, too slow to rebuild per row lookup.
    let id: String

    init(action: BindingAction, category: ActionPickerCategory, title: String, detail: String,
         applicationURL: URL? = nil, builtIn: ExplorerReservedGroup? = nil, identity: String? = nil) {
        self.action = action; self.category = category; self.title = title; self.detail = detail
        self.applicationURL = applicationURL; self.builtIn = builtIn
        id = builtIn.map { "builtin:" + $0.rawValue } ?? identity ?? action.identity
    }
    var symbol: String { builtIn?.symbol ?? action.pickerSymbol }
}

/// Resolve icons only for visible rows, using the indexed application path.
/// Keep the action identity independent of this machine's installation path.
struct ActionPickerItemIcon: View {
    let item: ActionPickerItem
    var size: CGFloat = 34
    @State private var icon: NSImage?
    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable().scaledToFit().padding(1) }
            else {
                Image(systemName: item.symbol).font(.system(size: 16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: item.id + "|" + (item.applicationURL?.absoluteString ?? "")) {
            icon = nil
            guard item.action.kind == .openApp,
                  let url = item.applicationURL ?? item.action.bundleID.flatMap({ ExplorerApplicationCatalog.applicationURL(for: $0) }),
                  url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return }
            icon = NSWorkspace.shared.icon(forFile: url.path)
        }
    }
}

extension BindingAction {
    var pickerSymbol: String {
        switch kind {
        case .keystroke: return "keyboard"
        case .macro: return "square.stack.3d.up"
        case .hudLayer: return "circle.hexagongrid"
        case .hudNavigation: return hudNavigation?.symbol ?? "circle.hexagongrid"
        case .openApp: return "app"
        case .openURL: return "globe"
        case .command: return command?.symbol ?? "macwindow"
        case .media: return media?.symbol ?? "speaker.wave.2"
        case .windowPlacement: return "rectangle.split.2x2"
        case .slackChannel: return "number"
        case .tap: return "hand.tap"
        }
    }
}

enum ActionPickerCatalog {
    static func make(dictionary: [NamedHotkey], layers: [ExplorerHoldLayer], destinations: [HUDActionDestination],
                     applications: [ExplorerApplication], allowPointer: Bool, builtInHUDs: Bool = false) -> [ActionPickerItem] {
        var items: [ActionPickerItem] = []
        var seen = Set<String>()
        func add(_ action: BindingAction, _ category: ActionPickerCategory, detail: String? = nil, applicationURL: URL? = nil) {
            let identity = action.identity
            guard action.isValid, seen.insert(identity).inserted else { return }
            items.append(ActionPickerItem(action: action, category: category,
                title: dictionary.title(for: action), detail: detail ?? action.description, applicationURL: applicationURL, identity: identity))
        }
        CommonMacShortcut.all.forEach { add($0.action, .shortcuts, detail: $0.detail) }
        dictionary.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .forEach { add(.macro($0), .macros, detail: macroDetail($0)) }
        (AppExplorerAction.appCommands + AppExplorerAction.macOSCommands).forEach { add(.command($0), .mac) }
        AppExplorerAction.windowCommands.forEach { add(.command($0), .windows) }
        for layout in ExplorerWindowLayout.allCases {
            for direction in SwipeDirection.allCases {
                add(.windowPlacement(ExplorerWindowPlacement(direction: direction, layout: layout)), .windows)
            }
        }
        ExplorerMediaAction.allCases.forEach { add(.media($0), .media) }
        if builtInHUDs {
            // One way to put a generated HUD on a tile: this category.
            for group in ExplorerReservedGroup.allCases {
                items.append(ActionPickerItem(action: .tap(.none), category: .builtInHUDs, title: group.title, detail: group.summary, builtIn: group))
            }
        } else {
            add(.command(.mediaControls), .hud)
            add(.command(.windowManager), .hud)
        }
        add(.command(.timer), .hud)
        add(.command(.activateVoiceMode), .hud)
        HUDNavigationAction.allCases.forEach { add(.hudNavigation($0), .hud) }
        if destinations.isEmpty {
            add(.hudLayer(nil), .hud)
            layers.forEach { add(.hudLayer($0), .hud) }
        } else { destinations.forEach { add(.hudDestination($0), .hud) } }
        applications.forEach { add(.openApp(bundleID: $0.bundleID, name: $0.name), .apps, applicationURL: $0.url) }
        if allowPointer {
            [TapAction.leftClick, .doubleLeftClick, .tripleLeftClick, .rightClick, .appExplorer,
             .windowManager, .enter, .optionF19].forEach { add(.tap($0), .pointer) }
        }
        return items
    }

    /// Pack macros show their pack and where they run: "Slack · Cmd+K".
    static func macroDetail(_ macro: NamedHotkey) -> String {
        var parts: [String] = []
        if let pack = macro.packName { parts.append(pack + " pack") }
        if let scope = macro.scope, scope.title != macro.packName { parts.append("runs in " + scope.title) }
        parts.append(macro.summary)
        return parts.joined(separator: " · ")
    }

    static func search(_ items: [ActionPickerItem], query: String, category: ActionPickerCategory) -> [ActionPickerItem] {
        ActionPickerIndex(items).search(query, category: category)
    }

    /// A typed address is an action too, so opening a website needs no separate form.
    static func website(_ query: String) -> (item: ActionPickerItem, explicit: Bool)? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = AppExplorerFavorite.webURL(text) != nil
        let address = explicit ? text : "https://" + text
        if !explicit {
            guard let host = AppExplorerFavorite.webURL(address)?.host else { return nil }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count > 1, labels.allSatisfy({ !$0.isEmpty }),
                  let domain = labels.last, domain.count > 1, domain.allSatisfy(\.isLetter) else { return nil }
        }
        let action = BindingAction.openURL(address)
        guard action.isValid else { return nil }
        return (ActionPickerItem(action: action, category: .all, title: "Open " + address, detail: action.description), explicit)
    }
}

/// Search text folded once and rows sorted once, so a keystroke only ranks.
struct ActionPickerIndex {
    private let entries: [(item: ActionPickerItem, text: ActionSearch.Text)]
    init(_ items: [ActionPickerItem] = []) {
        entries = items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map { item in
            // People type "slack", not "open slack".
            let name = [.openApp, .macro].contains(item.action.kind) ? item.action.name : nil
            return (item, ActionSearch.Text(name: item.title, aliases: name.map { [$0] } ?? [],
                detail: item.detail + " " + item.category.rawValue))
        }
    }
    func search(_ query: String, category: ActionPickerCategory) -> [ActionPickerItem] {
        let scoped = category == .all ? entries : entries.filter { $0.item.category == category }
        let matches = ActionSearch.ranked(scoped, query: query, text: \.text).map(\.item)
        guard category == .all, let site = ActionPickerCatalog.website(query) else { return matches }
        return site.explicit ? [site.item] + matches : matches + [site.item]
    }
}

/// Reuses the index while the catalog is unchanged and the rows while the query
/// is. The picker reads its results many times per update.
@MainActor private final class ActionPickerResults {
    struct Source: Equatable {
        let dictionary: [NamedHotkey], layers: [ExplorerHoldLayer], destinations: [String]
        let applications: [ExplorerApplication]
        let allowPointer: Bool, builtInHUDs: Bool
    }
    private var source: Source?
    private var index = ActionPickerIndex()
    private var last: (query: String, category: ActionPickerCategory, items: [ActionPickerItem])?

    func items(for source: Source, destinations: [HUDActionDestination], query: String,
               category: ActionPickerCategory) -> [ActionPickerItem] {
        if source != self.source {
            index = ActionPickerIndex(ActionPickerCatalog.make(dictionary: source.dictionary, layers: source.layers,
                destinations: destinations, applications: source.applications, allowPointer: source.allowPointer,
                builtInHUDs: source.builtInHUDs))
            self.source = source; last = nil
        }
        if let last, last.query == query, last.category == category { return last.items }
        let items = index.search(query, category: category)
        last = (query, category, items)
        return items
    }
}

/// Search, then click a result or press Return to pick it. Browsing never
/// executes actions or changes assignments.
struct ActionPickerModal: View {
    let current: BindingAction
    let dictionary: [NamedHotkey]
    let layers: [ExplorerHoldLayer]
    let destinations: [HUDActionDestination]
    var allowPointerActions = true
    var loadApplications: (@Sendable () -> [ExplorerApplication])? = nil
    @ObservedObject var applicationIndex = VoiceApplicationIndex.shared
    let onSelect: (BindingAction) -> Void
    /// Offered by tile editors: choosing a Built-in HUD row places that generated HUD on the tile.
    var onSelectBuiltIn: ((ExplorerReservedGroup) -> Void)? = nil
    let onCancel: () -> Void
    @State private var applications: [ExplorerApplication] = []
    @State private var loadingApps = true
    @State private var query = ""
    @State private var category = ActionPickerCategory.all
    @State private var catalog = ActionPickerResults()
    @State private var selectedID: String?
    /// Arrow keys were used since the last search, so late results keep the selection.
    @State private var movedSelection = false
    @State private var custom: String?
    @State private var draft: BindingAction?
    @State private var url = "https://"
    @State private var websiteName = ""
    @Environment(\.actionPickerMacroTools) private var macroTools
    @State private var creatingMacro = false
    /// Macros created or imported while this picker is open, so they appear
    /// at once even before the host's dictionary snapshot refreshes.
    @State private var addedMacros: [NamedHotkey] = []
    private var liveDictionary: [NamedHotkey] {
        guard !addedMacros.isEmpty else { return dictionary }
        let added = Set(addedMacros.map(\.id))
        return dictionary.filter { !added.contains($0.id) } + addedMacros
    }

    private var websiteDraft: BindingAction {
        var action = current.kind == .openURL ? current : .openURL(url)
        action.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = websiteName.trimmingCharacters(in: .whitespacesAndNewlines)
        action.name = title.isEmpty ? nil : title
        return action
    }

    private func editWebsite() {
        url = current.kind == .openURL ? current.url ?? "https://" : "https://"
        websiteName = current.kind == .openURL ? current.name ?? "" : ""
        custom = "Website"
    }

    private var results: [ActionPickerItem] {
        catalog.items(for: .init(dictionary: liveDictionary, layers: layers, destinations: destinations.map { $0.id + $0.title },
            applications: loadApplications == nil ? applicationIndex.applications : applications,
            allowPointer: allowPointerActions, builtInHUDs: onSelectBuiltIn != nil),
            destinations: destinations, query: query, category: category)
    }
    private var selectedItem: ActionPickerItem? { custom == nil ? results.first { $0.id == selectedID } : nil }
    private var selectedBuiltIn: ExplorerReservedGroup? { selectedItem?.builtIn }
    private var selected: BindingAction? {
        if custom == "Website" { return websiteDraft }
        if custom != nil { return draft }
        return selectedItem?.action
    }
    private var canConfirm: Bool { selectedBuiltIn != nil || selected?.isValid == true }
    private var categories: [ActionPickerCategory] {
        ActionPickerCategory.allCases.filter { (allowPointerActions || $0 != .pointer) && (onSelectBuiltIn != nil || $0 != .builtInHUDs) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Choose an action").font(.system(size: 23, weight: .semibold))
                        Text("Find what you want to do. Assign it anywhere.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "command").font(.system(size: 23, weight: .light))
                        .foregroundStyle(Color.accentColor).frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    ActionPickerSearchField(query: $query, move: moveSelection, confirm: confirm, cancel: onCancel)
                        .frame(height: 18)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(12).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
            }.padding(24)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 4) {
                    ForEach(categories) { value in
                        Button {
                            category = value; custom = nil; draft = nil; selectFirst()
                        } label: {
                            Label(value.rawValue, systemImage: value.symbol)
                                .font(.system(size: 12, weight: category == value && custom == nil ? .semibold : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
                                .background(category == value && custom == nil ? Color.accentColor.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).accessibilityAddTraits(category == value && custom == nil ? .isSelected : [])
                    }
                    }
                    }
                    Divider().padding(.vertical, 6)
                    Text("CREATE YOUR OWN").font(.system(size: 9, weight: .semibold)).tracking(0.7).foregroundStyle(.secondary).padding(.horizontal, 10)
                    Button { custom = "Keystroke"; draft = nil } label: { Label("Record keystroke", systemImage: "keyboard") }
                        .buttonStyle(.plain).padding(8)
                    Button(action: editWebsite) { Label("Open a website", systemImage: "link") }
                        .accessibilityIdentifier("action-picker-create-website")
                        .buttonStyle(.plain).padding(8)
                    Button(action: browseApplication) { Label("Browse for app…", systemImage: "folder") }
                        .buttonStyle(.plain).padding(8)
                }.font(.system(size: 11)).lineLimit(1).padding(12)
                .frame(width: 172).background(Color.primary.opacity(0.025))
                Divider()
                VStack(spacing: 0) {
                    if let custom {
                        customEditor(custom)
                    } else {
                        HStack {
                            Text(category.rawValue).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(results.count) actions").font(.caption).foregroundStyle(.secondary)
                            if loadingApps { ProgressView().controlSize(.mini).help("Loading installed applications") }
                        }.padding(.horizontal, 18).padding(.vertical, 12)
                        if category == .macros, let macroTools {
                            // The Macros tab is the one place to add macros from a picker.
                            HStack(spacing: 8) {
                                Button { creatingMacro = true } label: { Label("Add macro…", systemImage: "plus") }
                                    .accessibilityIdentifier("action-picker-add-macro")
                                    .help("Create a saved keystroke sequence, then assign it here")
                                Button { importMacroPack(macroTools) } label: { Label("Import macro pack…", systemImage: "square.and.arrow.down") }
                                    .accessibilityIdentifier("action-picker-import-pack")
                                    .help("Add a YAML pack of app or website shortcuts")
                                Spacer()
                            }.controlSize(.small).padding(.horizontal, 18).padding(.bottom, 8)
                        }
                        if results.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "magnifyingglass").font(.system(size: 28)).foregroundStyle(.tertiary)
                                Text("No matching actions").font(.headline)
                                Text(category == .all ? "Try fewer letters, or add your own on the left." : "Nothing in \(category.rawValue).").font(.caption).foregroundStyle(.secondary)
                                if category != .all {
                                    Button("Search all actions") { category = .all; selectFirst() }
                                }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollViewReader { scroll in
                                ScrollView {
                                    // Not a List: diffing a native table took longer than the search.
                                    LazyVStack(spacing: 2) { ForEach(results) { row($0) } }
                                        .padding(.horizontal, 10).padding(.bottom, 8)
                                }.accessibilityIdentifier("action-picker-results")
                                    .onChange(of: selectedID) { _, id in if let id { scroll.scrollTo(id) } }
                                    .onAppear { if let selectedID { scroll.scrollTo(selectedID) } }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedBuiltIn?.title ?? selected.map { liveDictionary.title(for: $0) } ?? "Select an action")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(selectedBuiltIn?.summary ?? selected?.description ?? "Click an action, or press Return.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Use action", action: confirm).buttonStyle(.rotaPrimary)
                    .keyboardShortcut(.defaultAction).disabled(!canConfirm)
                    .accessibilityIdentifier("action-picker-confirm")
            }.padding(20)
        }
        .frame(width: 760, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $creatingMacro) {
            if let macroTools {
                macroTools.editor({ macro in
                    // Saved and stored by the host: use it as the picked action.
                    addedMacros.append(macro)
                    creatingMacro = false
                    onSelect(.macro(macro))
                }, { creatingMacro = false })
            }
        }
        .onAppear {
            if current.kind == .openURL { editWebsite() }
            else { selectedID = current.identity; if selected == nil { selectFirst() } }
        }
        .onChange(of: query) { _, _ in
            custom = nil; draft = nil
            // Return always picks the best match; clearing the search keeps the selection.
            if !query.isEmpty || selectedItem == nil { selectFirst() }
        }
        .task {
            if let loader = loadApplications {
                let loaded = await Task.detached(priority: .userInitiated) { loader() }.value
                guard !Task.isCancelled else { return }
                applications = loaded
            } else {
                await applicationIndex.load()
            }
            guard !Task.isCancelled else { return }
            loadingApps = false
            if selectedItem == nil || (!query.isEmpty && !movedSelection) { selectFirst() }
        }
    }

    private func row(_ item: ActionPickerItem) -> some View {
        let isSelected = item.id == selectedID
        return Button { choose(item) } label: {
            HStack(spacing: 12) {
                ActionPickerItemIcon(item: item)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }.padding(.vertical, 6).padding(.horizontal, 8)
                .background(isSelected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(item.id)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func browseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                  let app = ExplorerApplicationCatalog.application(at: url) else { return }
            // Remember where it is: apps outside the scanned folders are not in the index.
            ExplorerApplicationCatalog.remember(app)
            onSelect(.openApp(bundleID: app.bundleID, name: app.name))
        }
    }

    private func importMacroPack(_ tools: ActionPickerMacroTools) {
        tools.importPack { imported in
            guard let imported, !imported.isEmpty else { return }
            addedMacros.append(contentsOf: imported)
            custom = nil; draft = nil; category = .macros; query = ""
            selectedID = BindingAction.macro(imported[0]).identity
        }
    }

    private func moveSelection(_ delta: Int) {
        guard custom == nil, !results.isEmpty else { return }
        let index = results.firstIndex { $0.id == selectedID } ?? 0
        selectedID = results[max(0, min(index + delta, results.count - 1))].id
        movedSelection = true
    }

    private func selectFirst() { selectedID = results.first?.id; movedSelection = false }
    private func choose(_ item: ActionPickerItem) {
        if let group = item.builtIn { onSelectBuiltIn?(group) } else { onSelect(item.action) }
    }
    private func confirm() {
        if let selectedItem { choose(selectedItem); return }
        if let selected, selected.isValid { onSelect(selected) }
    }

    private func customEditor(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: name == "Website" ? "link" : "keyboard")
                .font(.system(size: 30, weight: .light)).foregroundStyle(Color.accentColor)
            Text(name == "Website" ? "Open a website" : "Record a keystroke").font(.title2.weight(.semibold))
            Text(name == "Website" ? "Enter an http or https address and an optional title. The action keeps its selected browser, or uses your default browser." :
                "Press the key combination you want this action to send. This is the output, not the trigger.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if name == "Website" {
                Text("Website title (optional)").font(.headline)
                TextField("For example, Client dashboard", text: $websiteName).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Website title")
                    .accessibilityIdentifier("action-picker-website-name")
                Text("Website address").font(.headline)
                TextField("https://example.com", text: $url).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Website address")
                    .accessibilityIdentifier("action-picker-website-url")
                if !websiteDraft.isValid { Text("Enter a valid http or https URL and a title of at most 512 characters.").font(.caption).foregroundStyle(.orange) }
            } else {
                ShortcutRecorder(title: draft?.title ?? "Click to record…") { draft = .keystroke($0) }.frame(height: 34)
            }
            Spacer()
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// NSTextField's field editor consumes arrows before SwiftUI move commands.
/// Handle those commands at the delegate so search and list share one selection.
struct ActionPickerSearchField: NSViewRepresentable {
    @Binding var query: String
    var prompt = "Search actions, apps, macros or a web address"
    var identifier = "action-picker-search"
    var bezeled = false
    let move: (Int) -> Void
    let confirm: () -> Void
    let cancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = prompt
        field.isBezeled = bezeled; field.drawsBackground = bezeled
        if bezeled { field.bezelStyle = .roundedBezel } else { field.focusRingType = .none }
        field.font = .systemFont(ofSize: 13)
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(prompt)
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != query { field.stringValue = query }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ActionPickerSearchField
        init(_ parent: ActionPickerSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.query = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Leave input-method candidate navigation and confirmation intact.
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): parent.move(8)
            case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): parent.move(-8)
            case #selector(NSResponder.insertNewline(_:)): parent.confirm()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }
}
