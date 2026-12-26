import AppKit
import Combine
import Foundation
import Network

/// Why a cycle runs. Local-change cycles cost nothing when no portable setting
/// changed since the last one.
enum SyncTrigger: Sendable { case launch, localChange, poll, wake, network, manual, activity, fileChange }
/// Settings this Mac had before sync, an import or a restore replaced them.
struct SettingsHistoryEntry: Codable, Identifiable, Equatable {
    var date: Date
    var reason: String
    var settings: Data
    var id: Date { date }
}
private struct SyncNotModified: Error {}

private final class SyncRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward a session token to a redirect destination.
    }
}
private struct CloudSettings: Codable {
    var yaml: String?
    var revision: Int
    var updatedAt: Double?
}
struct SyncAPIError: LocalizedError {
    var status: Int
    var message: String
    var errorDescription: String? { message }
}

/// Injectable credentials keep tests away from the login Keychain.
struct SyncCredentials {
    var read: (String) async throws -> SyncAccount?
    var save: (SyncAccount, String) async throws -> Void
    var remove: (String) async throws -> Void
    var unlock: ((String) async throws -> SyncAccount?)? = nil
    static var keychain: Self {
        Self(read: { server in try await CredentialWorker.shared.run { try SyncKeychain.read(server: server) } },
             save: { account, server in try await CredentialWorker.shared.run { try SyncKeychain.save(account, server: server) } },
             remove: { server in try await CredentialWorker.shared.run { try SyncKeychain.remove(server: server) } },
             unlock: { server in try await CredentialWorker.shared.run { try SyncKeychain.read(server: server, allowInteraction: true) } })
    }
    static var none: Self { Self(read: { _ in nil }, save: { _, _ in }, remove: { _ in }) }
}

