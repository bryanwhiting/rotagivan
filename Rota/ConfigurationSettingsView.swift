import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Move all settings in or out as one YAML file, and go back to earlier ones.
/// Works with or without sync, and everything here can be undone.
struct ConfigurationSettingsView: View {
    @ObservedObject var sync: SettingsSync
    @State private var candidate: Candidate?
    @State private var confirmDefaults = false
    @State private var status: String?
    @State private var error: String?

    private struct Candidate {
        var configuration: AppConfiguration
        var source: String
        var summary: String {
            let profiles = configuration.profiles?.count ?? 1, macros = configuration.settings.resolvedHotkeyDictionary.count
            return "\(source) has \(profiles) profile\(profiles == 1 ? "" : "s") and \(macros) macro\(macros == 1 ? "" : "s"). It replaces every setting on this Mac. You can undo this."
        }
    }

    var body: some View {
        RotaCard("Load & save", systemImage: "square.and.arrow.down.on.square",
                 subtitle: "All settings in one YAML file. API keys and Mac permissions are never included.") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Load file…") { openFile() }.accessibilityIdentifier("settings-load")
                    Button("Save file…") { saveFile() }.accessibilityIdentifier("settings-save")
                    Button("Copy") { perform {
                        let yaml = try sync.exportedYAML()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(yaml, forType: .string)
                        status = "Copied."
                    } }.help("Copy all settings as YAML")
                    Button("Paste") { perform {
                        try review(NSPasteboard.general.string(forType: .string) ?? "", from: "The clipboard")
                    } }.help("Load settings from YAML on the clipboard")
                    Spacer()
                    RotaMenuButton("Restore", systemImage: "clock.arrow.circlepath", kind: .field) {
                        ForEach(sync.history) { entry in
                            Button("\(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(entry.reason)") {
                                perform { try sync.restore(entry); status = "Restored." }
                            }
                        }
                        if !sync.history.isEmpty { Divider() }
                        Button("Rota’s defaults…") { confirmDefaults = true }
                    }.accessibilityIdentifier("settings-restore")
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Load these settings?", isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                            titleVisibility: .visible, presenting: candidate) { candidate in
            Button("Replace settings", role: .destructive) { perform {
                try sync.load(candidate.configuration, reason: "Before loading a file")
                status = "Loaded. To go back, use Restore."
            } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.summary) }
        .confirmationDialog("Restore Rota’s defaults?", isPresented: $confirmDefaults, titleVisibility: .visible) {
            Button("Restore defaults", role: .destructive) { perform {
                try sync.load(AppConfiguration.factory(), reason: "Before restoring defaults")
                status = "Defaults restored. To go back, use Restore."
            } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This replaces every profile, HUD, macro and shortcut. You can undo this.") }
    }

    private func perform(_ operation: () throws -> Void) {
        error = nil; status = nil
        do { try operation() } catch { self.error = error.localizedDescription }
    }
    private func review(_ yaml: String, from source: String) throws {
        candidate = Candidate(configuration: try AppConfiguration.parse(yaml), source: source)
    }
    private func saveFile() {
        perform {
            let yaml = try sync.exportedYAML()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "rota-settings.yaml"
            panel.allowedContentTypes = [UTType(filenameExtension: "yaml") ?? .text]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try yaml.write(to: url, atomically: true, encoding: .utf8)
            status = "Saved \(url.lastPathComponent)."
        }
    }
    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.allowedContentTypes = [.text, .data]
        panel.message = "Choose a Rota settings file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= SettingsFile.maximumBytes else { throw SettingsFile.Failure.tooLarge }
            try review(String(contentsOf: url, encoding: .utf8), from: url.lastPathComponent)
        }
    }
}
