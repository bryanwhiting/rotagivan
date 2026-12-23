import Foundation

/// What the cloud holds, sealed: the complete configuration in the shape every
/// Rota can read, the account's API keys, and who edited it last and when.
struct SyncDocument: Equatable, Sendable {
    var editedAt: Double
    var editedBy: String
    var tree: SettingsTree

    func encode(activeID: String?) throws -> Data {
        try SettingsTree.object([
            "editedAt": .number(editedAt), "editedBy": .string(editedBy),
            "configuration": PortableSettings.encoded(tree, activeID: activeID),
            "secrets": .object(PortableSettings.secrets(tree).mapValues { .string($0) })
        ]).json()
    }
    static func decode(_ data: Data) throws -> Self {
        let root = try SettingsTree(json: data)
        guard let configuration = root["configuration"] else { throw SyncCrypto.Failure.unreadable }
        var secrets: [String: String] = [:]
        if case .object(let values)? = root["secrets"] { secrets = values.compactMapValues(\.text) }
        guard secrets.count <= 32 else { throw SyncCrypto.Failure.unreadable }
        var editedAt = 0.0
        if case .number(let value)? = root["editedAt"] { editedAt = value }
        let tree = try PortableSettings.tree(configuration: configuration, secrets: secrets)
        _ = try PortableSettings.configuration(tree, activeID: nil)
        return Self(editedAt: editedAt, editedBy: root["editedBy"]?.text ?? "another Mac", tree: tree)
    }
}

/// One reading of the shared copy, wherever it lives. `token` identifies the
/// version read (a cloud revision or a file digest) and must match for a write
/// to be accepted.
struct SyncRemote: Sendable {
    enum Content: Sendable {
        case unchanged, empty
        case document(SyncDocument)
        /// Present, but this Mac must not interpret or replace it by itself.
        case unreadable(String)
    }
    var token: String
    var content: Content
    /// The document already combines copies (git branches, iCloud conflict
    /// versions) that the shared copy itself does not hold yet.
    var needsWrite = false
}

enum SyncFailure: Error, LocalizedError, Equatable {
    /// The shared copy changed between reading and writing: read again and merge.
    case raced
    /// The shared copy needs the person's decision. Nothing was changed.
    case blocked(String)
    case cancelled
    var errorDescription: String? {
        switch self {
        case .raced: return "Another Mac is saving at the same moment. Retrying shortly."
        case .blocked(let reason): return reason
        case .cancelled: return "Sync was interrupted."
        }
    }
}

/// Where the shared copy lives. The coordinator does everything else the same
/// way for the cloud and for a file.
struct SyncHome: Sendable {
    /// Distinguishes saved state between accounts and folders.
    var id: String
    var includesSecrets: Bool
    var fetch: @Sendable (_ knownToken: String?, _ base: SettingsTree?) async throws -> SyncRemote
    /// Replaces the version `token` names and returns the new token, or throws `raced`.
    var write: @Sendable (_ document: SyncDocument, _ token: String) async throws -> String
}

/// What this Mac remembers between cycles.
struct SyncState: Codable, Equatable, Sendable {
    /// Version of the shared copy this Mac last read or wrote.
    var token: String
    /// That version as this build understands it: the merge base.
    var base: SettingsTree
    /// That version exactly as stored, including settings only newer builds know.
    var remote: SettingsTree
    /// Digest of this Mac's settings when they were last looked at, and when
    /// they were last seen to change.
    var seen: String
    var editedAt: Double
    /// Settings file only: the version before this Mac's own latest writes. When
    /// a sync service reports a conflict, `base` is one of the two sides; this is
    /// what both sides started from.
    var ancestor: SettingsTree? = nil
}
extension SyncState {
    private struct Coder { static let format = NSData.CompressionAlgorithm.lzfse }
    /// Saved state is rewritten with every preference change, so keep it small.
    func archived() throws -> Data { try (JSONEncoder().encode(self) as NSData).compressed(using: Coder.format) as Data }
    init(archived data: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: (data as NSData).decompressed(using: Coder.format) as Data)
    }
}

/// Decides what a reading of the shared copy means for this Mac. Pure, so every
/// combination can be tested without a network or a clock.
struct SyncPlan: @unchecked Sendable {
    enum Kind: Equatable, Sendable { case upToDate, sent, received, combined }
    var kind: Kind
    /// The document both sides should end up with.
    var tree: SettingsTree
    /// Set when this Mac's settings must change.
    var apply: AppConfiguration?
    var upload: Bool
    var editedBy: String?
    var conflicts: [String] = []
    var tookWholeSide = false

    /// - Parameter state: nil when this Mac has never synced with this home. Its
    ///   settings are then a starting point, not edits, and the shared copy wins.
    static func make(local: SettingsTree, remote: SyncRemote, state: SyncState?, activeID: String?, localEditedAt: Double) throws -> SyncPlan {
        let theirs: SettingsTree, editedAt: Double, editedBy: String?
        switch remote.content {
        case .unreadable(let reason): throw SyncFailure.blocked(reason)
        case .empty:
            _ = try PortableSettings.configuration(local, activeID: activeID)
            return SyncPlan(kind: .sent, tree: local, apply: nil, upload: true)
        case .unchanged:
            guard let state else { throw SyncFailure.raced }
            guard state.base != local else { return SyncPlan(kind: .upToDate, tree: state.remote, apply: nil, upload: false) }
            theirs = state.remote; editedAt = 0; editedBy = nil
        case .document(let document):
            theirs = document.tree; editedAt = document.editedAt; editedBy = document.editedBy
        }
        guard let state else {
            let configuration = try PortableSettings.configuration(theirs, activeID: activeID)
            return SyncPlan(kind: theirs == local ? .upToDate : .received, tree: theirs,
                            apply: theirs == local ? nil : configuration, upload: remote.needsWrite, editedBy: editedBy)
        }
        // This build's reading of the shared copy may leave out settings only a
        // newer Rota knows. Merging against `base` keeps them: a setting absent
        // from both `base` and `local` was never this Mac's to delete.
        let merged = try SettingsMerge.resolve(base: state.base, shared: state.remote, local: local, remote: theirs,
                                               preferLocal: localEditedAt >= editedAt, activeID: activeID)
        let understood = try PortableSettings.tree(merged.configuration, secrets: local["secrets"] == nil ? nil : PortableSettings.secrets(merged.tree))
        let changesLocal = understood != local, upload = merged.tree != theirs || remote.needsWrite
        return SyncPlan(kind: changesLocal ? (upload ? .combined : .received) : (upload ? .sent : .upToDate),
                        tree: merged.tree, apply: changesLocal ? merged.configuration : nil, upload: upload,
                        editedBy: editedBy, conflicts: merged.conflicts, tookWholeSide: merged.tookWholeSide)
    }
}
