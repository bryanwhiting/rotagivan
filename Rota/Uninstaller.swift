import AppKit
import ServiceManagement
import SwiftUI
import os

/// What General › Uninstall removes, and the script that finishes the job
/// after Rota quits. Pure, so tests can run the script against a scratch home.
enum RotaUninstall {
    /// Keychain items Rota has created, including those from when it was named
    /// Rotagivan. The cleanup uses /usr/bin/security, which can delete items an
    /// older, differently signed build created (SecItemDelete from this build
    /// cannot: errSecInvalidOwnerEdit).
    static let keychainServices = [
        "local.rota.settings.v1", "local.rota.sync.v2",
        "local.rotagivan.settings.v1", "local.rotagivan.sync.v2", "local.rotagivan.sync", "local.rotagivan.vault.v1",
    ]
    /// Preference domains: the app's own, the activity tracker's, the encrypted
    /// settings adapter's suite, and the Rotagivan-era ones.
    static let preferenceDomains = [
        "local.rota", "local.rota.activity", "local.rota.encrypted-adapter", "local.rotagivan", "local.rotagivan.activity",
    ]
    /// Bundle identifiers whose privacy permissions are reset.
    static let bundleIdentifiers = ["local.rota", "local.rotagivan"]

    /// Rebuilt on demand, so always removed: cached website icons, the agent
    /// (MCP) socket folder, URL caches and the window state macOS saves at quit.
    static func cachePaths(home: URL) -> [URL] {
        let library = home.appendingPathComponent("Library", isDirectory: true)
        return ["Application Support/Rota/Favicons", "Application Support/Rota/MCP", "Caches/local.rota",
                "HTTPStorages/local.rota", "HTTPStorages/local.rota.binarycookies", "WebKit/local.rota",
                "Saved Application State/local.rota.savedState", "Saved Application State/local.rotagivan.savedState"]
            .map { library.appendingPathComponent($0) }
    }

    /// Settings, activity history and the Rotagivan-era folder; kept when the
    /// user asks to keep their settings for a later reinstall.
    static func settingsPaths(home: URL) -> [URL] {
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        return [support.appendingPathComponent("Rota"), support.appendingPathComponent("Rotagivan")]
    }

    /// Every path the cleanup deletes. Each one is inside ~/Library and at least
    /// two levels below it, never ~/Library itself.
    static func removedPaths(home: URL, keepSettings: Bool) -> [URL] {
        let library = home.appendingPathComponent("Library", isDirectory: true).standardizedFileURL.path + "/"
        let paths = cachePaths(home: home) + (keepSettings ? [] : settingsPaths(home: home))
        return paths.filter { url in
            let path = url.standardizedFileURL.path
            return path.hasPrefix(library) && path.dropFirst(library.count).contains("/")
        }
    }

    struct Item: Hashable { var text: String; var systemImage: String }

