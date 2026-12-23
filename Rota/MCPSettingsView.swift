import AppKit
import SwiftUI

/// General › Agents (MCP). Device-only; never synced.
struct MCPSettingsCard: View {
    @ObservedObject var bridge: MCPBridgeServer
    @State private var enabled: Bool
    @State private var copied: String?
    @State private var showsOthers = false

    @MainActor init(bridge: MCPBridgeServer? = nil) {
        let bridge = bridge ?? .shared
        self.bridge = bridge
        _enabled = State(initialValue: bridge.isEnabled)
    }

    var body: some View {
        RotaCard("Agents (MCP)", systemImage: "point.3.connected.trianglepath.dotted",
                 subtitle: "Let AI agents and scripts on this Mac read and edit Rota settings.") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Allow local agents (MCP)", isOn: Binding(get: { enabled }, set: { value in
                    enabled = value
                    bridge.setEnabled(value)
                }))
                .toggleStyle(.rotaSwitch)
                .accessibilityIdentifier("mcp-enabled")
                Text("Only programs you run as this macOS user can connect. They cannot run actions, send keystrokes or read credentials.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if enabled {
                    TimelineView(.periodic(from: .now, by: 15)) { status(now: $0.date) }
                    snippet("Run in Terminal to connect Claude Code", MCPBridgeEndpoint.claudeCodeCommand, id: "mcp-copy-command")
                    DisclosureGroup("Other clients and scripts", isExpanded: $showsOthers) {
                        VStack(alignment: .leading, spacing: 12) {
                            snippet("MCP client configuration (JSON)", MCPBridgeEndpoint.jsonConfiguration, id: "mcp-copy-json")
                            snippet("Shell: list the tools", MCPBridgeEndpoint.helperPath + " tools", id: "mcp-copy-shell")
                        }.padding(.top, 8)
                    }
                    .accessibilityIdentifier("mcp-other-clients")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func status(now: Date) -> some View {
        let failed = bridge.error != nil || !bridge.isListening
        let symbol = failed ? "exclamationmark.triangle" : bridge.lastRequest == nil ? "hourglass" : "checkmark.circle.fill"
        return Label(Self.statusText(error: bridge.error, isListening: bridge.isListening, client: bridge.lastClient,
                                     lastRequest: bridge.lastRequest, now: now), systemImage: symbol)
            .font(.caption)
            .foregroundStyle(failed ? AnyShapeStyle(.orange) : bridge.lastRequest == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
            .accessibilityIdentifier("mcp-status")
    }

    /// Reports the last contact rather than claiming an open connection:
    /// clients connect once per request.
    static func statusText(error: String?, isListening: Bool, client: String?, lastRequest: Date?, now: Date) -> String {
        if let error { return error }
        guard isListening else { return "Not listening. Turn this off and on again." }
        guard let lastRequest else { return "Ready. Waiting for the first connection." }
        let seconds = now.timeIntervalSince(lastRequest)
        let when = seconds < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(fromTimeInterval: -seconds)
        return (client.map { "\($0) connected." } ?? "Working.") + " Last request \(when)."
    }

    private func snippet(_ title: String, _ value: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(copied == id ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = id
                }
                .buttonStyle(.rotaSecondary)
                .accessibilityLabel(copied == id ? "Copied" : "Copy: \(title)")
                .accessibilityIdentifier(id)
            }
            Text(value)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: RotaTokens.Radius.m, style: .continuous).fill(RotaTokens.subtleFill))
        }
    }
}
