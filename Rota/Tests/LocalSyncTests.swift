import Foundation

extension AppConfiguration { var speed: Double { (settings.normal.cursorSpeed * 1000).rounded() / 10 } }

@main struct LocalSyncTests {
    static func check(_ value: Bool, _ message: String = "", line: UInt = #line) { precondition(value, "line \(line): " + message) }
    static func main() async throws {
        setenv("GIT_AUTHOR_NAME", "Rota Tests", 1); setenv("GIT_AUTHOR_EMAIL", "tests@example.invalid", 1)
        setenv("GIT_COMMITTER_NAME", "Rota Tests", 1); setenv("GIT_COMMITTER_EMAIL", "tests@example.invalid", 1)
        setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1); setenv("GIT_CONFIG_SYSTEM", "/dev/null", 1)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rota-local-sync-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let base = try AppConfiguration.parse(String(contentsOfFile: "Rota/DefaultConfiguration.yaml", encoding: .utf8))
        func tree(_ speed: Double, scroll: Double = 1) throws -> SettingsTree {
            var copy = base; copy.settings.normal.cursorSpeed = speed / 100; copy.settings.normal.scrollMultiplier = scroll
            return try PortableSettings.tree(copy)
        }
        func read(_ file: SettingsFile) async throws -> AppConfiguration {
            guard case .document(let document) = try await file.fetch(known: nil, base: nil).content else { fatalError("no document") }
            return try PortableSettings.configuration(document.tree, activeID: nil)
        }

        // Write, recognise our own write, notice somebody else's.
        let folder = root.appendingPathComponent("config")
        let file = SettingsFile(folder: folder)
        guard case .empty = try await file.fetch(known: nil, base: nil).content else { fatalError() }
        let first = try await file.write(tree(10), token: "")
        check((try fm.attributesOfItem(atPath: file.file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        guard case .unchanged = try await file.fetch(known: first, base: nil).content else { fatalError("own write seen as a change") }
        check(try await file.write(tree(10), token: first) == first, "the same settings give the same file")
        let hand = try String(contentsOf: file.file, encoding: .utf8).replacingOccurrences(of: "cursorSpeed: 0.1\n", with: "cursorSpeed: 0.3\n")
        try Data(hand.utf8).write(to: file.file)
        check(try await read(file).speed == 30, "a hand edit loads")
        do { _ = try await file.write(tree(20), token: first); fatalError("wrote over an unseen change") } catch SyncFailure.raced {}
        // A mistake in the file is explained and never overwritten by itself.
        try Data(hand.replacingOccurrences(of: "cursorSpeed: 0.3", with: "cursorSped: 0.3").utf8).write(to: file.file)
        let broken = try await file.fetch(known: first, base: nil)
        guard case .unreadable(let reason) = broken.content else { fatalError("typo accepted") }
        check(reason.contains("cursorSped"), reason)
        _ = try await file.write(tree(40), token: broken.token)
        check(try String(contentsOf: folder.appendingPathComponent("settings-unreadable.yaml"), encoding: .utf8).contains("cursorSped"), "the broken file is kept")
        // Dotfiles: a linked file is written through, not replaced.
        let dotfiles = root.appendingPathComponent("dotfiles"); try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try fm.moveItem(at: file.file, to: dotfiles.appendingPathComponent("rota.yaml"))
        try fm.createSymbolicLink(at: file.file, withDestinationURL: dotfiles.appendingPathComponent("rota.yaml"))
        let linked = try await file.fetch(known: nil, base: nil)
        _ = try await file.write(tree(50), token: linked.token)
        check(try fm.attributesOfItem(atPath: file.file.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        check(try AppConfiguration.parse(String(contentsOf: dotfiles.appendingPathComponent("rota.yaml"), encoding: .utf8)).speed == 50)

        // The watcher sees replacement, in-place writes and late creation.
        let watched = root.appendingPathComponent("watched"); try fm.createDirectory(at: watched, withIntermediateDirectories: true)
        let counter = Counter()
        let watcher = SettingsFileWatcher(folder: watched) { counter.add() }!
        try await Task.sleep(nanoseconds: 300_000_000)
        let target = watched.appendingPathComponent("settings.yaml")
        for index in 0..<2 {
            let before = counter.value
            if index == 0 { try Data("a".utf8).write(to: target, options: .atomic) }
            else { let handle = try FileHandle(forWritingTo: target); try handle.write(contentsOf: Data("bb".utf8)); try handle.close() }
            for _ in 0..<60 where counter.value == before { try await Task.sleep(nanoseconds: 50_000_000) }
            check(counter.value > before, "change \(index) noticed")
        }
        watcher.stop()

        // Git: two clones that both edited are combined, not refused.
        let git = GitRunner(), remote = root.appendingPathComponent("remote.git")
        try await git.run(["init", "-q", "--bare", remote.path], in: root)
        let one = SettingsFile(folder: root.appendingPathComponent("one"), device: "One")
        try await one.initializeRepository()
        try await git.run(["remote", "add", "origin", remote.path], in: one.folder)
        var tokenOne = try await one.write(tree(10), token: "")
        try await one.commitAndPush()
        check(await one.gitMessage == "Pushed to origin.", await one.gitMessage ?? "")
        try await git.run(["clone", "-q", remote.path, root.appendingPathComponent("two").path], in: root)
        let twoFile = SettingsFile(folder: root.appendingPathComponent("two"), device: "Two")
        var tokenTwo = try await twoFile.fetch(known: nil, base: nil).token
        tokenOne = try await one.write(tree(60), token: tokenOne)
        try await one.commitAndPush()
        tokenTwo = try await twoFile.write(tree(10, scroll: 0.5), token: tokenTwo)
        try await twoFile.commitAndPush()
        for clone in [one, twoFile] {
            try await clone.pull()
            let result = try await read(clone)
            check(result.speed == 60 && result.settings.normal.scrollMultiplier == 0.5, "both edits kept")
        }
        func clone(_ name: String) async throws -> SettingsFile {
            let folder = root.appendingPathComponent(name)
            try await git.run(["clone", "-q", remote.path, folder.path], in: root)
            return SettingsFile(folder: folder, device: name)
        }
        func bytes(_ name: String, in file: SettingsFile) throws -> String { try String(contentsOf: file.folder.appendingPathComponent(name), encoding: .utf8) }
        // A folder joined with `git init` and `git remote add` loads the shared settings and can push.
        for hasFile in [true, false] {
            let joined = SettingsFile(folder: root.appendingPathComponent("joined-\(hasFile)"), device: "Joined")
            try await joined.initializeRepository()
            try await git.run(["remote", "add", "origin", remote.path], in: joined.folder)
            if hasFile { _ = try await joined.write(tree(99), token: "") }
            try await joined.pull(); try await joined.commitAndPush()
            check(try await read(joined).speed == 60, "joining loads the remote's settings")
            try await one.pull(); check(try await read(one).speed == 60)
        }
        // Unfinished git work belongs to the person: no commit, no merge, no abort.
        let busy = try await clone("busy")
        try Data("one".utf8).write(to: one.folder.appendingPathComponent("notes"))
        try await git.run(["add", "notes"], in: one.folder); try await git.run(["commit", "-qm", "notes"], in: one.folder); try await git.run(["push", "-q"], in: one.folder)
        try Data("two".utf8).write(to: busy.folder.appendingPathComponent("notes"))
        try await git.run(["add", "notes"], in: busy.folder); try await git.run(["commit", "-qm", "notes"], in: busy.folder)
        try await git.run(["fetch", "-q"], in: busy.folder); _ = try? await git.run(["merge", "-q", "@{u}"], in: busy.folder)
        try Data("resolved by hand".utf8).write(to: busy.folder.appendingPathComponent("notes"))
        do { try await busy.pull(); fatalError("merged into a merge") } catch SettingsFile.Failure.git(let reason) { check(reason.contains("unfinished"), reason) }
        check(try bytes("notes", in: busy) == "resolved by hand")
        let detached = try await clone("detached")
        try await git.run(["checkout", "-q", "--detach"], in: detached.folder)
        let head = try await git.run(["rev-parse", "HEAD"], in: detached.folder)
        _ = try await detached.write(tree(5), token: detached.fetch(known: nil, base: nil).token)
        do { try await detached.commitAndPush(); fatalError("committed off a branch") } catch SettingsFile.Failure.git(let reason) { check(reason.contains("not on a branch"), reason) }
        check(try await git.run(["rev-parse", "HEAD"], in: detached.folder) == head)
        // Another person's commit cannot turn the file into a link out of the repository,
        // and settings are never written through a link to a file that does not exist.
        let outside = root.appendingPathComponent("outside-the-repository")
        let evilRemote = root.appendingPathComponent("evil.git")
        try await git.run(["clone", "-q", "--bare", remote.path, evilRemote.path], in: root)
        for name in ["evil", "victim"] { try await git.run(["clone", "-q", evilRemote.path, root.appendingPathComponent(name).path], in: root) }
        let evil = root.appendingPathComponent("evil"), victim = SettingsFile(folder: root.appendingPathComponent("victim"))
        try fm.removeItem(at: evil.appendingPathComponent("settings.yaml"))
        try fm.createSymbolicLink(at: evil.appendingPathComponent("settings.yaml"), withDestinationURL: outside)
        try await git.run(["commit", "-qam", "link"], in: evil); try await git.run(["push", "-q"], in: evil)
        do { try await victim.pull(); fatalError("pulled a link in place of the settings") }
        catch SettingsFile.Failure.git(let reason) { check(reason.contains("symbolic link"), reason) }
        check(try fm.attributesOfItem(atPath: victim.file.path)[.type] as? FileAttributeType == .typeRegular)
        let dangling = SettingsFile(folder: evil)
        guard case .unreadable(let missing) = try await dangling.fetch(known: nil, base: nil).content else { fatalError("a dangling link looked like an empty folder") }
        check(missing.contains("link"), missing)
        check(!fm.fileExists(atPath: outside.path))
        // Settings only a newer Rota can read are never replaced by a merge.
        let older = try await clone("older")
        let future = try bytes("settings.yaml", in: one).replacingOccurrences(of: "cursorSpeed: 0.6\n", with: "cursorSpeed: 0.6\n        futureSetting: 1\n", options: [], range: nil)
        check(future.contains("futureSetting"))
        try Data(future.utf8).write(to: one.file); try await one.commitAndPush()
        _ = try await older.write(tree(7), token: older.fetch(known: nil, base: nil).token)
        do { try await older.commitAndPush(); fatalError("pushed over a newer Rota") } catch SettingsFile.Failure.git(let reason) { check(reason.contains("can’t be loaded"), reason) }
        check(try await git.run(["show", "HEAD:settings.yaml"], in: remote).contains("futureSetting"))
        check(try await read(older).speed == 7)
        // Output larger than a pipe buffer must not hang git.
        try Data(String(repeating: "x", count: 400_000).utf8).write(to: one.folder.appendingPathComponent("big"))
        try await git.run(["add", "big"], in: one.folder); try await git.run(["commit", "-qm", "big"], in: one.folder)
        check(try await GitRunner(timeout: 5).run(["show", "HEAD:big"], in: one.folder).count == 400_000)
        do { try await SettingsFile(folder: one.folder, git: GitRunner(executable: "/nonexistent/git")).commitAndPush(); fatalError("missing git accepted") }
        catch SettingsFile.Failure.gitUnavailable {}
        print("Settings file passed: stable writes, hand edits, clear errors, broken files kept, links followed, watcher, git edits combined.")
    }
    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }
}
