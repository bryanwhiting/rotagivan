import AppKit
import ApplicationServices

struct ChromeRecentTab: Hashable, Sendable {
    let windowIndex: Int
    let tabIndex: Int
    let title: String
    let url: String
    var profileName: String? = nil
    var profileIsEstimated = false
    var id: String { "chrome-tab:\(windowIndex):\(tabIndex):\(url)" }
}

struct LauncherMenuAction: Hashable, Sendable {
    let pid: pid_t
    let indices: [Int]
    let titles: [String]
    var id: String { "menu:\(pid):" + indices.map(String.init).joined(separator: ".") }
}
struct LauncherAction: Identifiable, Hashable, Sendable {
    enum Target: Hashable, Sendable { case app(ExplorerApplication), folder(ExplorerFolder), chromeTab(ChromeRecentTab), rotaSettings, menu(LauncherMenuAction), registered(String), webSearch(WebSearchProvider, String), chromeHistory(url: String, title: String) }
    let id: String
    let name: String
    let detail: String
    let target: Target
    /// What typing is matched against. Tabs and history match on the page title,
    /// not the "Chrome tab ·" label, so "chrome" finds Chrome; the label words
    /// and the address still match through the id. Results you may never have
    /// chosen yourself rank a little (history: a lot) below an equal app match.
    var searchRow: LauncherSearchRow {
        switch target {
        case .app(let app): return LauncherSearchRow(name: name, id: app.bundleID)
        case .folder(let folder): return LauncherSearchRow(name: name, id: folder.url.path, bias: -300)
        case .chromeTab(let tab): return LauncherSearchRow(name: tab.title.isEmpty ? tab.url : tab.title, id: id, bias: -400)
        case .chromeHistory(let url, let title): return LauncherSearchRow(name: title.isEmpty ? url : title, id: id, bias: -2_500)
        case .menu: return LauncherSearchRow(name: name, id: id, bias: -300)
        case .rotaSettings, .registered, .webSearch: return LauncherSearchRow(name: name, id: id, bias: -100)
        }
    }
    static func apps(_ apps: [ExplorerApplication]) -> [Self] {
        apps.map { Self(id:$0.id,name:$0.name,detail:$0.location,target:.app($0)) }
    }
    static func folders(_ folders: [ExplorerFolder]) -> [Self] {
        folders.map { folder in
            Self(id: "folder:" + folder.id, name: folder.name, detail: folder.location, target: .folder(folder))
        }
    }
    static func chromeTabs(_ tabs: [ChromeRecentTab]) -> [Self] {
        tabs.map { tab in
            Self(id: tab.id, name: "Chrome tab · " + (tab.title.isEmpty ? tab.url : tab.title),
                 detail: "Window \(tab.windowIndex), tab \(tab.tabIndex) · \(tab.url)", target: .chromeTab(tab))
        }
    }
    /// Opt-in Chrome history rows. The id carries the URL so typing part of a
    /// host or path matches through the index's bundle-ID field.
    static func chromeHistory(_ entries: [ChromeHistoryEntry]) -> [Self] {
        entries.map { entry in
            let host = entry.host
            return Self(id: "history:" + entry.url, name: "History · " + (entry.title.isEmpty ? entry.url : entry.title),
                 detail: (host.isEmpty ? entry.url : host) + " · Return to open", target: .chromeHistory(url: entry.url, title: entry.title))
        }
    }
    static func registered(_ records: [VoiceRegisteredAction]) -> [Self] {
        records.filter { $0.enabled && $0.action.kind != .openApp }.map {
            let category = $0.action.kind == .macro ? "Macro" : $0.action.kind == .slackChannel ? "Slack channel" : ($0.action.kind == .openURL ? "Website bookmark" : ($0.appName ?? "Mac action"))
            return Self(id: "registered:" + $0.id, name: $0.title,
                detail: category + " · Return to run", target: .registered($0.id))
        }
    }
    static var settings: Self {
        Self(id:"rota:settings",name:"Rota settings preferences",detail:"Open this app’s settings",target:.rotaSettings)
    }
    /// Whatever was typed can always be searched on the web; these rows follow
    /// the matches so an exact app name still wins the first slot.
    static func webSearches(_ text: String) -> [Self] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return WebSearchProvider.allCases.map { provider in
            Self(id: "websearch:" + provider.rawValue, name: "Search \(provider.title) for “\(query)”",
                 detail: provider.detail + " · Return to search", target: .webSearch(provider, query))
        }
    }
    static func query(_ spoken: String) -> String {
        var text = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["please open ", "please launch ", "open ", "launch ", "switch to "] {
            if text.lowercased().hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)); break }
        }
        return text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }
    static let maximumResults = 12
    private static let index = LauncherActionSearchIndex()
    static func search(_ text: String, actions: [Self], engine: RustApplicationSearch = .shared) -> [Self] {
        let query = query(text)
        guard !query.isEmpty else { return [] }
        return Array(LauncherUsageOrder.apply(index.search(query, actions: actions, engine: engine), query: query).prefix(maximumResults))
    }

}

