import CoreServices
import Foundation

/// The settings as one plain `settings.yaml` in a folder the person owns: iCloud
/// Drive, Dropbox, a git repository, or just this Mac. API keys never enter the
/// file; they come from `~/.env`.
actor SettingsFile {
    /// Another version of the file that a sync service set aside.
    struct ConflictCopy {
        var url: URL
        var modified: Date
        var retire: () -> Void
        static func iCloud(_ file: URL) -> [Self] {
            (NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []).map { version in
                Self(url: version.url, modified: version.modificationDate ?? .distantPast) { version.isResolved = true; try? version.remove() }
            }
        }
    }
    enum Failure: Error, LocalizedError, Equatable {
        case git(String), notRepository, gitUnavailable, downloading, tooLarge
        var errorDescription: String? {
            switch self {
            case .git(let output): return output.isEmpty ? "git failed." : output
            case .notRepository: return "This folder is not a git repository."
            case .gitUnavailable: return "git is not installed. Install the Xcode command line tools (xcode-select --install)."
            case .downloading: return "Waiting for settings.yaml to download from your cloud drive."
            case .tooLarge: return "settings.yaml is larger than 1 MB."
            }
        }
    }
    static let name = "settings.yaml"
    static let maximumBytes = 1_048_576
    nonisolated let folder: URL
    nonisolated var file: URL { folder.appendingPathComponent(Self.name) }
    private let git: GitRunner
    private let device: String
    private(set) var gitMessage: String?
    /// iCloud conflict versions already folded in; retired once the result is saved.
    private var combined: [ConflictCopy] = []
    private let conflicts: @Sendable (URL) -> [ConflictCopy]

    init(folder: URL, git: GitRunner = GitRunner(), device: String = "this Mac",
         conflicts: @escaping @Sendable (URL) -> [ConflictCopy] = ConflictCopy.iCloud) {
        // Dotfile setups link the folder or the file; follow the link instead of replacing it.
        self.folder = folder.resolvingSymlinksInPath()
        self.git = git; self.device = device; self.conflicts = conflicts
    }

    // MARK: Read and write

    func exists() -> Bool { FileManager.default.fileExists(atPath: file.path) }
    func read() throws -> (data: Data, modified: Date)? {
        var url = file
        url.removeAllCachedResourceValues()
        if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus, status != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw Failure.downloading
        }
        guard exists() else {
            // Older iCloud placeholders hide the file behind another name.
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("." + Self.name + ".icloud").path) {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw Failure.downloading
            }
            return nil
        }
        return try coordinated(url, writing: false) { url in
            let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
            guard (attributes[.size] as? NSNumber)?.intValue ?? 0 <= Self.maximumBytes else { throw Failure.tooLarge }
            return (try Data(contentsOf: url), attributes[.modificationDate] as? Date ?? Date())
        }
    }
    static func document(_ data: Data, modified: Date, by name: String = "settings.yaml") throws -> SyncDocument {
        let configuration = try AppConfiguration.parse(String(decoding: data, as: UTF8.self))
        return SyncDocument(editedAt: modified.timeIntervalSince1970, editedBy: name, tree: try PortableSettings.tree(configuration))
    }

    /// Reads the file and folds in every other copy a sync service left behind.
    /// `base` is the version those copies started from.
    func fetch(known: String?, base: SettingsTree?) throws -> SyncRemote {
        guard let (data, modified) = try read() else {
            // Saving would create whatever file the link names, wherever that is.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil {
                return SyncRemote(token: "", content: .unreadable("settings.yaml is a link to a file that does not exist. Fix the link, or replace it with this Mac’s settings to create that file."))
            }
            return SyncRemote(token: "", content: .empty)
        }
        let token = SyncFiles.digest(data)
        let copies = conflicts(file)
        combined = []
        if token == known, copies.isEmpty { return SyncRemote(token: token, content: .unchanged) }
        do {
            var document = try Self.document(data, modified: modified)
            let original = document.tree
            for copy in copies {
                guard let data = try? Data(contentsOf: copy.url),
                      let other = try? Self.document(data, modified: copy.modified) else { continue }
                document = try Self.combine(document, other, base: base)
                combined.append(copy)
            }
            return SyncRemote(token: token, content: .document(document), needsWrite: document.tree != original || !combined.isEmpty)
        } catch {
            return SyncRemote(token: token, content: .unreadable("settings.yaml can’t be loaded: \(error.localizedDescription) Fix the file, or replace it with this Mac’s settings."))
        }
    }
    static func combine(_ mine: SyncDocument, _ theirs: SyncDocument, base: SettingsTree?) throws -> SyncDocument {
        let merged = try SettingsMerge.resolve(base: base ?? .object([:]), local: mine.tree, remote: theirs.tree,
                                               preferLocal: mine.editedAt >= theirs.editedAt, activeID: nil)
        return SyncDocument(editedAt: max(mine.editedAt, theirs.editedAt), editedBy: theirs.editedAt > mine.editedAt ? theirs.editedBy : mine.editedBy, tree: merged.tree)
    }

    /// Replaces the version `token` names; "" means there was no file.
    func write(_ tree: SettingsTree, token: String) throws -> String {
        let current = try read().map { SyncFiles.digest($0.data) } ?? ""
        guard current == token else { throw SyncFailure.raced }
        let data = Data(try PortableSettings.configuration(tree, activeID: nil).yaml().utf8)
        guard data.count <= Self.maximumBytes else { throw Failure.tooLarge }
        let digest = SyncFiles.digest(data)
        if digest != current {
            // Replacing a file Rota could not read: keep it next to the new one.
            if let old = try read()?.data, (try? AppConfiguration.parse(String(decoding: old, as: UTF8.self))) == nil {
                try old.write(to: folder.appendingPathComponent("settings-unreadable.yaml"), options: .atomic)
            }
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try coordinated(file, writing: true) { url in
                let target = url.resolvingSymlinksInPath()
                try data.write(to: target, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
        }
        for copy in combined { copy.retire() }
        combined = []
        return digest
    }
    /// Takes turns with iCloud and other sync services, but only in their folders.
    private func coordinated<T>(_ url: URL, writing: Bool, _ body: (URL) throws -> T) throws -> T {
        guard url.path.contains("/Library/Mobile Documents/") || url.path.contains("/Library/CloudStorage/") else { return try body(url) }
        var result: Swift.Result<T, Error>?, failure: NSError?
        let coordinator = NSFileCoordinator()
        if writing { coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { url in result = Swift.Result { try body(url) } } }
        else { coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { url in result = Swift.Result { try body(url) } } }
        if let failure { throw failure }
        guard let result else { throw SyncFailure.cancelled }
        return try result.get()
    }

    // MARK: git

    var isRepository: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) }
    func remoteName() async -> String? {
        guard isRepository, let output = try? await git.run(["remote"], in: folder) else { return nil }
        let remotes = output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        return remotes.contains("origin") ? "origin" : remotes.first
    }
    func initializeRepository() async throws {
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try await git.run(["init", "-q"], in: folder)
        let ignore = folder.appendingPathComponent(".gitignore")
        if !FileManager.default.fileExists(atPath: ignore.path) {
            try Data("backup/\n*.encrypted\n.DS_Store\n".utf8).write(to: ignore, options: .atomic)
        }
    }
    private func commit() async throws -> Bool {
        let paths = [Self.name, ".gitignore"].filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        guard !paths.isEmpty else { return false }
        try await git.run(["add", "--"] + paths, in: folder)
        guard try await !git.run(["status", "--porcelain", "--"] + paths, in: folder).isEmpty else { return false }
        try await git.run(["commit", "-q", "-m", "Rota settings from \(device)", "--"] + paths, in: folder)
        return true
    }
    /// The branch other Macs push to: the one configured, or else the branch of
    /// the same name on `remote`, for a folder joined with `git remote add`.
    private func upstream(_ remote: String) async -> String? {
        if let configured = try? await git.run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: folder) { return configured }
        guard let branch = try? await git.run(["symbolic-ref", "--short", "HEAD"], in: folder),
              (try? await git.run(["rev-parse", "--verify", "-q", "refs/remotes/\(remote)/\(branch)"], in: folder)) != nil else { return nil }
        return remote + "/" + branch
    }
    /// The person's own unfinished git work is theirs: committing into a rebase
    /// or aborting a merge they are resolving would destroy it.
    private func requireIdleRepository() async throws {
        let path = try await git.run(["rev-parse", "--absolute-git-dir"], in: folder)
        let unfinished = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"]
        if unfinished.contains(where: { FileManager.default.fileExists(atPath: path + "/" + $0) }) {
            throw Failure.git("A git merge or rebase is unfinished in this folder. Finish it, then sync again.")
        }
        guard (try? await git.run(["symbolic-ref", "-q", "HEAD"], in: folder)) != nil else {
            throw Failure.git("This git repository is not on a branch. Check one out, then sync again.")
        }
    }
    /// Brings in commits from other Macs. Two histories that both changed the
    /// settings are combined setting by setting, not line by line.
    func pull() async throws {
        guard isRepository else { throw Failure.notRepository }
        guard let remote = await remoteName() else { gitMessage = "No remote configured."; return }
        try await requireIdleRepository()
        try await git.run(["fetch", "-q"] + (await upstream(remote) == nil ? [remote] : []), in: folder)
        guard let upstream = await upstream(remote) else { gitMessage = "Nothing to pull yet."; return }
        // Links are followed, so one that arrives in a commit could point Rota at any
        // file on this Mac. Only a link this repository already has is kept.
        func entry(_ commit: String) async -> String? { try? await git.run(["ls-tree", commit, "--", Self.name], in: folder) }
        if let incoming = await entry(upstream), incoming.hasPrefix("120000 "), await entry("HEAD") != incoming {
            throw Failure.git("In \(upstream), settings.yaml was replaced by a symbolic link. Rota did not pull it. Restore the file there, then sync again.")
        }
        // A mistake in the file is for the person to fix, not for a merge to replace.
        if let current = try read() { _ = try Self.document(current.data, modified: current.modified) }
        if (try? await git.run(["rev-parse", "--verify", "-q", "HEAD"], in: folder)) == nil, try await !commit() {
            try await git.run(["merge", "-q", "--ff-only", upstream], in: folder)
            gitMessage = "Pulled from \(upstream)."; return
        }
        let counts = try await git.run(["rev-list", "--left-right", "--count", "HEAD...\(upstream)"], in: folder).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2, counts[1] > 0 else { gitMessage = "Up to date with \(upstream)."; return }
        _ = try await commit() // An uncommitted edit would stop git from merging.
        let ahead = try await git.run(["rev-list", "--count", "\(upstream)..HEAD"], in: folder)
        if ahead == "0" {
            try await git.run(["merge", "-q", "--ff-only", upstream], in: folder)
        } else {
            func version(_ commit: String) async throws -> SyncDocument? {
                guard let text = try? await git.run(["show", "\(commit):./\(Self.name)"], in: folder) else { return nil }
                let stamp = (try? await git.run(["log", "-1", "--format=%ct", commit, "--", Self.name], in: folder)).flatMap(Double.init) ?? 0
                return try Self.document(Data(text.utf8), modified: Date(timeIntervalSince1970: stamp))
            }
            // No common commit: this folder was set up separately. Joining loads
            // the shared copy, as the first sync does everywhere else.
            let ancestor = try? await git.run(["merge-base", "HEAD", upstream], in: folder)
            let mine = try? await version("HEAD"), theirs: SyncDocument?
            do { theirs = try await version(upstream) }
            catch { throw Failure.git("The settings.yaml in \(upstream) can’t be loaded: \(error.localizedDescription) Update Rota on this Mac or fix that file, then sync again.") }
            let combined: SyncDocument?
            if let ancestor, let mine, let theirs { combined = try Self.combine(mine, theirs, base: (try? await version(ancestor))?.tree) }
            else { combined = ancestor == nil ? theirs ?? mine : mine ?? theirs }
            do { try await git.run(["merge", "-q", "--no-edit", "-X", "ours"] + (ancestor == nil ? ["--allow-unrelated-histories"] : []) + [upstream], in: folder) }
            catch {
                _ = try? await git.run(["merge", "--abort"], in: folder)
                throw Failure.git("Other files in this repository conflict. Resolve them with git, then sync again. " + error.localizedDescription)
            }
            if let combined, let current = try read() { _ = try write(combined.tree, token: SyncFiles.digest(current.data)); _ = try await commit() }
        }
        gitMessage = "Pulled from \(upstream)."
    }
    /// Commits settings.yaml when it changed and pushes when there is a remote,
    /// combining with another Mac's push that got there first.
    func commitAndPush() async throws {
        guard isRepository else { throw Failure.notRepository }
        try await requireIdleRepository()
        let committed = try await commit()
        guard let remote = await remoteName() else { gitMessage = committed ? "Committed." : "Nothing new to commit."; return }
        let branch = try await git.run(["symbolic-ref", "--short", "HEAD"], in: folder)
        if !committed, let upstream = await upstream(remote), (try? await git.run(["rev-list", "--count", "\(upstream)..HEAD"], in: folder)) == "0" {
            gitMessage = "Nothing new to commit."; return
        }
        do { try await git.run(["push", "-q", "-u", remote, branch], in: folder) }
        catch {
            try await pull()
            try await git.run(["push", "-q", "-u", remote, branch], in: folder)
        }
        gitMessage = "Pushed to \(remote)."
    }
}

