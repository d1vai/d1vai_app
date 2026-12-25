import CryptoKit
import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

/// How this device introduces itself to the relay and to computers.
public struct RemoteDeviceInfo: Equatable, Sendable {
    public var name: String
    /// `ios` or `ipados`.
    public var platform: String
    public var model: String

    public init(name: String, platform: String, model: String) {
        self.name = name
        self.platform = platform
        self.model = model
    }

    @MainActor
    public static func current() -> RemoteDeviceInfo {
        #if canImport(UIKit)
        let device = UIDevice.current
        var system = utsname()
        uname(&system)
        var machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { machine = simulated }
        return RemoteDeviceInfo(name: device.name, platform: device.userInterfaceIdiom == .pad ? "ipados" : "ios",
                                model: modelNames[machine] ?? device.model)
        #else
        return RemoteDeviceInfo(name: Host.current().localizedName ?? "Mac", platform: "ios", model: "Mac")
        #endif
    }

    /// iPhones by hardware identifier; anything else shows as "iPhone" or "iPad".
    private static let modelNames: [String: String] = [
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone18,3": "iPhone 17", "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,4": "iPhone Air",
    ]
}

/// This device's key pair and description.
public struct RemoteIdentity: Sendable {
    let privateKey: Curve25519.KeyAgreement.PrivateKey
    public let device: RemoteDeviceInfo

    public var publicKey: Data { privateKey.publicKey.rawRepresentation }
    public var deviceId: String { RemoteCrypto.id(ofPublicKey: publicKey) }
}

/// A computer this device was allowed on, with the key it was pinned with.
public struct RemoteKnownComputer: Codable, Equatable, Sendable {
    public var hostId: String
    public var name: String
    public var publicKey: Data
    public var access: RemoteAccess
    /// The computer closed this device; cleared when a later connection or pairing succeeds.
    public var revoked = false
}

/// The private key and the known computers, in the Keychain: this device only, readable after
/// the first unlock, never synced. Neither is ever logged.
public struct RemoteIdentityStore: Sendable {
    private static let privateKeyKey = "device.privateKey"
    private let keychain: any KeychainStoring

    public init(keychain: any KeychainStoring = KeychainStore(service: "ai.d1v.d1vaiapp.remote",
                                                            accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)) {
        self.keychain = keychain
    }

    /// The stored identity, or a new one. Throws when the Keychain cannot keep it.
    func identity(device: RemoteDeviceInfo) throws -> RemoteIdentity {
        if let text = keychain.string(for: Self.privateKeyKey), let raw = Data(base64Encoded: text),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return RemoteIdentity(privateKey: key, device: device)
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        try keychain.set(key.rawRepresentation.base64EncodedString(), for: Self.privateKeyKey)
        return RemoteIdentity(privateKey: key, device: device)
    }

    func knownComputers(account: String) -> [String: RemoteKnownComputer] {
        guard let text = keychain.string(for: "computers.\(account)"),
              let list = try? JSONDecoder().decode([RemoteKnownComputer].self, from: Data(text.utf8)) else { return [:] }
        return Dictionary(list.map { ($0.hostId, $0) }) { _, last in last }
    }

    func save(_ computers: [String: RemoteKnownComputer], account: String) {
        guard let data = try? JSONEncoder().encode(computers.values.sorted { $0.hostId < $1.hostId }) else { return }
        try? keychain.set(String(decoding: data, as: UTF8.self), for: "computers.\(account)")
    }
}