enum WebSearchProvider: String, CaseIterable, Sendable {
    case google, gmail
    var title: String { self == .google ? "Google" : "Gmail" }
    var detail: String { self == .google ? "Web search" : "Search your mail" }
    func url(for query: String) -> URL? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        switch self {
        case .google: return URL(string: "https://www.google.com/search?q=" + encoded)
        case .gmail: return URL(string: "https://mail.google.com/mail/u/0/#search/" + encoded)
        }
    }
}

/// Optional local-only personalization. Identity until the activity feature starts.
enum LauncherUsageOrder {
    private static let lock = NSLock()
    private static var order: (([LauncherAction], String) -> [LauncherAction])?
    static func install(_ value: @escaping ([LauncherAction], String) -> [LauncherAction]) {
        lock.lock(); defer { lock.unlock() }; order = value
    }
    static func apply(_ matches: [LauncherAction], query: String) -> [LauncherAction] {
        lock.lock(); let callback = order; lock.unlock()
        return callback?(matches, query) ?? matches
    }
}

/// Only public AX attributes/actions from the captured frontmost app. No permission
/// prompting, menu opening during discovery, synthetic keys, or private URLs.
enum LauncherMenuCatalog {
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,name as CFString,&value) == .success else { return nil }
        return value
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element,kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func title(_ element: AXUIElement) -> String { attribute(element,kAXTitleAttribute) as? String ?? "" }
    private static func enabled(_ element: AXUIElement) -> Bool { (attribute(element,kAXEnabledAttribute) as? Bool) != false }
    private static func pressable(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(element,&names) == .success && ((names as? [String]) ?? []).contains(kAXPressAction)
    }
    static func scan(pid: pid_t) -> [LauncherAction] {
        guard AXIsProcessTrusted(), pid != ProcessInfo.processInfo.processIdentifier else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.15)
        guard let menu = attribute(app,kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return [] }
        var result: [LauncherAction] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        func walk(_ parent: AXUIElement, indices: [Int], titles: [String], depth: Int) {
            guard depth < 5, result.count < 200, ProcessInfo.processInfo.systemUptime < deadline else { return }
            for (index,child) in children(parent).prefix(100).enumerated() {
                guard result.count < 200, ProcessInfo.processInfo.systemUptime < deadline else { break }
                let name = title(child), path = indices + [index], labels = titles + [name]
                let readable = labels.filter { !$0.isEmpty }
                if !name.isEmpty, enabled(child), pressable(child) {
                    let action = LauncherMenuAction(pid:pid,indices:path,titles:labels)
                    result.append(LauncherAction(id:action.id,name:readable.joined(separator:" → "),
                        detail:"App menu · Return to run",target:.menu(action)))
                }
                walk(child,indices:path,titles:labels,depth:depth+1)
            }
        }
        walk(unsafeBitCast(menu,to:AXUIElement.self),indices:[],titles:[],depth:0)
        return result
    }
    static func execute(_ action: LauncherMenuAction) -> String? {
        guard AXIsProcessTrusted() else { return "Accessibility access is unavailable. No menu action ran." }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == action.pid else { return "The active app changed. Reopen the launcher and choose again." }
        let app = AXUIElementCreateApplication(action.pid)
        AXUIElementSetMessagingTimeout(app,0.15)
        guard let menu = attribute(app,kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return "This app does not expose its menu." }
        var element = unsafeBitCast(menu,to:AXUIElement.self)
        guard !action.indices.isEmpty, action.indices.count == action.titles.count else { return "Invalid menu selection." }
        for (offset,index) in action.indices.enumerated() {
            let items = children(element)
            guard items.indices.contains(index), title(items[index]) == action.titles[offset], enabled(items[index]) else { return "The selected menu changed or is unavailable. Nothing ran." }
            element = items[index]
        }
        guard pressable(element), AXUIElementPerformAction(element,kAXPressAction as CFString) == .success else { return "macOS could not activate this menu item." }
        return nil
    }
}

