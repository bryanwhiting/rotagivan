import SwiftUI

/// Bottom of the settings sidebar: "Get latest", which turns into a blue
/// download button once a newer release is known. Either way it runs the
/// in-app updater (the same prompt as the menu's "Update to …").
struct SidebarUpdateButton: View {
    @ObservedObject private var updates = UpdateChecker.shared
    var collapsed: Bool

    var body: some View {
        UpdateSidebarRow(release: updates.available, installing: updates.installing, collapsed: collapsed) { UpdateChecker.shared.checkNow() }
    }
}

struct UpdateSidebarRow: View {
    var release: ReleaseManifest?
    var installing = false
    var collapsed: Bool
    var action: () -> Void

    var body: some View {
        let available = release != nil
        Button(action: action) {
            HStack(spacing: RotaTokens.Space.m + 1) {
                ZStack {
                    Circle().fill(available ? Color.blue : Color.secondary.opacity(0.16))
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(available ? Color.white : Color.secondary)
                }
                .frame(width: 20, height: 20)
                if !collapsed {
                    Text(installing ? "Updating…" : release.map { "Update to \($0.version)" } ?? "Get latest")
                        .fontWeight(available ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 12.5))
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            .padding(.horizontal, collapsed ? 0 : RotaTokens.Space.m)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: RotaTokens.Radius.m + 1, style: .continuous)
                .fill(available ? Color.blue.opacity(0.10) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(installing)
        .help(release.map { "Rota \($0.version) (\($0.build)) is available. Click to install it and relaunch." }
              ?? "Check rotahud.com for a newer Rota")
        .accessibilityLabel(installing ? "Updating Rota" : release.map { "Update to Rota \($0.version)" } ?? "Get the latest Rota")
        .accessibilityIdentifier("settings-get-latest")
    }
}