/// Runs git non-interactively with a bounded wait. Output is returned for the
/// settings pane; nothing is logged.
struct GitRunner: Sendable {
    var executable = "/usr/bin/git"
    var timeout: TimeInterval = 30
    @discardableResult
    func run(_ arguments: [String], in directory: URL) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw SettingsFile.Failure.gitUnavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-C", directory.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ASKPASS"] = "/usr/bin/true"
        environment["SSH_ASKPASS_REQUIRE"] = "never"
        process.environment = environment
        let limit = timeout
        // Waiting happens on a plain thread: `waitUntilExit` needs a run loop and
        // can miss the exit, and hang for good, on a Swift concurrency thread.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try Self.wait(for: process, limit: limit, name: arguments.first ?? "") })
            }
        }
    }
    private static func wait(for process: Process, limit: TimeInterval, name: String) throws -> String {
        // Both pipes are read while git runs: a settings file is larger than a
        // pipe buffer, and git would wait forever for somebody to read the rest.
        let output = PipeReader(), errors = PipeReader(), exited = DispatchSemaphore(value: 0)
        process.standardOutput = output.pipe; process.standardError = errors.pipe
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        if exited.wait(timeout: .now() + limit) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw SettingsFile.Failure.git("git \(name) timed out after \(Int(limit)) s.")
        }
        let out = output.finish(), err = errors.finish()
        guard process.terminationStatus == 0 else {
            throw SettingsFile.Failure.git((err + out).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
private final class PipeReader: @unchecked Sendable {
    let pipe = Pipe()
    private let lock = NSLock(), closed = DispatchSemaphore(value: 0)
    private var data = Data()
    init() {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { handle.readabilityHandler = nil; return }
            if chunk.isEmpty { handle.readabilityHandler = nil; closed.signal() }
            else { lock.withLock { self.data.append(chunk) } }
        }
    }
    deinit { pipe.fileHandleForReading.readabilityHandler = nil }
    /// Everything git printed. A helper git leaves running, such as a shared ssh
    /// connection, can hold the pipe open, so this does not wait for long.
    func finish() -> String {
        _ = closed.wait(timeout: .now() + 2)
        return lock.withLock { String(decoding: data, as: UTF8.self) }
    }
}

/// Reports changes to one file, however it is changed: replaced by an editor,
/// written in place, or created later by a sync service.
final class SettingsFileWatcher {
    private var stream: FSEventStreamRef?
    private let name: String
    private let onChange: @Sendable () -> Void
    init?(folder: URL, name: String = SettingsFile.name, onChange: @escaping @Sendable () -> Void) {
        self.name = name; self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<SettingsFileWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if paths.contains(where: { ($0 as NSString).lastPathComponent == watcher.name }) { watcher.onChange() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.resolvingSymlinksInPath().path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }
    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        self.stream = nil
    }
    deinit { stop() }
}
