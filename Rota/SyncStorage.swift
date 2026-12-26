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
    /// The Keychain calls, replaceable so tests stay away from the login Keychain.
    struct Items {
        var read: (_ service: String, _ server: String, _ allowInteraction: Bool) throws -> Data?
        var save: (_ data: Data, _ service: String, _ server: String) throws -> Void
        var remove: (_ service: String, _ server: String) -> OSStatus
        static let keychain = Items(read: readData, save: saveData, remove: { SecItemDelete(query($1, service: $0) as CFDictionary) })
    }
    /// Stands in for a login after signing out while the legacy item, which macOS
    /// may refuse to delete for an app signed differently, is still there.
    private static let signedOut = Data("signed out".utf8)
    private static func query(_ server: String, service: String = service) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: server]
    }
    static func read(server: String, allowInteraction: Bool = false, items: Items = .keychain) throws -> SyncAccount? {
        if let data = try items.read(service, server, allowInteraction) {
            return data == signedOut ? nil : try JSONDecoder().decode(SyncAccount.self, from: data)
        }
        guard let data = try items.read(legacyService, server, allowInteraction) else { return nil }
        let legacy = try JSONDecoder().decode(SyncAccount.self, from: data)
        try save(legacy, server: server, items: items)
        return legacy
    }
    private static func readData(service: String, server: String, allowInteraction: Bool) throws -> Data? {
        var request = query(server, service: service)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = try CredentialKeychainRead.copy(request, result: &result, allowInteraction: allowInteraction)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw ConfigurationError("Keychain could not read the saved login (\(status)).")
        }
        return data
    }
    static func save(_ account: SyncAccount, server: String, items: Items = .keychain) throws {
        try items.save(JSONEncoder().encode(account), service, server)
    }
    private static func saveData(_ data: Data, service: String, server: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(server, service: service) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(server, service: service).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConfigurationError("Keychain could not save the login (\(status)).") }
    }
    static func remove(server: String, items: Items = .keychain) throws {
        let legacy = items.remove(legacyService, server)
        guard legacy == errSecSuccess || legacy == errSecItemNotFound else {
            return try items.save(signedOut, service, server) // Else the next launch would sign in again.
        }
        let status = items.remove(service, server)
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
