import Foundation
import Security

/// Minimal secret storage; the app only keeps the bearer token here.
public protocol KeychainStoring: Sendable {
    func string(for key: String) -> String?
    func set(_ value: String, for key: String) throws
    func remove(_ key: String)
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Generic-password items in the system Keychain.
public struct KeychainStore: KeychainStoring {
    public let service: String

    /// When a newly added item can be read.
    private let accessibility: String

    public init(service: String = "ai.d1v.d1vaiapp.auth", accessibility: CFString = kSecAttrAccessibleAfterFirstUnlock) {
        self.service = service
        self.accessibility = accessibility as String
    }

    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    public func string(for key: String) -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ value: String, for key: String) throws {
        let data = Data(value.utf8)
        let update = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }

        var item = query(key)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessibility
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func remove(_ key: String) {
        SecItemDelete(query(key) as CFDictionary)
    }
}

/// Non-persistent storage for demo mode, previews and tests.
public final class InMemoryKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func string(for key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    public func set(_ value: String, for key: String) throws {
        lock.lock(); values[key] = value; lock.unlock()
    }

    public func remove(_ key: String) {
        lock.lock(); values[key] = nil; lock.unlock()
    }
}
