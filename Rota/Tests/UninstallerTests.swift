import Foundation

/// The uninstall script runs for real against a scratch home with stand-ins for
/// /usr/bin/security and /usr/bin/defaults, so it never touches this Mac's
/// Keychain or preferences.
@main struct UninstallerTests {
    static func main() throws {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("UninstallerTests-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: scratch) }
        // A space and a quote prove every path is quoted.
        let home = scratch.appendingPathComponent("O'Brien Home", isDirectory: true)
        let library = home.appendingPathComponent("Library").path + "/"

        // Everything removed lives below ~/Library, never ~/Library or ~ itself.
        for keep in [true, false] {
            let paths = RotaUninstall.removedPaths(home: home, keepSettings: keep).map(\.path)
            precondition(!paths.isEmpty)
            for path in paths {
                precondition(path.hasPrefix(library) && path.dropFirst(library.count).contains("/"), "unsafe path \(path)")
            }
        }
        let kept = RotaUninstall.removedPaths(home: home, keepSettings: true).map(\.lastPathComponent)
        precondition(kept.contains("Favicons") && kept.contains("MCP") && !kept.contains("Rota") && !kept.contains("Rotagivan"))
        let all = RotaUninstall.removedPaths(home: home, keepSettings: false).map(\.lastPathComponent)
        precondition(all.contains("Rota") && all.contains("Rotagivan"))

        // The confirmation lists settings only when they are removed.
        let short = RotaUninstall.summary(keepSettings: true).map(\.text)
        let long = RotaUninstall.summary(keepSettings: false).map(\.text)
        precondition(short.contains { $0.contains("Trash") } && short.contains { $0.contains("permissions") })
        precondition(!short.contains { $0.contains("Settings") } && long.contains { $0.contains("Settings") } && long.count == short.count + 2)

        // Script text: waits for the app, then cleans up; Keychain and
        // preferences only when settings are not kept.
        let work = scratch.appendingPathComponent("work")
        let keepText = RotaUninstall.script(pid: 4242, home: home, keepSettings: true, workDirectory: work)
        let fullText = RotaUninstall.script(pid: 4242, home: home, keepSettings: false, workDirectory: work)
        for text in [keepText, fullText] {
            precondition(text.hasPrefix("#!/bin/sh\n") && text.contains("/bin/kill -0 4242"))
            precondition(text.contains("'\(home.path.replacingOccurrences(of: "'", with: "'\\''"))/Library/Application Support/Rota/Favicons'"))
            precondition(text.hasSuffix("/bin/rm -rf '\(work.path)'\n"), "removes its own folder last")
        }
        precondition(!keepText.contains("delete-generic-password") && !keepText.contains("/usr/bin/defaults"))
        for service in RotaUninstall.keychainServices { precondition(fullText.contains("'\(service)'")) }
        for domain in RotaUninstall.preferenceDomains { precondition(fullText.contains("'\(domain)'")) }

        // Run it: first keeping settings, then removing everything.
        let tools = scratch.appendingPathComponent("tools")
        try fileManager.createDirectory(at: tools, withIntermediateDirectories: true)
        let log = scratch.appendingPathComponent("calls.log")
        // security succeeds once per service (the item existed), then reports no more items.
        try tool(tools.appendingPathComponent("security"), """
            #!/bin/sh
            echo "security $*" >> '\(log.path)'
            marker='\(tools.path)'/"seen-$3"
            [ -e "$marker" ] && exit 44
            : > "$marker"
            """)
        try tool(tools.appendingPathComponent("defaults"), "#!/bin/sh\necho \"defaults $*\" >> '\(log.path)'\n")

        func populate() throws {
            for path in ["Application Support/Rota/Settings/settings.sqlite", "Application Support/Rota/Activity/usage.sqlite",
                         "Application Support/Rota/Favicons/a.png", "Application Support/Rota/MCP/bridge.sock",
                         "Application Support/Rotagivan/settings.yaml.encrypted", "Saved Application State/local.rota.savedState/data.data",
                         "Preferences/local.rota.plist", "Preferences/local.rota.activity.plist",
                         // Not Rota's: must survive.
                         "Preferences/com.example.other.plist", "Application Support/Other/keep", "Caches/com.example.other/keep"] {
                let url = home.appendingPathComponent("Library").appendingPathComponent(path)
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
        }
        func exists(_ path: String) -> Bool { fileManager.fileExists(atPath: home.appendingPathComponent("Library").appendingPathComponent(path).path) }
        func run(keepSettings: Bool) throws {
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
            // A process that already exited stands in for Rota after it quits.
            let finished = Process()
            finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try finished.run(); finished.waitUntilExit()
            let text = RotaUninstall.script(pid: finished.processIdentifier, home: home, keepSettings: keepSettings, workDirectory: work,
                                            security: tools.appendingPathComponent("security").path,
                                            defaults: tools.appendingPathComponent("defaults").path)
            let script = scratch.appendingPathComponent("uninstall.sh")
            try text.write(to: script, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path]
            try process.run(); process.waitUntilExit()
            precondition(process.terminationStatus == 0, "script exited \(process.terminationStatus)")
            precondition(!fileManager.fileExists(atPath: work.path), "work folder removed")
        }

        try populate()
        try run(keepSettings: true)
        precondition(!exists("Application Support/Rota/Favicons") && !exists("Application Support/Rota/MCP"))
        precondition(!exists("Saved Application State/local.rota.savedState"))
        precondition(exists("Application Support/Rota/Settings/settings.sqlite") && exists("Application Support/Rota/Activity/usage.sqlite"))
        precondition(exists("Application Support/Rotagivan/settings.yaml.encrypted") && exists("Preferences/local.rota.plist"))
        precondition(!fileManager.fileExists(atPath: log.path), "keeping settings leaves the Keychain and preferences alone")

        try populate()
        try run(keepSettings: false)
        for gone in ["Application Support/Rota", "Application Support/Rotagivan", "Preferences/local.rota.plist",
                     "Preferences/local.rota.activity.plist", "Saved Application State/local.rota.savedState"] {
            precondition(!exists(gone), "\(gone) should be removed")
        }
        for kept in ["Preferences/com.example.other.plist", "Application Support/Other/keep", "Caches/com.example.other/keep"] {
            precondition(exists(kept), "\(kept) is not Rota's and must remain")
        }
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        for service in RotaUninstall.keychainServices {
            let deletes = calls.filter { $0 == "security delete-generic-password -s \(service)" }
            precondition(deletes.count == 2, "\(service): deleted once, then stopped at the first miss (\(deletes.count) calls)")
        }
        for domain in RotaUninstall.preferenceDomains { precondition(calls.contains("defaults delete \(domain)")) }

        print("Uninstaller tests passed: paths stay inside ~/Library, keep-settings choice, confirmation list, quoting, Keychain and preference cleanup, script run against a scratch home.")
    }

    static func tool(_ url: URL, _ text: String) throws {
        try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
