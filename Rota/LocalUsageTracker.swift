import AppKit
import Carbon
import Combine
import CryptoKit

final class LocalUsageTracker: ObservableObject {
    static let shared = LocalUsageTracker()
    static let storageURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Rota/Activity/usage.sqlite")
    private let defaults: UserDefaults
    private let databaseURL: URL
    private let monitorSystem: Bool
    @Published private(set) var enabled: Bool
    @Published private(set) var websites: Bool
    @Published private(set) var personalize: Bool
    @Published private(set) var status = "Tracking is off"
    @Published private(set) var error: String?
    @Published private(set) var report = UsageReport()
    @Published private(set) var today = UsageReport()
    @Published private(set) var actions: [UsageActionTotal] = []
    @Published private(set) var hotkeys: [UsageActionTotal] = []
    @Published private(set) var catalogue: [UsageActionTotal] = []
    var actionCatalogue: () -> [UsageActionTotal] = { [] }
    @Published var day = Date() { didSet { refresh() } }
    private let writer = DispatchQueue(label: "local.rota.activity.storage", qos: .utility)
    private let browser = DispatchQueue(label: "local.rota.activity.chrome", qos: .utility)
    private var database: UsageDatabase? // Access only on writer.
    private var clock = UsageClock()
    private var buffer = UsageBuffer()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var blocked: Set<String> = []
    private var host: String?
    private var appID: String?
    private var browserBusy = false
    private var generation = 0
    /// Bumped when history is deleted, so a query already running cannot bring it back.
    private var historyVersion = 0
    /// Open Activity windows. Reports refresh on their own only while one shows them.
    private var viewers = 0
    private var lastReport: TimeInterval = 0
    private var lastSummary: TimeInterval = 0
    private var lastExternalApp: String?
    private var prediction = UsagePrediction()
    private var started = false
    private var clearing = false
    init(defaults: UserDefaults = UserDefaults(suiteName: "local.rota.activity")!,
         databaseURL: URL = LocalUsageTracker.storageURL, monitorSystem: Bool = true) {
        self.defaults = defaults; self.databaseURL = databaseURL; self.monitorSystem = monitorSystem
        enabled = defaults.bool(forKey: "enabled")
        websites = defaults.bool(forKey: "chromeDomains")
        personalize = defaults.bool(forKey: "personalize")
    }
    func start() {
        guard !started else { return }; started = true
        // Native UI tests can use synthetic data without touching system activity,
        // real preferences, browser permissions, or the production database.
        guard monitorSystem else { return }
        RotaActionUsage.enabled = enabled
        for (name, hotkey) in [("local.rota.action.invoked", false), ("local.rota.hotkey.invoked", true)] {
            observers.append(NotificationCenter.default.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                guard let self, self.enabled, !self.clearing, self.error == nil, self.blocked.isEmpty, !self.sessionLocked() else { return }
                if hotkey, let key = note.object as? RecordedShortcut {
                    let id = "key_" + SHA256.hash(data: Data(key.identity.utf8)).map { String(format: "%02x", $0) }.joined()
                    self.record(id: id, name: key.readableCombination, category: "hotkey")
                } else if let action = note.object as? BindingAction {
                    self.record(id: VoiceRegisteredAction.id(for: action), name: Self.actionName(action), category: "action")
                }
            })
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() })
        let pairs: [(Notification.Name, Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "sleep"),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, "display"),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, "session")]
        for (stop, resume, reason) in pairs {
            observers.append(center.addObserver(forName: stop, object: nil, queue: .main) { [weak self] _ in self?.suspend(reason) })
            observers.append(center.addObserver(forName: resume, object: nil, queue: .main) { [weak self] _ in
                self?.blocked.remove(reason); self?.clock.reset(); self?.tick()
            })
        }
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.suspend("lock") })
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.blocked.remove("lock"); self?.clock.reset(); self?.tick()
        })
        LauncherUsageOrder.install { [weak self] matches, query in
            // Search can be invoked off-main; consult a separately locked snapshot.
            self?.ranking.order(matches, query: query) ?? matches
        }
        tick()
    }
    private var tracking: Bool { enabled && !clearing && error == nil && blocked.isEmpty }
    private func schedule() {
        let interval = started && monitorSystem
            ? UsageClock.sampleInterval(tracking: tracking, watchingSites: websites && appID == Self.chromeID) : nil
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate(); timer = nil
        guard let interval else { return }
        let next = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        next.tolerance = interval / 5
        timer = next
    }
    /// The Activity window calls these, so nobody pays for reports they cannot see.
    func beginViewing() { viewers += 1; start(); refresh() }
    func endViewing() { viewers = max(0, viewers - 1) }
    private let ranking = UsageRankingSnapshot()
    func setEnabled(_ value: Bool) {
        tick(); flush(); enabled = value; defaults.set(value, forKey: "enabled")
        RotaActionUsage.enabled = value; updateRanking()
        generation += 1; clock.reset(); host = nil; appID = nil
        if value { error = nil }; tick(); refresh(); refreshSummary()
    }
    func setWebsites(_ value: Bool) {
        tick(); websites = value; defaults.set(value, forKey: "chromeDomains")
        generation += 1; host = nil; tick()
    }
    func setPersonalize(_ value: Bool) {
        personalize = value; defaults.set(value, forKey: "personalize"); updateRanking()
        if value { refreshSummary() }
    }
    private func updateRanking() { ranking.update(prediction, current: lastExternalApp, enabled: enabled && personalize && !clearing) }
    static func actionName(_ action: BindingAction) -> String {
        if action.kind == .openURL { return UsagePrivacy.host(action.url ?? "").map { "Open " + $0 } ?? "Open website" }
        return String(action.title.prefix(256))
    }
    private func record(id: String, name: String, category: String) {
        let now = Date().timeIntervalSince1970
        enqueue { db in try db.recordAction(id: id, name: name, category: category, at: now) }
    }
    private func suspend(_ reason: String) {
        tick(); flush(); blocked.insert(reason); clock.reset(); host = nil; generation += 1
        setStatus("Paused while this Mac is inactive"); schedule()
    }
    private func sessionLocked() -> Bool {
        let values = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (values?["CGSSessionScreenIsLocked"] as? Bool) == true || (values?[kCGSessionOnConsoleKey as String] as? Bool) == false
    }
    private func setStatus(_ value: String) { if status != value { status = value } }
    private func store(_ intervals: [UsageInterval]) {
        guard !intervals.isEmpty else { return }
        enqueue { db in for interval in intervals { try db.append(interval) } }
    }
    private func flush() { if let pending = buffer.flush() { store([pending]) } }
    private func tick(captureSite: Bool = true) {
        defer { schedule() }
        guard enabled, !clearing, error == nil, blocked.isEmpty, !sessionLocked() else {
            clock.reset(); host = nil
            setStatus(error != nil ? "Tracking paused: storage unavailable" : (enabled ? "Paused" : "Tracking is off"))
            return
        }
        let running = NSWorkspace.shared.frontmostApplication
        let app = running.flatMap { candidate -> UsageApp? in
            guard candidate.activationPolicy == .regular, let id = candidate.bundleIdentifier else { return nil }
            return UsageApp(id: id, name: candidate.localizedName ?? id)
        }
        if appID != app?.id { host = nil; appID = app?.id; generation += 1 }
        if let app, app.id != Bundle.main.bundleIdentifier { lastExternalApp = app.id; updateRanking() }
        // kCGAnyInputEventType is the UInt32.max sentinel, not .null (event 0).
        // Count keyboard, mouse, and tablet input, without inspecting their data.
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let now = Date().timeIntervalSince1970
        let update = clock.sample(.init(wall: now, uptime: ProcessInfo.processInfo.systemUptime, idle: idle, app: app, host: host))
        if let interval = update.interval { store(buffer.add(interval)) }
        if let trim = update.trimAfter { flush(); enqueue { db in try db.trim(after: trim) } }
        setStatus(idle >= 900 ? "Paused · 15 minutes without input" : "Tracking the active app")
        if idle >= 900 { host = nil; generation += 1 }
        let uptime = ProcessInfo.processInfo.systemUptime
        if viewers > 0, uptime - lastReport >= 30 || update.trimAfter != nil { refresh() }
        if lastSummary == 0 || uptime - lastSummary >= 300 { refreshSummary() }
        if captureSite, websites, idle < 900, running?.bundleIdentifier == Self.chromeID, let pid = running?.processIdentifier {
            captureChrome(pid: pid)
        }
    }
    private func enqueue(_ work: @escaping (UsageDatabase) throws -> Void) {
        writer.async { [weak self] in
            guard let self else { return }
            do {
                if self.database == nil { self.database = try UsageDatabase(url: self.databaseURL) }
                if let db = self.database { try work(db) }
            } catch {
                DispatchQueue.main.async {
                    self.error = error.localizedDescription; self.clock.reset(); self.generation += 1
                    self.clearing = false
                    self.setStatus("Tracking paused: storage unavailable"); self.schedule()
                }
            }
        }
    }
    /// Today's total for the menu-bar panel and, when search uses app history,
    /// the ranking. Cheap enough to run each time the panel opens.
    func refreshSummary() {
        lastSummary = ProcessInfo.processInfo.systemUptime
        // Opening the panel must not create a database for someone who never opted in.
        guard enabled || FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        flush()
        let now = Date(), version = historyVersion, ranks = enabled && personalize
        guard let range = Calendar.current.dateInterval(of: .day, for: now) else { return }
        enqueue { [weak self] db in
            let today = UsageDatabase.report(try db.intervals(from: range.start.timeIntervalSince1970, to: range.end.timeIntervalSince1970))
            let prediction = ranks ? UsageDatabase.prediction(try db.intervals(from: now.addingTimeInterval(-30 * 86400).timeIntervalSince1970,
                to: now.timeIntervalSince1970), now: now.timeIntervalSince1970) : nil
            DispatchQueue.main.async {
                guard let self, !self.clearing, version == self.historyVersion else { return }
                self.today = today
                if let prediction { self.prediction = prediction; self.updateRanking() }
            }
        }
    }
    /// Everything the Activity window shows for the chosen day.
    func refresh() {
        flush()
        lastReport = ProcessInfo.processInfo.systemUptime
        let date = day, version = historyVersion
        catalogue = actionCatalogue()
        let calendar = Calendar.current
        guard let range = calendar.dateInterval(of: .day, for: date) else { return }
        enqueue { [weak self] db in
            let report = UsageDatabase.report(try db.intervals(from: range.start.timeIntervalSince1970, to: range.end.timeIntervalSince1970))
            let actions = try db.actions(from: range.start.timeIntervalSince1970, to: range.end.timeIntervalSince1970, category: "action")
            let hotkeys = try db.actions(from: range.start.timeIntervalSince1970, to: range.end.timeIntervalSince1970, category: "hotkey")
            DispatchQueue.main.async {
                guard let self, !self.clearing, version == self.historyVersion, calendar.isDate(self.day, inSameDayAs: date) else { return }
                self.report = report; self.actions = actions; self.hotkeys = hotkeys
            }
        }
    }
    func clearHistory() {
        guard !clearing else { return }
        generation += 1; historyVersion += 1; clearing = true; clock.reset(); host = nil; _ = buffer.flush(); schedule()
        prediction = UsagePrediction(); report = UsageReport(); today = UsageReport(); updateRanking()
        actions = []; hotkeys = []
        enqueue { [weak self] db in
            try db.clear()
            DispatchQueue.main.async { self?.clearing = false; self?.error = nil; self?.tick(); self?.refresh(); self?.refreshSummary() }
        }
    }
    func prepareToQuit() async {
        tick(captureSite: false); flush(); timer?.invalidate(); timer = nil; clock.reset(); generation += 1
        RotaActionUsage.enabled = false
        await withCheckedContinuation { continuation in writer.async { continuation.resume() } }
    }
    /// Permission may be requested only by this explicit button, never a poll.
    func allowChrome() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Self.chromeID).first != nil else {
            status = "Open Chrome, then allow website access."; return
        }
        browser.async { [weak self] in
            let code = Self.chromePermission(ask: true)
            DispatchQueue.main.async {
                if code == noErr { self?.setWebsites(true) }
                else { self?.status = "Chrome access not allowed. App time still works." }
            }
        }
    }
    private static let chromeID = "com.google.Chrome"
    private static func chromePermission(ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: chromeID)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
    }
    /// Compiled on first use and kept: a compile costs 0.7 ms and this runs every
    /// five seconds. Used only on the `browser` queue.
    private static let frontTabURL = NSAppleScript(source: """
        with timeout of 1 seconds
            tell application "Google Chrome"
                if (count of windows) = 0 then return ""
                if mode of front window is "incognito" then return ""
                return URL of active tab of front window
            end tell
        end timeout
        """)
    private func captureChrome(pid: pid_t) {
        guard !browserBusy else { return }; browserBusy = true
        let token = generation, requested = ProcessInfo.processInfo.systemUptime
        browser.async { [weak self] in
            var domain: String?
            // No prompt from background polling. No incognito URL is requested.
            if Self.chromePermission(ask: false) == noErr {
                var failure: NSDictionary?
                let value = Self.frontTabURL?.executeAndReturnError(&failure).stringValue
                if failure == nil, let value { domain = UsagePrivacy.host(value) }
            }
            let captured = domain
            DispatchQueue.main.async {
                guard let self else { return }; self.browserBusy = false
                guard token == self.generation, self.enabled, self.websites, self.blocked.isEmpty,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      ProcessInfo.processInfo.systemUptime - requested < 3 else { return }
                self.tick(captureSite: false); self.host = captured
                // Start the new domain interval now rather than attributing past time to it.
                self.tick(captureSite: false)
            }
        }
    }
}

