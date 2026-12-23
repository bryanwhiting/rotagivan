import CryptoKit
import Foundation
import Security

struct SyncAccount: Codable, Equatable, Sendable {
    var token: String
    var userID: String
    var email: String
    var expiresAt: Double
    /// The password-derived key (SyncCrypto.masterKey). Absent for a login
    /// saved by an older build; the user enters the password once to add it.
    var master: Data? = nil
}

enum SyncKeychain {
    static let service = "local.rota.sync.v2"
    /// Logins saved while the app was named Rotagivan. The first read copies
    /// one to the current service; the old item is left in place.
    static let legacyService = "local.rotagivan.sync.v2"
    private static func query(_ server: String, service: String = service) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: server]
    }
    static func read(server: String, allowInteraction: Bool = false) throws -> SyncAccount? {
        if let account = try read(server: server, service: service, allowInteraction: allowInteraction) { return account }
        guard let legacy = try read(server: server, service: legacyService, allowInteraction: allowInteraction) else { return nil }
        try save(legacy, server: server)
        return legacy
    }
    private static func read(server: String, service: String, allowInteraction: Bool) throws -> SyncAccount? {
        var request = query(server, service: service)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = try CredentialKeychainRead.copy(request, result: &result, allowInteraction: allowInteraction)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ConfigurationError("Keychain could not read the saved login (\(status)).")
        }
        return try JSONDecoder().decode(SyncAccount.self, from: data)
    }
    static func save(_ account: SyncAccount, server: String) throws {
        let data = try JSONEncoder().encode(account)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(server) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(server).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConfigurationError("Keychain could not save the login (\(status)).") }
    }
    static func remove(server: String) throws {
        let status = SecItemDelete(query(server) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ConfigurationError("Keychain could not remove the login (\(status)).")
        }
    }
}

extension AppConfiguration {
    /// Stable across YAML formatting, dictionary ordering, and machine-only switches.
    func syncFingerprint() throws -> String {
        var portable = self
        portable.settings.enabled = true
        portable.settings.launchAtLogin = false
        portable.profiles = portable.profiles?.map { profile in
            var profile = profile
            profile.settings.enabled = true
            profile.settings.launchAtLogin = false
            return profile
        }
        func canonical(_ value: Any, key: String = "") -> Any {
            if let object = value as? [String: Any] {
                return object.reduce(into: [String: Any]()) { result, entry in
                    result[entry.key] = canonical(entry.value, key: entry.key)
                }
            }
            if let array = value as? [Any] {
                if ["profileGestures", "appleLayerGestures", "sliderBaselines", "additional", "profileActions", "profileNames"].contains(key), array.count % 2 == 0 {
                    var pairs: [(String, Any)] = []
                    for i in stride(from: 0, to: array.count, by: 2) { pairs.append((String(describing: array[i]), canonical(array[i + 1]))) }
                    return pairs.sorted { $0.0 < $1.0 }.flatMap { [$0.0, $0.1] }
                }
                if ["customTapProfiles", "removedLayerIDs"].contains(key) { return array.map { String(describing: $0) }.sorted() }
                return array.map { canonical($0) }
            }
            return value
        }
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(portable))
        return SyncFiles.digest(try JSONSerialization.data(withJSONObject: canonical(object), options: [.sortedKeys]))
    }
}

enum SyncFiles {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
