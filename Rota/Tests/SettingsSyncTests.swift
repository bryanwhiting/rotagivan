import AppKit
import Foundation

/// The sync backend's API, in memory: accounts, sessions, one settings record.
final class FakeSyncServer: @unchecked Sendable {
    struct User { var password: String; var id: String }
    private let lock = NSLock()
    var users: [String: User] = [:]
    var sessions: [String: String] = [:] // token → userID
    var ciphertext: String?
    var revision = 0
    var requests: [String] = []
    var passwordsSeen: [String] = []
    var offline = false
    /// Runs once while a request is in flight, as an edit made meanwhile would.
    var during: (@Sendable () async -> Void)?
    /// The same, for the next write.
    var duringWrite: (@Sendable () async -> Void)?
    /// Fails settings requests with this status.
    var refuse: Int?
    var duringPassword: (() -> Void)?

    func handle(_ request: URLRequest) throws -> (Data, URLResponse) {
        lock.lock(); defer { lock.unlock() }
        if offline { throw URLError(.notConnectedToInternet) }
        let path = request.url!.path
        requests.append(request.httpMethod! + " " + path)
        func json(_ object: Any, _ status: Int = 200, headers: [String: String] = [:]) throws -> (Data, URLResponse) {
            (try JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        func fail(_ status: Int, _ message: String) throws -> (Data, URLResponse) { try json(["error": message], status) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        func session() -> String? {
            guard let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Bearer ") else { return nil }
            return sessions[String(header.dropFirst(7))]
        }
        func issue(_ email: String, _ user: User) throws -> (Data, URLResponse) {
            let token = UUID().uuidString
            sessions[token] = user.id
            return try json(["token": token, "userID": user.id, "email": email, "expiresAt": 4_000_000_000])
        }
        switch path {
        case "/v1/register":
            let email = body["email"] as! String, password = body["password"] as! String
            passwordsSeen.append(password)
            guard users[email] == nil else { return try fail(409, "exists") }
            users[email] = User(password: password, id: UUID().uuidString)
            return try issue(email, users[email]!)
        case "/v1/login":
            let email = body["email"] as! String, password = body["password"] as! String
            passwordsSeen.append(password)
            guard let user = users[email], user.password == password else { return try fail(401, "Email or password is incorrect.") }
            return try issue(email, user)
        case "/v1/password":
            guard let userID = session(), let email = users.first(where: { $0.value.id == userID })?.key else { return try fail(401, "sign in") }
            passwordsSeen.append(body["newPassword"] as! String)
            guard users[email]!.password == body["currentPassword"] as! String else { return try fail(401, "wrong") }
            users[email]!.password = body["newPassword"] as! String
            duringPassword?(); duringPassword = nil
            return try issue(email, users[email]!)
        case "/v1/logout":
            return try json(["ok": true])
        case "/v1/settings":
            guard session() != nil else { return try fail(401, "sign in") }
            if let refuse { return try fail(refuse, "refused") }
            if request.httpMethod == "GET" {
                if let match = request.value(forHTTPHeaderField: "If-None-Match"), match == "\"\(revision)\"" {
                    return (Data(), HTTPURLResponse(url: request.url!, statusCode: 304, httpVersion: nil, headerFields: nil)!)
                }
                return try json(["yaml": ciphertext as Any, "revision": revision, "updatedAt": 1])
            }
            let base = body["baseRevision"] as! Int
            guard base == revision else { return try fail(409, "stale") }
            ciphertext = (body["yaml"] as! String); revision += 1
            return try json(["revision": revision, "updatedAt": 1])
        default: return try fail(404, "nope")
        }
    }
}

/// One Mac: its settings, its sync engine, and its own saved state.
@MainActor final class TestMac {
    let sync: SettingsSync, defaults: UserDefaults
    var current: AppConfiguration
    var applied = 0
    var saved: SyncAccount?
    init(_ name: String, server: FakeSyncServer, start: AppConfiguration, folder: URL? = nil,
         conflicts: @escaping @Sendable (URL) -> [SettingsFile.ConflictCopy] = { _ in [] }) {
        let suite = "Rota.Sync\(name).\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        for key in ["migration.rota.v1", "migration.rota.hudLauncher.v1"] { defaults.set(true, forKey: key) }
        current = start
        let store = SettingsStore(defaults: defaults)
        weak var mac: TestMac?
        sync = SettingsSync(store: store, hid: NavigatorHIDManager(store: store), defaults: defaults, automatic: false, server: "https://sync.test",
            credentials: SyncCredentials(read: { _ in mac?.saved }, save: { account, _ in mac?.saved = account }, remove: { _ in mac?.saved = nil }),
            transport: { request in
                precondition(request.url?.host == "sync.test")
                if let during = server.during { server.during = nil; await during() }
                if request.httpMethod == "PUT", let hook = server.duringWrite { server.duringWrite = nil; await hook() }
                return try server.handle(request)
            }, snapshot: { mac!.current }, apply: { mac!.current = $0; mac!.applied += 1 }, localFolder: folder, conflicts: conflicts, deviceName: name)
        mac = self
    }
    func signIn(create: Bool = false, password: String = "a long fixture password") async {
        sync.start(); await sync.awaitLoginRestore(); sync.choose(.cloud)
        await sync.authenticate(email: "Pair@Example.com", password: password, create: create)
    }
    func edit(_ change: (inout StoredSettings) -> Void) {
        change(&current.settings)
        if let index = current.profiles?.firstIndex(where: { $0.id == current.activeConfigurationID }) { current.profiles![index].settings = current.settings }
    }
    func pass(_ trigger: SyncTrigger = .poll) async { await sync.synchronizeAutomatically(trigger: trigger) }
    var speed: Int { Int((current.settings.normal.cursorSpeed * 100).rounded()) }
    var scroll: Int { Int((current.settings.normal.scrollMultiplier * 100).rounded()) }
    var tree: SettingsTree { try! PortableSettings.tree(current, secrets: SyncSecrets.stored(defaults)) }
}

@main struct SettingsSyncTests {
    static func check(_ value: Bool, _ message: String = "", line: UInt = #line) { precondition(value, "line \(line): " + message) }
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let parsed = try AppConfiguration.parse(String(contentsOfFile: "Rota/DefaultConfiguration.yaml", encoding: .utf8))
        let base = try PortableSettings.configuration(PortableSettings.tree(parsed), activeID: nil)
        let server = FakeSyncServer()

        // Nothing happens before a home is chosen. The server never sees the password.
        let a = TestMac("A", server: server, start: base)
        a.sync.start(); await a.sync.awaitLoginRestore(); await a.pass(.launch)
        check(server.requests.isEmpty)
        a.edit { $0.normal.cursorSpeed = 0.10 }
        await a.signIn(create: true)
        check(a.sync.error == nil && server.revision == 1 && a.sync.syncStatus == "Up to date", a.sync.error ?? a.sync.syncStatus)
        check(!server.passwordsSeen.contains("a long fixture password") && server.ciphertext!.hasPrefix(SyncCrypto.wirePrefix))
        // Idle costs one conditional request; an unchanged edit signal costs none.
        var count = server.requests.count
        await a.pass(.localChange); check(server.requests.count == count)
        await a.pass(); check(server.requests.count == count + 1 && a.sync.notModifiedResponses == 1)
        // A revision no server reaches is an error, not an overflow on every launch.
        let hostile = FakeSyncServer(), target = TestMac("Target", server: hostile, start: base)
        await target.signIn(create: true)
        hostile.revision = .max; hostile.ciphertext = nil
        await target.pass()
        check(target.sync.error?.contains("invalid revision") == true, target.sync.error ?? "no error")
        await target.sync.prepareToQuit()
        // API keys travel in the sealed document.
        a.sync.setSecret("OPENROUTER_API_KEY", value: " sk-fixture "); await a.pass(.localChange)
        check(server.revision == 2 && !server.ciphertext!.contains("sk-fixture"))

        // A new Mac takes the cloud copy, and can undo that.
        let b = TestMac("B", server: server, start: base)
        b.edit { $0.normal.cursorSpeed = 0.99 }
        await b.signIn()
        check(b.sync.error == nil && b.speed == 10 && server.revision == 2, b.sync.error ?? "\(b.speed)")
        check(SyncSecrets.stored(b.defaults)["OPENROUTER_API_KEY"] == "sk-fixture" && b.sync.history.count == 1)
        check(a.tree == b.tree)

        // Edits on both Macs before either syncs: both survive.
        a.edit { $0.normal.cursorSpeed = 0.20 }
        b.edit { $0.normal.scrollMultiplier = 0.50 }
        await a.pass(.localChange); await b.pass(.localChange); await a.pass()
        for mac in [a, b] { check(mac.speed == 20 && mac.scroll == 50, "\(mac.speed) \(mac.scroll)") }
        // Switching profiles must not send stale settings over another Mac's edit.
        a.edit { $0.normal.cursorSpeed = 0.30 }; await a.pass(.localChange)
        let revision = server.revision
        b.current.profiles!.append(ConfigurationProfile(id: "work", name: "Work", settings: b.current.settings, shortcuts: b.current.shortcuts))
        await b.pass(.localChange); check(server.revision == revision + 1 && b.speed == 30, "adding a profile combines with A's edit")
        b.current.activeConfigurationID = "work"
        let settled = server.revision
        await b.pass(.localChange); await a.pass()
        check(server.revision == settled && a.current.activeConfigurationID == "default" && b.current.activeConfigurationID == "work")
        check(a.current.profiles!.count == 2)
        b.current.activeConfigurationID = "default"
        // The same value on both: the newer edit wins everywhere, and is reported.
        a.edit { $0.normal.cursorSpeed = 0.40 }; server.offline = true
        await a.pass(.localChange)
        check(a.sync.error?.contains("safe on this Mac") == true && a.sync.syncStatus.contains("retrying"))
        server.offline = false
        try await Task.sleep(nanoseconds: 20_000_000)
        b.edit { $0.normal.cursorSpeed = 0.50 }; await b.pass(.localChange)
        await a.pass()
        check(a.speed == 50 && a.sync.notice?.contains("cursor speed") == true, "\(a.speed) \(a.sync.notice ?? "")")

        // An edit made while a sync is in flight is neither lost nor overwritten.
        b.edit { $0.normal.scrollMultiplier = 0.70 }; await b.pass(.localChange)
        server.during = { @MainActor in a.edit { $0.normal.cursorSpeed = 0.60 }; await a.pass(.localChange) }
        await a.pass()
        check(a.speed == 60 && a.scroll == 70, "\(a.speed) \(a.scroll)")
        await b.pass(); check(b.speed == 60 && b.scroll == 70, "the edit made mid-sync reached B")

        // An expired login renews itself.
        server.sessions = [:]
        a.edit { $0.normal.cursorSpeed = 0.65 }; await a.pass(.localChange)
        check(a.sync.error == nil && a.saved != nil, a.sync.error ?? ""); await b.pass(); check(b.speed == 65)

        // A copy this Mac cannot read is left alone until the person decides.
        let good = server.ciphertext!, goodRevision = server.revision
        server.ciphertext = SyncCrypto.wirePrefix + "bm90IGpzb24="; server.revision += 1
        let foreign = server.ciphertext
        a.edit { $0.normal.cursorSpeed = 0.70 }; await a.pass(.localChange)
        check(server.ciphertext == foreign && a.sync.blocked != nil && a.speed == 70)
        await a.sync.replaceSharedCopy()
        check(a.sync.blocked == nil && server.ciphertext != foreign, a.sync.blocked ?? ""); await b.pass(); check(b.speed == 70)
        // So is an older copy than the one already synced.
        server.ciphertext = good; server.revision = goodRevision
        await a.pass(); check(a.sync.blocked?.contains("older copy") == true && a.speed == 70)
        await a.sync.replaceSharedCopy(); check(a.sync.blocked == nil)
        server.revision += 10; server.ciphertext = nil // B's turn: an emptied account is refilled.
        await b.pass(); check(b.sync.blocked == nil && server.ciphertext != nil); await a.pass(); check(a.speed == 70)

        // Undo is an edit: it reaches the other Mac.
        let wanted = a.speed
        try a.sync.load(base, reason: "Before loading a file"); await a.pass(.localChange); await b.pass()
        check(b.speed != wanted)
        try a.sync.restore(a.sync.history[0]); await a.pass(.localChange); await b.pass()
        check(a.speed == wanted && b.speed == wanted)

        // Changing the password re-seals the cloud copy; the other Mac asks for it once.
        await a.sync.changePassword(current: "a long fixture password", new: "another fixture password")
        check(a.sync.error == nil, a.sync.error ?? "")
        server.sessions = server.sessions.filter { $0.key == a.saved!.token }
        await b.pass(); check(!b.sync.unlocked && b.sync.account != nil && b.sync.error?.contains("another Mac") == true, b.sync.error ?? "")
        await b.sync.authenticate(email: "pair@example.com", password: "another fixture password", create: false)
        check(b.sync.error == nil && a.tree == b.tree, b.sync.error ?? "")
        // The wrong password signs nobody in.
        let c = TestMac("C", server: server, start: base)
        await c.signIn(password: "not the right password"); check(c.sync.account == nil && c.applied == 0)
        check(c.sync.signInRefused && !server.passwordsSeen.contains("not the right password"), "a refused sign-in gave the server the password")
        await c.signIn(password: "another fixture password"); check(c.tree == a.tree)

        check(!c.sync.signInRefused)
        // An account that still uses the typed password signs in only when the person says so, and is upgraded.
        let oldServer = FakeSyncServer(), old = TestMac("Old", server: oldServer, start: base)
        oldServer.users["pair@example.com"] = .init(password: "a long fixture password", id: "old")
        await old.signIn(); check(old.sync.account == nil && old.sync.signInRefused)
        await old.sync.authenticate(email: "pair@example.com", password: "a long fixture password", create: false, olderAccount: true)
        check(old.sync.unlocked && old.sync.error == nil && !old.sync.signInRefused, old.sync.error ?? "")
        check(oldServer.users["pair@example.com"]!.password != "a long fixture password", "the account was not upgraded")

        // Upgrading from the previous sync format with an unsent edit on one side
        // and a newer cloud copy on the other keeps both.
        let d = TestMac("D", server: server, start: a.current)
        await d.signIn(password: "another fixture password")
        let key = SyncFiles.digest(Data(("https://sync.test/" + d.sync.account!.userID).utf8))
        d.defaults.removeObject(forKey: "sync.state.v3." + key)
        d.defaults.set(Data(#"{"revision":1,"fingerprint":"previous","localEditedAt":1}"#.utf8), forKey: "sync.cloud.v2." + key)
        d.edit { $0.addWebsiteBookmarks([BindingAction(kind: .openURL, name: "Only on D", url: "https://d.example")]) }
        a.edit { $0.normal.cursorSpeed = 0.80 }; await a.pass(.localChange)
        await d.pass(.launch); await a.pass()
        check(d.speed == 80 && d.sync.error == nil, "\(d.speed) \(d.sync.error ?? "")")
        check(a.current.settings.resolvedWebsiteBookmarks.contains { $0.name == "Only on D" })

        // Random edits and random sync order on three Macs always converge, and
        // every bookmark added anywhere is on every Mac.
        var random = SystemRandomNumberGenerator()
        let macs = [a, b, c]; for mac in macs { await mac.pass() }
        var expected = Set(a.current.settings.resolvedWebsiteBookmarks.compactMap(\.url))
        for step in 0..<120 {
            let mac = macs.randomElement(using: &random)!
            switch Int.random(in: 0..<4, using: &random) {
            case 0:
                let url = "https://site\(step).example"; expected.insert(url)
                mac.edit { $0.addWebsiteBookmarks([BindingAction(kind: .openURL, name: "Site \(step)", url: url)]) }
            case 1: mac.edit { $0.normal.cursorSpeed = Double(step) / 200 }
            case 2: mac.edit { $0.precision.scrollMultiplier = Double(step) / 200 }
            default: break
            }
            if Bool.random(using: &random) { await mac.pass(Bool.random(using: &random) ? .localChange : .poll) }
        }
        for _ in 0..<2 { for mac in macs { await mac.pass() } }
        check(a.tree == b.tree && b.tree == c.tree, "all three Macs agree")
        check(Set(a.current.settings.resolvedWebsiteBookmarks.compactMap(\.url)) == expected, "no addition was lost")
        count = server.revision
        for mac in macs { await mac.pass(); await mac.pass(.localChange) }
        check(server.revision == count, "agreement is quiet: nothing bounces between Macs")

        // Settings file: two Macs sharing a folder, with no account at all.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rota-sync-file-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let e = TestMac("E", server: server, start: base, folder: root), f = TestMac("F", server: server, start: base, folder: root)
        let requests = server.requests.count
        e.edit { $0.normal.cursorSpeed = 0.11 }
        for mac in [e, f] { mac.sync.start(); mac.sync.choose(.local); await mac.sync.syncNowPressed() }
        check(f.speed == 11 && f.sync.error == nil, f.sync.error ?? "\(f.speed)")
        e.edit { $0.normal.cursorSpeed = 0.22 }; f.edit { $0.normal.scrollMultiplier = 0.33 }
        await e.pass(.localChange); await f.pass(.localChange); await e.pass(.fileChange)
        for mac in [e, f] { check(mac.speed == 22 && mac.scroll == 33) }
        let text = try String(contentsOf: e.sync.localFile, encoding: .utf8)
        check(server.requests.count == requests && SyncSecrets.names.allSatisfy { !text.contains($0) })
        try Data("profiles: [".utf8).write(to: e.sync.localFile)
        e.edit { $0.normal.cursorSpeed = 0.44 }; await e.pass(.localChange)
        check(e.sync.blocked != nil, "a broken file pauses sync"); check(try String(contentsOf: e.sync.localFile, encoding: .utf8) == "profiles: [")
        await e.sync.replaceSharedCopy(); await f.pass(); check(f.speed == 44)
        for mac in [a, b, c, d, e, f] { await mac.sync.prepareToQuit() }
        try await interruptions(base)
        try await conflictCopies(base)
        print("Settings sync passed: combined edits, profile switches, offline, mid-sync edits, login renewal, unreadable copies, undo, password change, upgrade, three-Mac convergence, shared file, interruptions, conflict copies.")
    }

    /// Things that happen halfway through a sync, or stop one from finishing.
    @MainActor static func interruptions(_ base: AppConfiguration) async throws {
        let server = FakeSyncServer()
        let a = TestMac("A", server: server, start: base), b = TestMac("B", server: server, start: base), c = TestMac("C", server: server, start: base)
        await a.signIn(create: true); await b.signIn(); await c.signIn()
        func pause() async throws { try await Task.sleep(nanoseconds: 20_000_000) }

        // Combined settings are as new as the newest edit in them, so an older
        // edit that arrives last does not win.
        server.offline = true
        a.edit { $0.normal.cursorSpeed = 0.31 }; await a.pass(.localChange); try await pause()
        c.edit { $0.normal.scrollMultiplier = 0.32 }; await c.pass(.localChange); try await pause()
        server.offline = false
        b.edit { $0.normal.scrollMultiplier = 0.77 }; await b.pass(.localChange)
        await a.pass(); await c.pass(); await a.pass(); await b.pass()
        for mac in [a, b, c] { check(mac.speed == 31 && mac.scroll == 77, "\(mac.speed) \(mac.scroll)") }

        // A failure stays on screen until a sync succeeds: other changes are not news.
        server.refuse = 503; let checkedAt = a.sync.lastChecked
        await a.sync.syncNowPressed()
        check(a.sync.error != nil && a.sync.lastChecked == checkedAt, "a failed check is not a check")
        await a.pass(.localChange); check(a.sync.error != nil, "switching apps hid the error")
        server.refuse = nil; await a.pass(); check(a.sync.error == nil)

        // Signing out while a save is on its way forgets everything. Signing in
        // again must not look like the API keys were deleted here.
        a.sync.setSecret("OPENROUTER_API_KEY", value: "sk-keep"); await a.pass(.localChange); await b.pass()
        a.edit { $0.normal.cursorSpeed = 0.41 }
        server.duringWrite = { @MainActor in await a.sync.signOut() }
        await a.pass(.localChange); check(a.sync.account == nil)
        await a.signIn(); await b.pass()
        for mac in [a, b] { check(SyncSecrets.stored(mac.defaults)["OPENROUTER_API_KEY"] == "sk-keep", "sign-out deleted the keys") }

        // State from the previous sync format is spent after one sync.
        let legacy = "sync.cloud.v2." + SyncFiles.digest(Data(("https://sync.test/" + a.sync.account!.userID).utf8))
        a.defaults.set(Data(#"{"revision":1,"fingerprint":"previous","localEditedAt":0}"#.utf8), forKey: legacy)
        await a.pass(); await a.sync.signOut()
        b.edit { $0.normal.cursorSpeed = 0.51 }; await b.pass(.localChange)
        await a.signIn(); await b.pass()
        check(a.speed == 51 && b.speed == 51, "old state turned stale settings into edits: \(a.speed) \(b.speed)")

        // The cloud copy is sealed again after a password change even if the first try fails.
        server.duringWrite = { server.refuse = 503 }
        a.edit { $0.normal.cursorSpeed = 0.52 }; await a.pass(.localChange); server.refuse = nil; await a.pass()
        let revision = server.revision
        server.duringPassword = { server.refuse = 503 }
        await a.sync.changePassword(current: "a long fixture password", new: "another fixture password")
        check(a.sync.error != nil && server.revision == revision)
        server.refuse = nil; await a.pass()
        check(server.revision == revision + 1, "left sealed with the old password")
        await b.pass(); await b.sync.authenticate(email: "pair@example.com", password: "another fixture password", create: false)
        check(b.sync.blocked == nil && b.sync.error == nil && b.tree == a.tree, b.sync.blocked ?? b.sync.error ?? "")

        // Choosing another home in the middle of a sync starts there right away.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rota-sync-switch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let d = TestMac("D", server: server, start: base, folder: root)
        await d.signIn(password: "another fixture password")
        server.during = { @MainActor in d.sync.choose(.local); try? await Task.sleep(nanoseconds: 50_000_000) }
        await d.pass()
        check(FileManager.default.fileExists(atPath: d.sync.localFile.path), "the new home waited for the next poll")
        for mac in [a, b, c, d] { await mac.sync.prepareToQuit() }
    }

    /// Two Macs edited offline; iCloud kept one version and set the other aside.
    @MainActor static func conflictCopies(_ base: AppConfiguration) async throws {
        let server = FakeSyncServer(), fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rota-sync-conflict-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let folders = ["g", "h"].map { root.appendingPathComponent($0) }
        for folder in folders { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let conflicts: @Sendable (URL) -> [SettingsFile.ConflictCopy] = { file in
            let copy = file.deletingLastPathComponent().appendingPathComponent("aside")
            guard fm.fileExists(atPath: copy.path) else { return [] }
            return [.init(url: copy, modified: Date()) { try? fm.removeItem(at: copy) }]
        }
        let g = TestMac("G", server: server, start: base, folder: folders[0], conflicts: conflicts)
        let h = TestMac("H", server: server, start: base, folder: folders[1], conflicts: conflicts)
        g.sync.start(); g.sync.choose(.local); await g.sync.syncNowPressed()
        try fm.copyItem(at: g.sync.localFile, to: h.sync.localFile)
        h.sync.start(); h.sync.choose(.local); await h.sync.syncNowPressed()
        g.edit { $0.normal.cursorSpeed = 0.61 }; await g.pass(.localChange)
        h.edit { $0.normal.scrollMultiplier = 0.62 }; await h.pass(.localChange)
        // The same outcome arrives on both: G's version is current, H's is aside.
        let kept = try Data(contentsOf: g.sync.localFile), aside = try Data(contentsOf: h.sync.localFile)
        for folder in folders {
            try kept.write(to: folder.appendingPathComponent("settings.yaml")); try aside.write(to: folder.appendingPathComponent("aside"))
        }
        for mac in [g, h] {
            await mac.pass(.fileChange)
            check(mac.sync.error == nil && mac.speed == 61 && mac.scroll == 62, "\(mac.speed) \(mac.scroll) \(mac.sync.error ?? "")")
            check(!fm.fileExists(atPath: mac.sync.localFolder.appendingPathComponent("aside").path))
        }
        check(try Data(contentsOf: g.sync.localFile) == Data(contentsOf: h.sync.localFile))
        for mac in [g, h] { await mac.sync.prepareToQuit() }
    }
}