/// Keeps the rows for the current catalog, so a keystroke only searches.
private final class LauncherActionSearchIndex: @unchecked Sendable {
    /// Enough text matches that something used recently can still move up.
    private static let candidates = 64
    private let lock = NSLock()
    private var actions: [LauncherAction] = []
    private var rows: [LauncherSearchRow] = []
    func search(_ query: String, actions: [LauncherAction], engine: RustApplicationSearch) -> [LauncherAction] {
        lock.lock(); defer { lock.unlock() }
        if self.actions != actions {
            self.actions = actions
            rows = actions.map(\.searchRow)
        }
        let hits = engine.search(query, rows: rows, limit: Self.candidates).map { (action: actions[$0.index], score: $0.score) }
        return LauncherRecency.order(hits)
    }
}

/// Moves apps and tabs used since launch ahead of equally good matches. The
/// bonus is smaller than the gap between kinds of match, so an exact or prefix
/// match is never displaced by a weaker one. Reads only the HUD's in-memory
/// recency; nothing is stored.
enum LauncherRecency {
    static func order(_ hits: [(action: LauncherAction, score: Int)]) -> [LauncherAction] {
        // Recency lives on the main actor, where the launcher searches.
        guard Thread.isMainThread else { return hits.map(\.action) }
        let stamps = MainActor.assumeIsolated {
            hits.map { hit -> UInt64 in
                switch hit.action.target {
                // The app already in front is not what someone is looking for.
                case .app(let app): return ChromeTabRecency.shared.isCurrent(app: app.bundleID) ? 0 : ChromeTabRecency.shared.stamp(app: app.bundleID) ?? 0
                case .chromeTab(let tab): return ChromeTabRecency.shared.stamp(tab: tab) ?? 0
                default: return 0
                }
            }
        }
        return order(hits, stamps: stamps)
    }
    static func order(_ hits: [(action: LauncherAction, score: Int)], stamps: [UInt64]) -> [LauncherAction] {
        guard stamps.contains(where: { $0 > 0 }) else { return hits.map(\.action) }
        let newest = Array(Set(stamps.filter { $0 > 0 }).sorted(by: >).prefix(8))
        let ranked = hits.enumerated().map { offset, hit -> (offset: Int, score: Int) in
            guard let place = newest.firstIndex(of: stamps[offset]) else { return (offset, hit.score) }
            let bonus: Int
            if case .app = hit.action.target { bonus = 600 - place * 50 } else { bonus = 300 - place * 25 }
            return (offset, hit.score + bonus)
        }
        return ranked.sorted { $0.score == $1.score ? $0.offset < $1.offset : $0.score > $1.score }.map { hits[$0.offset].action }
    }
}
