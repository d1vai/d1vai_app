#if os(macOS)
import Foundation
import Security

/// Third-party provider API keys (OpenAI, Anthropic, …) in the login Keychain, one generic
/// password per provider profile: service `ai.d1v.local.providers`, account = profile id.
///
/// Not wired to the daemon yet. The daemon would need a way to receive a key without it
/// touching disk or its logs: for example a `providers.secret` provider tool it calls when a
/// session using that profile starts, answered by the app from this vault.
public struct ProviderKeyVault: Sendable {
    public static let defaultService = "ai.d1v.local.providers"

    public enum VaultError: Error, Equatable, Sendable {
        case keychain(OSStatus)
        case invalidData
    }

    public let service: String

    public init(service: String = ProviderKeyVault.defaultService) {
        self.service = service
    }

    /// Stores or replaces the key of a profile.
    public func set(_ key: String, for profileId: String) throws {
        let data = Data(key.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query(for: profileId) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(for: profileId)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "D1V provider key (\(profileId))"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw VaultError.keychain(added) }
        } else if status != errSecSuccess {
            throw VaultError.keychain(status)
        }
    }

    /// The key of a profile, nil when none is stored.
    public func key(for profileId: String) throws -> String? {
        var request = query(for: profileId)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else { throw VaultError.invalidData }
        return key
    }

    /// Removes the key of a profile. Removing one that is not there is not an error.
    public func delete(_ profileId: String) throws {
        let status = SecItemDelete(query(for: profileId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }

    /// Profile ids that have a key.
    public func profileIds() throws -> [String] {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        let list = items as? [[String: Any]] ?? []
        return list.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    private func query(for profileId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profileId,
        ]
    }
}
#endif