    /// The list the confirmation shows.
    static func summary(keepSettings: Bool) -> [Item] {
        var items = [
            Item(text: "The Rota app (moved to the Trash)", systemImage: "app.dashed"),
            Item(text: "Launch at login", systemImage: "power"),
            Item(text: "Accessibility, Input Monitoring and other privacy permissions", systemImage: "hand.raised"),
            Item(text: "Cached website icons", systemImage: "photo.on.rectangle"),
        ]
        if !keepSettings {
            items.append(Item(text: "Settings, API keys and the sync login stored on this Mac", systemImage: "gearshape"))
            items.append(Item(text: "Activity history", systemImage: "chart.bar"))
        }
        return items
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Waits for Rota (`pid`) to exit, so nothing it saves while quitting
    /// survives, then removes the Keychain items, preference domains and
    /// folders, and finally the script's own folder.
    static func script(pid: Int32, home: URL, keepSettings: Bool, workDirectory: URL,
                       security: String = "/usr/bin/security", defaults: String = "/usr/bin/defaults") -> String {
        let q = shellQuote
        let preferences = home.appendingPathComponent("Library/Preferences", isDirectory: true).path
        var lines = [
            "#!/bin/sh",
            "# Finishes uninstalling Rota after it quits.",
            "n=0",
            "while /bin/kill -0 \(pid) 2>/dev/null; do",
            "  n=$((n + 1)); [ $n -gt 150 ] && /bin/kill -TERM \(pid) 2>/dev/null",
            "  [ $n -gt 200 ] && break",
            "  /bin/sleep 0.2",
            "done",
        ]
        if !keepSettings {
            lines += [
                // One item per call; stop at the first miss (bounded in case it keeps succeeding).
                "for service in \(keychainServices.map(q).joined(separator: " ")); do",
                "  i=0",
                "  while [ $i -lt 20 ] && \(q(security)) delete-generic-password -s \"$service\" >/dev/null 2>&1; do i=$((i + 1)); done",
                "done",
                "for domain in \(preferenceDomains.map(q).joined(separator: " ")); do",
                "  \(q(defaults)) delete \"$domain\" >/dev/null 2>&1",
                "  /bin/rm -f \(q(preferences))/\"$domain\".plist",
                "done",
            ]
        }
        lines.append("/bin/rm -rf " + removedPaths(home: home, keepSettings: keepSettings).map { q($0.path) }.joined(separator: " "))
        lines.append("/bin/rm -rf \(q(workDirectory.path))")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Runs the uninstall from inside the app: what needs Rota's identity or
/// Launch Services happens now, the rest in a script that runs after it quits.
@MainActor
enum RotaUninstaller {
    private static let log = Logger(subsystem: "local.rota", category: "uninstall")

    /// A copy run from the repository shares settings with the installed app,
    /// so it never uninstalls (that would wipe the installed copy's data).
    static var isAvailable: Bool { !UpdatePolicy.isDevelopmentCopy(Bundle.main.bundleURL) }

    /// Returns only on failure, before anything was removed; otherwise Rota quits.
    static func run(keepSettings: Bool, stopDevices: () -> Void) throws {
        let fileManager = FileManager.default
        let bundle = Bundle.main.bundleURL
        // Write the cleanup first: if that fails, nothing has been removed yet.
        let work = fileManager.temporaryDirectory.appendingPathComponent("rota-uninstall-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let script = work.appendingPathComponent("uninstall.sh")
        let text = RotaUninstall.script(pid: ProcessInfo.processInfo.processIdentifier, home: fileManager.homeDirectoryForCurrentUser,
                                        keepSettings: keepSettings, workDirectory: work)
        try text.write(to: script, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        // Start it now (it waits for this process to exit): if it cannot start,
        // still nothing has been removed.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        log.notice("Uninstalling \(bundle.path, privacy: .public) (keep settings: \(keepSettings, privacy: .public))")

        stopDevices()
        if SMAppService.mainApp.status != .notRegistered {
            do { try SMAppService.mainApp.unregister() } catch { log.error("Login item: \(error.localizedDescription, privacy: .public)") }
        }
        // tccutil needs Launch Services to know the bundle, so reset before it moves.
        for identifier in RotaUninstall.bundleIdentifiers {
            let status = (try? UpdateInstall.run("/usr/bin/tccutil", ["reset", "All", identifier])) ?? -1
            log.notice("tccutil reset All \(identifier, privacy: .public): \(status, privacy: .public)")
        }
        var trashFailure: String?
        do { try fileManager.trashItem(at: bundle, resultingItemURL: nil) } catch {
            trashFailure = error.localizedDescription
            log.error("Trash: \(error.localizedDescription, privacy: .public)")
        }
        if let trashFailure {
            let alert = NSAlert()
            alert.messageText = "Drag Rota to the Trash"
            alert.informativeText = "Rota removed its settings and permissions but couldn’t move itself to the Trash (\(trashFailure)). After it quits, drag \(bundle.path) to the Trash."
            alert.addButton(withTitle: "Quit Rota")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        NSApp.terminate(nil)
    }
}

/// General › Uninstall.
struct UninstallSettingsCard: View {
    var stopDevices: () -> Void
    @State private var confirming = false

    var body: some View {
        RotaCard("Uninstall", systemImage: "trash", subtitle: "Remove Rota and everything it keeps on this Mac.") {
            VStack(alignment: .leading, spacing: 8) {
                Button("Uninstall Rota…", role: .destructive) { confirming = true }
                    .buttonStyle(.rotaDestructive)
                    .disabled(!RotaUninstaller.isAvailable)
                    .accessibilityIdentifier("uninstall-rota")
                if !RotaUninstaller.isAvailable {
                    Text("This is a development build, which shares settings with the installed app. Uninstall from Rota in Applications.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $confirming) { UninstallConfirmation(stopDevices: stopDevices) }
    }
}

struct UninstallConfirmation: View {
    var stopDevices: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var keepSettings = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Uninstall Rota?").font(.title2.weight(.semibold))
            Text("Rota quits and removes from this Mac:").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(RotaUninstall.summary(keepSettings: keepSettings), id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: item.systemImage).foregroundStyle(.secondary).frame(width: 20)
                        Text(item.text)
                    }
                }
            }
            Toggle("Keep my settings and activity history for a later reinstall", isOn: $keepSettings)
                .toggleStyle(.rotaCheckbox)
                .accessibilityIdentifier("uninstall-keep-settings")
            Text("Settings synced to your Rota account or saved to a settings.yaml file are not touched. If you added Rota to an AI agent (claude mcp add rota), remove it there.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.rotaSecondary)
                Spacer()
                Button("Uninstall", role: .destructive) {
                    do { try RotaUninstaller.run(keepSettings: keepSettings, stopDevices: stopDevices) }
                    catch { self.error = "Nothing was removed: \(error.localizedDescription)" }
                }
                .buttonStyle(.rotaDestructive)
                .accessibilityIdentifier("uninstall-confirm")
            }
        }
        .padding(24).frame(width: 470)
    }
}
