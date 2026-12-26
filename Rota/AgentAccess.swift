import Foundation

extension SettingsSync {
    /// What local agents may do with the settings file and sync.
    var agentAccess: MCPSettingsTools.SettingsAccess {
        .init(export: { [unowned self] in try exportedYAML() },
              load: { [unowned self] yaml, dryRun in
                  let current = try AppConfiguration.parse(exportedYAML())
                  let next = try AppConfiguration.parse(yaml).withoutNewHistoryAccess(comparedTo: current)
                  let changes = try PortableSettings.changes(from: PortableSettings.tree(current), to: PortableSettings.tree(next))
                  if !dryRun && !changes.isEmpty { try load(next, reason: "Before an agent replaced all settings") }
                  return changes
              },
              status: { [unowned self] in
                  let time = ISO8601DateFormatter()
                  var result: [String: Any] = ["home": mode.map { $0 == .cloud ? "cloud" : "file" } ?? "none", "status": syncStatus, "syncing": busy]
                  if mode == .local { result["file"] = localFile.path }
                  if mode == .cloud { result["signed_in"] = account != nil }
                  if let lastChecked { result["last_checked"] = time.string(from: lastChecked) }
                  if let problem = blocked ?? error { result["problem"] = problem }
                  if let notice { result["notice"] = notice }
                  return result
              },
              syncNow: { [unowned self] in Task { await self.syncNowPressed() } })
    }
}
