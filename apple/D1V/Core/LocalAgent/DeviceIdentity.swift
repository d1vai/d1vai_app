#if os(macOS)
import CryptoKit
import Foundation
import IOKit

/// Identifies this Mac to the default-environment bootstrap: a short tag that is the same after
/// sign-out, relaunch and reinstall, and a name for people to read.
public protocol DeviceIdentityProviding: Sendable {
    /// 8 lowercase hex characters. Derived from the hardware; never the hardware id itself.
    var tag: String { get }
    /// The computer's name, for project names only. Matching never depends on it.
    var displayName: String { get }
}

/// This Mac: the tag is the first 8 hex characters of SHA-256(salt + IOPlatformUUID). The raw
/// hardware UUID stays in this type; it is never sent, stored or logged.
public struct MacDeviceIdentity: DeviceIdentityProviding {
    public static let shared = MacDeviceIdentity()

    /// Fixed app salt, so the tag cannot be matched against the hardware UUID used elsewhere.
    static let salt = "ai.d1v.app.local-workbench.device-tag.v1"
    /// Used only when the hardware UUID cannot be read: a random id kept in UserDefaults
    /// (survives relaunch and sign-out, but not a reinstall).
    static let fallbackSeedKey = "localWorkbench.deviceTagFallbackSeed"
    static let maximumNameLength = 40

    private static let cachedTag: String = {
        let seed = platformUUID() ?? fallbackSeed()
        return MacDeviceIdentity.tag(fromSeed: seed)
    }()

    private static let cachedName: String = {
        sanitizedName(Host.current().localizedName)
    }()

    public init() {}

    public var tag: String { Self.cachedTag }
    public var displayName: String { Self.cachedName }

    /// The tag for a hardware id: SHA-256 of the salt and the id, first 8 hex characters.
    static func tag(fromSeed seed: String) -> String {
        let digest = SHA256.hash(data: Data((salt + seed).utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(8).lowercased()
    }

    /// A computer name fit for a project name: trimmed, without the "·" separator, at most
    /// `maximumNameLength` characters; "Mac" when there is none.
    static func sanitizedName(_ name: String?) -> String {
        let cleaned = (name ?? "")
            .replacingOccurrences(of: "·", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Mac" }
        guard cleaned.count > maximumNameLength else { return cleaned }
        return String(cleaned.prefix(maximumNameLength)).trimmingCharacters(in: .whitespaces)
    }

    static func platformUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func fallbackSeed() -> String {
        let defaults = UserDefaults.standard
        if let seed = defaults.string(forKey: fallbackSeedKey), !seed.isEmpty { return seed }
        let seed = UUID().uuidString
        defaults.set(seed, forKey: fallbackSeedKey)
        return seed
    }
}
#endif