/// Immutable-in-effect snapshots behind a lock: no database, network, or history
/// export on the keystroke path. Text matching still determines eligibility.
private final class UsageRankingSnapshot {
    private let lock = NSLock()
    private var prediction = UsagePrediction(), current: String?, enabled = false
    func update(_ value: UsagePrediction, current: String?, enabled: Bool) {
        lock.lock(); defer { lock.unlock() }; prediction = value; self.current = current; self.enabled = enabled
    }
    func order(_ matches: [LauncherAction], query: String) -> [LauncherAction] {
        lock.lock(); let model = prediction, current = current, enabled = enabled; lock.unlock()
        guard enabled else { return matches }
        let query = query.lowercased()
        // Only reorder small, equally text-relevant app groups. Never promote a
        // nonmatch or displace an exact name with a more frequently used app.
        func bucket(_ action: LauncherAction) -> Int {
            let name = action.name.lowercased()
            return name == query ? 0 : (name.hasPrefix(query) ? 1 : (name.contains(query) ? 2 : 3))
        }
        let candidates = matches.map { action -> UsagePrediction.Candidate in
            var id: String?
            if case .app(let app) = action.target { id = app.bundleID }
            return UsagePrediction.Candidate(appID: id, textBucket: bucket(action))
        }
        return model.order(candidates, after: current).map { matches[$0] }
    }
}