/// Keeps this Mac's settings and one shared copy the same. The shared copy is
/// either the encrypted cloud document or a plain `settings.yaml`; both go
/// through the same cycle:
///
/// 1. read the shared copy;
/// 2. merge it with this Mac's settings against the version both last agreed on;
/// 3. apply the result here if it differs, and write it back if it differs there.
///
/// Edits on two Macs combine. A copy that cannot be read is never replaced
/// without asking, and whatever sync replaces here can be undone.
@MainActor final class SettingsSync: ObservableObject {
    static let modeKey = SyncSecrets.modeKey
    static let folderKey = "sync.localFolder"
    static let gitCommitKey = "sync.git.autoCommit"
    static let gitPullKey = "sync.git.autoPull"
    static let pollInterval: UInt64 = 300
    static let retryInterval: UInt64 = 30
    static let activityCheckInterval: TimeInterval = 15
    /// Lets a swipe finish before settings can change under it.
    static let activityDelay: UInt64 = 2
    static let historyKey = "sync.history.v1"
    static let historyLimit = 10
    nonisolated static let defaultLocalFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/rota", isDirectory: true)
    /// The default folder while the app was named Rotagivan.
    nonisolated static let legacyDefaultLocalFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/rotagivan", isDirectory: true)
    /// The default folder, moving a Rotagivan folder into place the first time
    /// it is needed. If the move is refused the old folder stays in use, so no
    /// settings file goes out of sight.
    nonisolated static func resolveDefaultLocalFolder(legacy: URL = legacyDefaultLocalFolder, current: URL = defaultLocalFolder) -> URL {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard !fm.fileExists(atPath: current.path),
              fm.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue else { return current }
        do {
            try fm.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: legacy, to: current)
            return current
        } catch { return legacy }
    }

    @Published private(set) var mode: SyncMode?
    @Published private(set) var account: SyncAccount?
    @Published private(set) var restoringLogin = false
    @Published private(set) var credentialsReady = false
    @Published private(set) var busy = false
    @Published private(set) var manualSyncing = false
    @Published private(set) var error: String?
    /// The last sign-in was refused, so the account may predate derived logins.
    @Published private(set) var signInRefused = false
    @Published private(set) var syncStatus = "Choose where your settings live."
    /// What the last merge did, when it is worth knowing.
    @Published private(set) var notice: String?
    /// The shared copy needs a decision: why sync is paused.
    @Published private(set) var blocked: String?
    @Published private(set) var history: [SettingsHistoryEntry] = []
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastSave: Date?
    /// Names of API keys saved in the cloud document (values are never published).
    @Published private(set) var savedSecretNames: Set<String> = []
    // Local mode
    @Published private(set) var localFolder: URL
    @Published private(set) var isGitRepository = false
    @Published private(set) var gitRemote: String?
    @Published private(set) var gitOutput: String?
    @Published var gitAutoCommit: Bool { didSet { defaults.set(gitAutoCommit, forKey: Self.gitCommitKey) } }
    @Published var gitAutoPull: Bool { didSet { defaults.set(gitAutoPull, forKey: Self.gitPullKey) } }

    /// Whether the signed-in account can decrypt (has the password-derived key).
    var unlocked: Bool { account?.master != nil }
    var localFile: URL { localFolder.appendingPathComponent("settings.yaml") }
    private(set) var networkRequests = 0
    private(set) var notModifiedResponses = 0
    let automatic: Bool

    private let store: SettingsStore
    private let hid: NavigatorHIDManager
    private let defaults: UserDefaults
    private let credentials: SyncCredentials
    private let server: String
    private let session: URLSession
    private let transport: (URLRequest) async throws -> (Data, URLResponse)
    private let snapshot: () -> AppConfiguration
    private let applyOverride: ((AppConfiguration) -> Void)?
    private let deviceName: String
    private let git: GitRunner
    private let conflicts: @Sendable (URL) -> [SettingsFile.ConflictCopy]
    private var local: SettingsFile?
    private var watcher: SettingsFileWatcher?
    private var observers = Set<AnyCancellable>()
    private var pollLoop: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var networkSatisfied = true
    private var consecutiveFailures = 0
    private var lastActivityCheck: Date?
    private var running = false
    /// A cycle was asked for while another ran.
    private var again: SyncTrigger?
    private var activityTask: Task<Void, Never>?
    private var started = false
    private var shuttingDown = false
    private var restoreTask: Task<Void, Never>?
    private var generation = UUID()
    /// Counts store changes, so a cycle can tell that settings moved under it.
    private var edits = 0
    private var retryTask: Task<Void, Never>?

    init(store: SettingsStore, hid: NavigatorHIDManager, defaults: UserDefaults = .standard, automatic: Bool = false,
         server: String? = nil, credentials: SyncCredentials = .keychain,
         transport: ((URLRequest) async throws -> (Data, URLResponse))? = nil,
         snapshot: (() -> AppConfiguration)? = nil, apply: ((AppConfiguration) -> Void)? = nil,
         localFolder: URL? = nil, git: GitRunner = GitRunner(),
         conflicts: @escaping @Sendable (URL) -> [SettingsFile.ConflictCopy] = SettingsFile.ConflictCopy.iCloud,
         deviceName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName) {
        self.store = store; self.hid = hid; self.defaults = defaults; self.automatic = automatic
        self.credentials = credentials
        self.server = server ?? Bundle.main.object(forInfoDictionaryKey: "RotaSyncURL") as? String ?? ""
        let session = URLSession(configuration: .ephemeral, delegate: SyncRedirectBlocker(), delegateQueue: nil)
        self.session = session
        self.transport = transport ?? { try await session.data(for: $0) }
        self.snapshot = snapshot ?? { AppConfiguration(store: store) }
        applyOverride = apply
        self.git = git; self.conflicts = conflicts
        self.deviceName = String(deviceName.prefix(64))
        mode = defaults.string(forKey: Self.modeKey).flatMap(SyncMode.init(rawValue:))
        self.localFolder = localFolder ?? defaults.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultLocalFolder
        gitAutoCommit = defaults.object(forKey: Self.gitCommitKey) as? Bool ?? true
        gitAutoPull = defaults.object(forKey: Self.gitPullKey) as? Bool ?? true
        savedSecretNames = Set(SyncSecrets.stored(defaults).filter { !$0.value.isEmpty }.keys)
        history = defaults.data(forKey: Self.historyKey).flatMap { try? JSONDecoder().decode([SettingsHistoryEntry].self, from: $0) } ?? []
        if mode == .local { adoptLegacyDefaultFolder() }
        hid.onExplorerUsed = { [weak self] in self?.noteUse() }
        hid.onSyncSettings = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.start()
                await self.syncNowPressed()
                if let error = self.error { AppExplorerController.showWindowError(error, title: "Sync settings") }
            }
        }
        updateStatusForMode()
    }

    // MARK: Mode

    func choose(_ newMode: SyncMode) {
        guard newMode != mode else { return }
        mode = newMode
        defaults.set(newMode.rawValue, forKey: Self.modeKey)
        error = nil; notice = nil; blocked = nil; consecutiveFailures = 0
        local = nil; watcher?.stop(); watcher = nil
        updateStatusForMode()
        if started { Task { await synchronizeAutomatically(trigger: .manual) } }
    }
    /// Back to "nothing chosen". A cloud account stays signed in; the next
    /// choice of Cloud resumes without a password.
    func leaveMode() {
        mode = nil
        defaults.removeObject(forKey: Self.modeKey)
        local = nil; watcher?.stop(); watcher = nil
        error = nil; notice = nil; blocked = nil
        updateStatusForMode()
    }
    private func updateStatusForMode() {
        switch mode {
        case nil: syncStatus = "Choose where your settings live."
        case .cloud:
            if account == nil { syncStatus = "Sign in to sync your settings and API keys." }
            else if !unlocked { syncStatus = "Enter your password to unlock sync on this Mac." }
            else { syncStatus = "Syncing…" }
        case .local: syncStatus = "Saving to " + localFolder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !started, !shuttingDown else { return }; started = true
        restoreLogin()
        guard automatic else { return }
        let changes = Publishers.Merge(store.objectWillChange, ShortcutSettings.shared.objectWillChange)
        changes.sink { [weak self] _ in self?.edits += 1 }.store(in: &observers)
        changes.debounce(for: .milliseconds(750), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { await self?.synchronizeAutomatically(trigger: .localChange) } }
            .store(in: &observers)
        pollLoop = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                await self?.synchronizeAutomatically(trigger: first ? .launch : .poll)
                first = false
                do { try await Task.sleep(nanoseconds: Self.pollInterval * 1_000_000_000) } catch { return }
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.synchronizeAutomatically(trigger: .wake) }
        }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.noteUse() }.store(in: &observers)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let regained = satisfied && !self.networkSatisfied
                self.networkSatisfied = satisfied
                if regained { await self.synchronizeAutomatically(trigger: .network) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.rota.sync.network", qos: .utility))
        pathMonitor = monitor
    }
    var pollDelay: UInt64 {
        consecutiveFailures == 0 ? Self.pollInterval : min(300, Self.retryInterval << UInt64(min(consecutiveFailures, 4)))
    }
    func noteUse() {
        guard automatic, started, !shuttingDown,
              lastActivityCheck.map({ Date().timeIntervalSince($0) >= Self.activityCheckInterval }) ?? true else { return }
        lastActivityCheck = Date()
        activityTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: Self.activityDelay * 1_000_000_000) } catch { return }
            await self?.synchronizeAutomatically(trigger: .activity)
        }
    }
    func prepareToQuit() async {
        pollLoop?.cancel(); pollLoop = nil
        activityTask?.cancel(); activityTask = nil
        retryTask?.cancel(); retryTask = nil
        pathMonitor?.cancel(); pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        watcher?.stop(); watcher = nil
        try? await (defaults as? EncryptedPreferences)?.flush()
        shuttingDown = true
        generation = UUID()
        restoreTask?.cancel(); restoreTask = nil
        restoringLogin = false; credentialsReady = false; busy = false
        session.invalidateAndCancel()
    }

    // MARK: Account

    func retryLoginRestore() {
        guard started, !shuttingDown, !restoringLogin, !credentialsReady else { return }
        restoreLogin(interactive: true)
    }
    func awaitLoginRestore() async { await restoreTask?.value }
    private func restoreLogin(interactive: Bool = false) {
        generation = UUID()
        let token = generation
        restoringLogin = true; credentialsReady = false; error = nil
        let read = interactive ? (credentials.unlock ?? credentials.read) : credentials.read, server = server
        restoreTask = Task { [weak self] in
            do {
                let restored = try await read(server)
                guard let self, self.isCurrent(token) else { return }
                self.account = restored
                self.credentialsReady = true; self.restoringLogin = false
                self.updateStatusForMode()
                if self.automatic { Task { await self.synchronizeAutomatically(trigger: .launch) } }
            } catch {
                guard let self, self.isCurrent(token) else { return }
                self.restoringLogin = false
                if self.mode == .cloud { self.error = error.localizedDescription }
            }
        }
    }
    private func isCurrent(_ token: UUID) -> Bool { !shuttingDown && generation == token && !Task.isCancelled }

    /// Sign in or create the account. The server receives a key derived from the
    /// password, never the password itself. Only `olderAccount`, which the person
    /// confirms, sends the password as typed: accounts made before 1.1.248 use it,
    /// and are moved to the derived key at once. Doing that on every refusal would
    /// give the server the password, and so the settings key, after any typo.
    func authenticate(email rawEmail: String, password: String, create: Bool, olderAccount: Bool = false) async {
        guard credentialsReady, !busy, !shuttingDown else { return }
        busy = true; error = nil
        do {
            let email = try SyncCrypto.normalizedEmail(rawEmail)
            let master = try await Task.detached(priority: .userInitiated) { try SyncCrypto.masterKey(email: email, password: password) }.value
            let secret = SyncCrypto.loginSecret(master: master)
            var signed: SyncAccount
            if create {
                signed = try await request("register", method: "POST", payload: ["email": email, "password": secret], token: nil)
            } else {
                do { signed = try await request("login", method: "POST", payload: ["email": email, "password": secret], token: nil) }
                catch let api as SyncAPIError where api.status == 401 && olderAccount {
                    // Legacy account: the server knows the real password. Switch it
                    // to the derived secret so the password never travels again.
                    let legacy: SyncAccount = try await request("login", method: "POST", payload: ["email": email, "password": password], token: nil)
                    signed = try await request("password", method: "POST",
                        payload: ["currentPassword": password, "newPassword": secret], token: legacy.token)
                }
            }
            signed.master = master
            try await credentials.save(signed, server)
            guard !shuttingDown else { return }
            account = signed
            notice = nil; blocked = nil; consecutiveFailures = 0; signInRefused = false
            updateStatusForMode()
        } catch {
            signInRefused = !create && (error as? SyncAPIError)?.status == 401
            self.error = error.localizedDescription
        }
        busy = false
        if error == nil, mode == .cloud { await synchronizeAutomatically(trigger: .manual) }
    }
    func signOut() async {
        guard let signed = account, !busy else { return }
        busy = true
        defer { busy = false }
        do { let _: [String: Bool] = try await request("logout", method: "POST", payload: [:], token: signed.token) } catch {}
        do {
            try await credentials.remove(server)
            account = nil
            SyncSecrets.store([:], defaults); savedSecretNames = []
            defaults.removeObject(forKey: stateKey(cloudID(signed)))
            defaults.removeObject(forKey: legacyStateKey(signed))
            notice = nil; blocked = nil
            updateStatusForMode()
        } catch { self.error = error.localizedDescription }
    }
    func changePassword(current: String, new: String) async {
        guard let signed = account, !busy, let email = try? SyncCrypto.normalizedEmail(signed.email) else { return }
        // Pick up other Macs' edits first; the re-sealed copy replaces the cloud's.
        await syncNowPressed()
        guard error == nil, blocked == nil else { return }
        busy = true
        defer { busy = false }
        do {
            let oldMaster = try await Task.detached { try SyncCrypto.masterKey(email: email, password: current) }.value
            let newMaster = try await Task.detached { try SyncCrypto.masterKey(email: email, password: new) }.value
            // Remembered until it is done: the cloud copy is still sealed with
            // the old key, and nobody else can open it if writing it again fails.
            defaults.set(true, forKey: resealKey(cloudID(signed)))
            var replacement: SyncAccount = try await request("password", method: "POST",
                payload: ["currentPassword": SyncCrypto.loginSecret(master: oldMaster),
                          "newPassword": SyncCrypto.loginSecret(master: newMaster)], token: account?.token ?? signed.token)
            replacement.master = newMaster
            try await credentials.save(replacement, server)
            account = replacement
            busy = false
            await synchronize(trigger: .manual)
        } catch { self.error = error.localizedDescription }
    }
    /// Logins last 30 days. The saved key can renew one silently, so sync only
    /// stops to ask when the password was changed on another Mac.
    private func renewLogin(_ signed: SyncAccount) async throws -> SyncAccount {
        guard let master = signed.master else { throw SyncAPIError(status: 401, message: "Enter your password to resume sync.") }
        do {
            var renewed: SyncAccount = try await request("login", method: "POST",
                payload: ["email": SyncCrypto.normalizedEmail(signed.email), "password": SyncCrypto.loginSecret(master: master)], token: nil)
            renewed.master = master
            guard account?.userID == signed.userID, renewed.userID == signed.userID, !shuttingDown else { throw SyncFailure.cancelled }
            account = renewed
            try? await credentials.save(renewed, server) // The new login works either way.
            return renewed
        } catch let api as SyncAPIError where api.status == 401 {
            // Keep the account so only the password has to be typed again.
            if account?.userID == signed.userID, !shuttingDown {
                var locked = signed; locked.master = nil
                account = locked
                try? await credentials.save(locked, server)
            }
            throw SyncAPIError(status: 401, message: "Your password was changed on another Mac. Enter the new one to resume sync.")
        }
    }
    private func authorized<T: Decodable>(_ userID: String, _ path: String, method: String, payload: [String: Any]? = nil, ifNoneMatch: String? = nil) async throws -> T {
        guard var signed = account, signed.userID == userID, !shuttingDown else { throw SyncFailure.cancelled }
        if signed.master != nil, signed.expiresAt - Date().timeIntervalSince1970 < 3 * 86_400 { signed = (try? await renewLogin(signed)) ?? signed }
        do { return try await request(path, method: method, payload: payload, token: signed.token, ifNoneMatch: ifNoneMatch) }
        catch let api as SyncAPIError where api.status == 401 {
            signed = try await renewLogin(signed)
            return try await request(path, method: method, payload: payload, token: signed.token, ifNoneMatch: ifNoneMatch)
        }
    }

    // MARK: API keys (cloud mode)

    func setSecret(_ name: String, value: String) {
        guard SyncSecrets.names.contains(name) else { return }
        var values = SyncSecrets.stored(defaults)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { values.removeValue(forKey: name) } else { values[name] = trimmed }
        SyncSecrets.store(values, defaults)
        savedSecretNames = Set(values.keys)
        Task { await synchronizeAutomatically(trigger: .localChange) }
    }
    /// Copies the keys found in `~/.env` into the synced document. The file is
    /// read literally and never modified.
    @discardableResult func importSecretsFromEnvironment() -> [String] {
        var imported: [String] = []
        var values = SyncSecrets.stored(defaults)
        for name in SyncSecrets.names {
            guard let value = SyncSecrets.environmentValue(name) else { continue }
            values[name] = value; imported.append(name)
        }
        guard !imported.isEmpty else { return [] }
        SyncSecrets.store(values, defaults)
        savedSecretNames = Set(values.keys)
        Task { await synchronizeAutomatically(trigger: .localChange) }
        return imported
    }
    func environmentSecretNames() -> Set<String> {
        Set(SyncSecrets.names.filter { SyncSecrets.environmentValue($0) != nil })
    }

    // MARK: Local folder

    /// Folders that already reach the person's other Macs, when they exist here.
    static func suggestedFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [(name: String, folder: URL)] {
        let fm = FileManager.default
        var found: [(String, URL)] = []
        let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if fm.fileExists(atPath: iCloud.path) { found.append(("iCloud Drive", iCloud)) }
        let services = (try? fm.contentsOfDirectory(at: home.appendingPathComponent("Library/CloudStorage"), includingPropertiesForKeys: nil)) ?? []
        for service in services.sorted(by: { $0.path < $1.path }) {
            let name = service.lastPathComponent
            if name.hasPrefix("Dropbox") { found.append(("Dropbox", service)) }
            else if name.hasPrefix("OneDrive") { found.append(("OneDrive", service)) }
            else if name.hasPrefix("GoogleDrive") { found.append(("Google Drive", service.appendingPathComponent("My Drive", isDirectory: true))) }
        }
        return found.map { ($0.0, $0.1.appendingPathComponent("Rota", isDirectory: true)) }
    }

    func chooseLocalFolder(_ url: URL) {
        localFolder = url
        defaults.set(url.path, forKey: Self.folderKey)
        local = nil; watcher?.stop(); watcher = nil
        error = nil; notice = nil; blocked = nil
        updateStatusForMode()
        Task { await synchronizeAutomatically(trigger: .manual) }
    }
    func initializeGit() async {
        do { try await localEngine().initializeRepository(); await refreshGitState(localEngine()); await syncNowPressed() }
        catch { self.error = error.localizedDescription }
    }

    /// First use of the default folder: bring a Rotagivan folder forward. Only
    /// local-file mode touches the file system; other modes never move anything.
    private func adoptLegacyDefaultFolder() {
        guard localFolder == Self.defaultLocalFolder else { return }
        localFolder = Self.resolveDefaultLocalFolder()
    }
    private func localEngine() -> SettingsFile {
        if let local { return local }
        adoptLegacyDefaultFolder()
        let engine = SettingsFile(folder: localFolder, git: git, device: deviceName, conflicts: conflicts)
        local = engine
        watch(engine)
        return engine
    }
    private func watch(_ engine: SettingsFile) {
        guard automatic, watcher == nil, FileManager.default.fileExists(atPath: engine.folder.path) else { return }
        watcher = SettingsFileWatcher(folder: engine.folder) { [weak self] in
            Task { @MainActor [weak self] in await self?.synchronizeAutomatically(trigger: .fileChange) }
        }
    }
    private func refreshGitState(_ local: SettingsFile) async {
        isGitRepository = await local.isRepository
        gitRemote = await local.remoteName()
        gitOutput = await local.gitMessage
    }

    // MARK: Cycle

    func syncNowPressed() async {
        guard !manualSyncing else { return }
        manualSyncing = true
        defer { manualSyncing = false }
        for _ in 0..<600 where running || busy { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard !shuttingDown else { return }
        await synchronizeAutomatically(trigger: .manual)
    }

    func synchronizeAutomatically(trigger: SyncTrigger = .manual) async { await synchronize(trigger: trigger) }
    /// The person chose to resolve `blocked` by keeping this Mac's settings.
    func replaceSharedCopy() async {
        for _ in 0..<600 where running || busy { try? await Task.sleep(nanoseconds: 50_000_000) }
        await synchronize(trigger: .manual, replaceShared: true)
    }

    /// Serialized; never runs two cycles at once, and never forgets a request
    /// that arrived during one. Every cycle ends in "up to date", a decision for
    /// the person, or an error with a retry.
    private func synchronize(trigger: SyncTrigger, replaceShared: Bool = false) async {
        guard !shuttingDown, let requested = mode else { return }
        if running || busy { if trigger != .poll { again = trigger }; return }
        if requested == .cloud, !credentialsReady {
            // The Keychain can be locked at login; keep trying without a prompt.
            if started, !restoringLogin, trigger != .localChange { restoreLogin() }
            return
        }
        running = true
        defer { running = false }
        repairSettings()
        var trigger = trigger, replaceShared = replaceShared
        repeat {
            again = nil
            do {
                let checked: Bool
                switch mode {
                case .cloud: checked = try await cloudCycle(trigger: trigger, replaceShared: replaceShared)
                case .local: checked = try await localCycle(trigger: trigger, replaceShared: replaceShared)
                case nil: return
                }
                // Most local changes are not edits (switching apps is one). They
                // say nothing about an earlier failure, so it stays on screen.
                if checked { consecutiveFailures = 0; error = nil }
            } catch {
                guard !shuttingDown else { return }
                report(error)
                // Interrupted by a new home or account: that request is waiting.
                if again == nil { return }
            }
            trigger = again ?? trigger; replaceShared = false
        } while again != nil
    }
    private func report(_ failure: Error) {
        switch failure {
        case SyncFailure.cancelled: updateStatusForMode()
        case SyncFailure.blocked(let reason):
            blocked = reason; error = nil; syncStatus = "Sync needs your attention"
        case let api as SyncAPIError where api.status == 401:
            error = api.message; updateStatusForMode()
        default:
            consecutiveFailures += 1
            error = "Your settings are safe on this Mac. " + failure.localizedDescription
            let delay = pollDelay
            retryTask?.cancel()
            if automatic {
                retryTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
                    await self?.synchronizeAutomatically(trigger: .poll)
                }
            }
            syncStatus = delay >= 60 ? "Waiting to sync · retrying in \(delay / 60) min" : "Waiting to sync · retrying in \(delay) s"
        }
    }

    private func stateKey(_ home: String) -> String { "sync.state.v3." + SyncFiles.digest(Data(home.utf8)) }
    private func resealKey(_ home: String) -> String { "sync.reseal." + SyncFiles.digest(Data(home.utf8)) }
    private func legacyStateKey(_ account: SyncAccount) -> String { "sync.cloud.v2." + SyncFiles.digest(Data(cloudID(account).utf8)) }
    private func cloudID(_ account: SyncAccount) -> String { server + "/" + account.userID }
    private func loadState(_ home: String) -> SyncState? {
        defaults.data(forKey: stateKey(home)).flatMap { try? SyncState(archived: $0) }
    }
    private func saveState(_ state: SyncState, _ home: String) { defaults.set(try? state.archived(), forKey: stateKey(home)) }

    /// False when there was nothing to do and the shared copy was not looked at.
    private func cloudCycle(trigger: SyncTrigger, replaceShared: Bool) async throws -> Bool {
        guard let signed = account else { syncStatus = "Sign in to sync your settings and API keys."; return false }
        guard let master = signed.master else { syncStatus = "Enter your password to unlock sync on this Mac."; return false }
        let resealing = defaults.bool(forKey: resealKey(cloudID(signed)))
        let email = try SyncCrypto.normalizedEmail(signed.email), userID = signed.userID, activeID = snapshot().activeConfigurationID
        let home = SyncHome(id: cloudID(signed), includesSecrets: true, fetch: { [weak self] known, _ in
            let known = resealing ? nil : known
            guard let self else { throw SyncFailure.cancelled }
            let record: CloudSettings
            do { record = try await self.authorized(userID, "settings", method: "GET", ifNoneMatch: known.map { "\"\($0)\"" }) }
            catch is SyncNotModified { return SyncRemote(token: known ?? "0", content: .unchanged) }
            guard (0..<Int(1) << 53).contains(record.revision) else { throw ConfigurationError("The server sent an invalid revision.") }
            let token = String(record.revision)
            if let known, let known = Int(known), record.revision < known {
                return SyncRemote(token: token, content: .unreadable("The cloud returned an older copy than this Mac already synced."))
            }
            guard let wire = record.yaml else { return SyncRemote(token: token, content: .empty) }
            guard SyncCrypto.isEncrypted(wire) else {
                return SyncRemote(token: token, content: .unreadable("The cloud holds an unencrypted copy from a very old Rota."))
            }
            return await Task.detached(priority: .utility) {
                do {
                    let data = try SyncCrypto.open(wire, master: master, email: email, revision: Int64(record.revision))
                    return SyncRemote(token: token, content: .document(try SyncDocument.decode(data)))
                } catch SyncCrypto.Failure.wrongKey where resealing {
                    return SyncRemote(token: token, content: .empty)
                } catch {
                    let reason = (error as? SyncCrypto.Failure)?.errorDescription
                        ?? "The cloud copy was saved by a different version of Rota. Update Rota on this Mac first. (\(error.localizedDescription))"
                    return SyncRemote(token: token, content: .unreadable(reason))
                }
            }.value
        }, write: { [weak self] document, token in
            guard let self, let revision = Int(token) else { throw SyncFailure.cancelled }
            let wire = try await Task.detached(priority: .utility) {
                try SyncCrypto.seal(document.encode(activeID: activeID), master: master, email: email, revision: Int64(revision) + 1)
            }.value
            do {
                let saved: CloudSettings = try await self.authorized(userID, "settings", method: "PUT", payload: ["yaml": wire, "baseRevision": revision])
                guard saved.revision == revision + 1 else { throw ConfigurationError("The server did not store the settings it was sent.") }
                return String(saved.revision)
            } catch let api as SyncAPIError where api.status == 409 { throw SyncFailure.raced }
        })
        let checked = try await cycle(home, trigger: resealing ? .manual : trigger, replaceShared: replaceShared, stillCurrent: { [weak self] in
            self?.mode == .cloud && self?.account?.userID == userID
        })
        if checked {
            if resealing, account?.master == master { defaults.removeObject(forKey: resealKey(cloudID(signed))) }
            // Once there is a state in this format, the old one would only mislead.
            if defaults.data(forKey: legacyStateKey(signed)) != nil { defaults.removeObject(forKey: legacyStateKey(signed)) }
        }
        return checked
    }

    private func localCycle(trigger: SyncTrigger, replaceShared: Bool) async throws -> Bool {
        let file = localEngine()
        let repository = await file.isRepository
        // A pull that fails (offline, say) must not stop the file itself from syncing.
        var gitFailure: Error?
        if repository, gitAutoPull, !replaceShared, trigger != .fileChange, trigger != .localChange {
            do { try await file.pull() } catch { gitFailure = error }
        }
        let home = SyncHome(id: "file:" + file.folder.path, includesSecrets: false,
            fetch: { known, base in try await file.fetch(known: known, base: base) },
            write: { document, token in try await file.write(document.tree, token: token) })
        guard try await cycle(home, trigger: trigger, replaceShared: replaceShared, stillCurrent: { [weak self] in
            self?.mode == .local && self?.local === file
        }) else { return false }
        watch(file)
        if repository, gitAutoCommit, gitFailure == nil {
            do {
                try await file.commitAndPush()
                // A push that lost the race pulled another Mac's edits in.
                _ = try await cycle(home, trigger: .fileChange, replaceShared: false, stillCurrent: { [weak self] in self?.local === file })
            } catch { gitFailure = error }
        }
        await refreshGitState(file)
        if let gitFailure { throw gitFailure }
        return true
    }

    private func currentTree(_ home: SyncHome) async throws -> SettingsTree {
        let configuration = snapshot(), secrets = home.includesSecrets ? SyncSecrets.stored(defaults) : nil
        return try await Task.detached(priority: .utility) { try PortableSettings.tree(configuration, secrets: secrets) }.value
    }

    private func cycle(_ home: SyncHome, trigger: SyncTrigger, replaceShared: Bool, stillCurrent: () -> Bool) async throws -> Bool {
        var state = loadState(home.id)
        // Record that there is an unsent edit, and when it was made, before
        // anything can fail: the time decides who wins if another Mac also edits.
        let before = try await currentTree(home)
        guard stillCurrent(), !shuttingDown else { throw SyncFailure.cancelled }
        if state == nil { state = try legacyState(home, local: before) }
        func noticeEdit(_ tree: SettingsTree) {
            let digest = tree.digest
            guard var known = state, known.seen != digest else { return }
            known.seen = digest; known.editedAt = Date().timeIntervalSince1970
            state = known; saveState(known, home.id)
        }
        noticeEdit(before)
        if trigger == .localChange, !replaceShared, let state, state.base == before { return false }
        syncStatus = "Syncing…"
        for _ in 0..<6 {
            try await (defaults as? EncryptedPreferences)?.flush()
            var remote = try await home.fetch(replaceShared ? nil : state?.token, state?.ancestor ?? state?.base)
            guard stillCurrent(), !shuttingDown else { throw SyncFailure.cancelled }
            if replaceShared { remote.content = .empty }
            // Settings can change while the shared copy downloads or while the
            // merge runs; plan again until the plan matches what is on screen.
            var plan: SyncPlan, local: SettingsTree, stamp: Int, tries = 0
            repeat {
                stamp = edits
                local = try await currentTree(home)
                guard stillCurrent(), !shuttingDown else { throw SyncFailure.cancelled }
                noticeEdit(local)
                let reading = remote, mine = local, known = state
                let activeID = snapshot().activeConfigurationID, editedAt = state?.editedAt ?? 0
                plan = try await Task.detached(priority: .utility) {
                    try SyncPlan.make(local: mine, remote: reading, state: known, activeID: activeID, localEditedAt: editedAt)
                }.value
                guard stillCurrent(), !shuttingDown else { throw SyncFailure.cancelled }
                tries += 1
            } while stamp != edits && tries < 20
            guard stamp == edits else { return false } // Mid-drag: the pause after it starts another cycle.
            if let configuration = plan.apply {
                remember(plan.kind == .combined ? "Before combining with \(plan.editedBy ?? "another Mac")" : "Before loading settings from \(plan.editedBy ?? "another Mac")")
                if home.includesSecrets { storeSecrets(PortableSettings.secrets(plan.tree)) }
                apply(configuration)
                // What the app kept can differ in detail from what was sent;
                // measuring after applying stops that from looking like an edit.
                local = try PortableSettings.tree(snapshot(), secrets: home.includesSecrets ? SyncSecrets.stored(defaults) : nil)
            }
            var next = SyncState(token: remote.token, base: local, remote: plan.tree, seen: local.digest, editedAt: state?.editedAt ?? 0)
            if !home.includesSecrets, case .unchanged = remote.content { next.ancestor = plan.upload ? state?.ancestor ?? state?.base : state?.ancestor }
            if plan.upload {
                // Until the write succeeds the shared copy is what was just read,
                // so everything else still counts as unsent.
                var editedAt = next.editedAt > 0 ? next.editedAt : Date().timeIntervalSince1970
                if case .document(let document) = remote.content {
                    // The result carries their edits too, so it is as new as the newest.
                    editedAt = max(next.editedAt, document.editedAt)
                    let base = try PortableSettings.tree(PortableSettings.configuration(document.tree, activeID: nil),
                                                         secrets: home.includesSecrets ? PortableSettings.secrets(document.tree) : nil)
                    state = SyncState(token: remote.token, base: base, remote: document.tree, seen: local.digest, editedAt: next.editedAt)
                    saveState(state!, home.id)
                    if !home.includesSecrets { next.ancestor = base }
                }
                let document = SyncDocument(editedAt: editedAt, editedBy: deviceName, tree: plan.tree)
                do { next.token = try await home.write(document, remote.token) }
                catch SyncFailure.raced { continue }
                guard stillCurrent(), !shuttingDown else { throw SyncFailure.cancelled }
                lastSave = Date()
            }
            saveState(next, home.id)
            try await (defaults as? EncryptedPreferences)?.flush()
            blocked = nil; lastChecked = Date()
            describe(plan)
            return true
        }
        throw SyncFailure.raced
    }
    private func describe(_ plan: SyncPlan) {
        let from = plan.editedBy ?? "another Mac"
        switch plan.kind {
        case .upToDate, .sent: syncStatus = "Up to date"
        case .received: syncStatus = "Up to date · loaded from \(from)"; notice = nil
        case .combined: syncStatus = "Up to date · combined with \(from)"; notice = nil
        }
        if plan.tookWholeSide {
            notice = "The edits on this Mac and \(from) could not be combined, so the newer settings were kept."
        } else if !plan.conflicts.isEmpty {
            let shown = plan.conflicts.prefix(3).joined(separator: ", "), rest = plan.conflicts.count - 3
            notice = "Both this Mac and \(from) changed \(shown)\(rest > 0 ? " and \(rest) more" : ""). The newer edit was kept."
        }
    }
    /// Carries on from the previous sync format. It stored no merge base, so
    /// when both sides changed, everything on either side is kept.
    private func legacyState(_ home: SyncHome, local: SettingsTree) throws -> SyncState? {
        struct Legacy: Codable { var revision: Int64; var fingerprint: String; var localEditedAt: Double }
        guard home.includesSecrets, let account else { return nil }
        guard let data = defaults.data(forKey: legacyStateKey(account)), let old = try? JSONDecoder().decode(Legacy.self, from: data), !old.fingerprint.isEmpty else { return nil }
        let secrets = SyncSecrets.stored(defaults)
        let secretDigest = SyncFiles.digest(try JSONEncoder().encode(secrets.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }))
        // Nothing unsent: the cloud copy can simply be loaded.
        if try snapshot().syncFingerprint() + "/" + secretDigest == old.fingerprint { return nil }
        let nothing = SettingsTree.object([:])
        return SyncState(token: "0", base: nothing, remote: nothing, seen: local.digest,
                         editedAt: old.localEditedAt > 0 ? old.localEditedAt : Date().timeIntervalSince1970)
    }

    // MARK: History

    /// Keeps what this Mac has now, so whatever comes next can be undone.
    func remember(_ reason: String) {
        guard let data = try? JSONEncoder().encode(snapshot()),
              let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
        history = Array(([SettingsHistoryEntry(date: Date(), reason: reason, settings: packed)] + history).prefix(Self.historyLimit))
        defaults.set(try? JSONEncoder().encode(history), forKey: Self.historyKey)
    }
    /// Restoring is an edit like any other: it syncs to the other Macs.
    func restore(_ entry: SettingsHistoryEntry) throws {
        let data = try (entry.settings as NSData).decompressed(using: .lzfse) as Data
        try load(JSONDecoder().decode(AppConfiguration.self, from: data), reason: "Before restoring older settings")
    }
    /// Replaces this Mac's settings with a file, the defaults or older settings.
    func load(_ configuration: AppConfiguration, reason: String) throws {
        try configuration.validate()
        remember(reason)
        apply(configuration)
        edits += 1
        notice = nil
        Task { await synchronizeAutomatically(trigger: .localChange) }
    }
    func exportedYAML() throws -> String { repairSettings(); return try snapshot().yaml() }
    private var repairChecked = false
    /// Once per launch: a single value outside today's limits would otherwise
    /// make every sync and export fail for good.
    private func repairSettings() {
        guard !repairChecked else { return }
        repairChecked = true
        if let repaired = try? snapshot().repaired() { apply(repaired) }
    }

    // MARK: Apply

    private func storeSecrets(_ values: [String: String]) {
        SyncSecrets.store(values, defaults)
        savedSecretNames = Set(values.keys)
    }
    private func apply(_ config: AppConfiguration) {
        if let encrypted = defaults as? EncryptedPreferences {
            encrypted.transaction { applyUnbatched(config) }
        } else { applyUnbatched(config) }
    }
    private func applyUnbatched(_ config: AppConfiguration) {
        if let applyOverride { applyOverride(config); return }
        var portable = config.settings
        portable.enabled = store.settings.enabled
        portable.launchAtLogin = store.settings.launchAtLogin
        NotificationCenter.default.post(name: .shortcutRecordingStarted, object: nil)
        hid.stop()
        store.replaceSettings(portable)
        let keys = config.shortcuts
        ShortcutSettings.shared.replaceConfiguration(normal: keys.normal, precision: keys.precision,
            actions: keys.actions, additional: keys.additional, profileActions: keys.profileActions,
            holdToActivate: keys.holdToActivate, dragShortcut: keys.dragShortcut,
            defaultID: store.defaultProfileID)
        store.replaceLibrary(config.profiles, activeID: config.activeConfigurationID, shortcuts: keys)
        AppConfiguration.markCurrent(defaults)
        NotificationCenter.default.post(name: .shortcutRecordingStopped, object: nil)
        if store.settings.enabled { hid.start() }
    }

    // MARK: Transport

    private func request<T: Decodable>(_ path: String, method: String, payload: [String: Any]? = nil,
                                      token: String?, ifNoneMatch: String? = nil) async throws -> T {
        guard let base = URL(string: server), base.scheme == "https", base.host != nil else {
            throw ConfigurationError("This build has no configured HTTPS sync server.")
        }
        var request = URLRequest(url: base.appendingPathComponent("v1/" + path))
        request.httpMethod = method; request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let ifNoneMatch {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        }
        if let payload {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        networkRequests += 1
        let (data, response) = try await transport(request)
        guard let response = response as? HTTPURLResponse, data.count <= 4_194_304 else { throw ConfigurationError("Invalid sync response.") }
        if response.statusCode == 304, ifNoneMatch != nil { notModifiedResponses += 1; throw SyncNotModified() }
        guard (200..<300).contains(response.statusCode) else {
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? "Sync request failed (\(response.statusCode))."
            throw SyncAPIError(status: response.statusCode, message: detail)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
