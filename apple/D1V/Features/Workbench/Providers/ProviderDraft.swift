#if os(macOS)
import Foundation

/// What the provider editor holds, and the rules it follows: which known provider the address
/// belongs to, when it is a third-party one, the name it suggests, and what Save sends.
struct ProviderDraft: Equatable {
    /// The profile being edited; nil for a new one.
    var id: String?
    var address = ""
    var name = ""
    /// Typed key; empty keeps the saved one when editing.
    var key = ""
    var `protocol`: LocalProfileProtocol = .auto
    /// Comma- or line-separated model ids; empty uses the provider's own list.
    var modelsText = ""
    var makeDefault = false
    /// The name was typed by the user, so picking another address no longer replaces it.
    var nameEdited = false
    /// The address the profile was saved with, to tell when its host changes.
    var savedAddress: String?

    init() {}

    init(editing provider: LocalModelProvider) {
        id = provider.id
        address = provider.baseURL ?? ""
        savedAddress = provider.baseURL
        name = provider.name
        nameEdited = true
        `protocol` = provider.requestedProtocol ?? .auto
        modelsText = provider.pinnedModels.joined(separator: ", ")
        makeDefault = provider.isDefault
    }

    var isEditing: Bool { id != nil }

    /// The address as it is sent: `https://` added when no scheme was typed, no trailing slash.
    var normalizedAddress: String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            // Servers on this Mac or the local network usually speak plain HTTP.
            let host = URLComponents(string: "http://" + text)?.host ?? ""
            text = (LocalNetworkAddress.isLocal(host: host) ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else { return nil }
        // A bare word ("kimi") is a search for a provider, not an address: an address names a
        // domain, an IP address, localhost or a port.
        guard host.contains(".") || host.contains(":") || host == "localhost" || components.port != nil else { return nil }
        return text
    }

    var host: String? { normalizedAddress.flatMap(KnownProvider.host(of:)) }

    /// The known provider of the address, if any.
    var known: KnownProvider? { normalizedAddress.flatMap(KnownProvider.match) }

    /// A valid address no known provider has.
    var isThirdParty: Bool { normalizedAddress != nil && known == nil }

    var isLocal: Bool { known?.isLocal ?? false }

    /// The address is on this Mac or the local network (Ollama, LM Studio, a LAN server): it
    /// works without the internet and usually needs no key.
    var isOnLocalNetwork: Bool { host.map(LocalNetworkAddress.isLocal(host:)) ?? false }

    /// The host differs from the saved one, so the saved key will not be sent there.
    var hostChanged: Bool {
        guard let savedAddress, let host else { return false }
        return KnownProvider.host(of: savedAddress) != host
    }

    var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why Save is not possible yet; nil when it is.
    var problem: Problem? {
        guard normalizedAddress != nil else { return address.trimmingCharacters(in: .whitespaces).isEmpty ? .noAddress : .badAddress }
        if isEditing, hostChanged, trimmedKey.isEmpty { return .keyNeededForNewHost }
        return nil
    }

    enum Problem: Equatable {
        case noAddress, badAddress, keyNeededForNewHost
    }

    var models: [String] {
        modelsText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The name to save: the typed one, else the known provider's, else the host.
    var effectiveName: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return known?.name ?? host ?? ""
    }

    /// Picks a suggested provider: its address, protocol and (unless typed) its name.
    mutating func apply(_ provider: KnownProvider) {
        address = provider.baseURL
        `protocol` = provider.protocol
        if !nameEdited { name = provider.name }
    }

    /// Keeps the suggested name in step with the address while the user has not typed one.
    mutating func addressChanged() {
        guard !nameEdited else { return }
        name = known?.name ?? ""
    }

    func saveParams() -> LocalProvidersSaveParams? {
        guard problem == nil, let url = normalizedAddress else { return nil }
        return LocalProvidersSaveParams(id: id, name: effectiveName, baseURL: url, protocol: `protocol`,
                                        apiKey: trimmedKey.isEmpty ? nil : trimmedKey, models: models,
                                        makeDefault: makeDefault)
    }

    func testParams() -> LocalProvidersTestParams? {
        guard let url = normalizedAddress else { return nil }
        return LocalProvidersTestParams(baseURL: url, protocol: `protocol`,
                                        apiKey: trimmedKey.isEmpty ? nil : trimmedKey, id: id)
    }
}
/// Addresses that stay on this Mac or the local network.
enum LocalNetworkAddress {
    /// `localhost`, loopback, private IPv4 ranges (10/8, 172.16/12, 192.168/16), link-local,
    /// `*.local` (Bonjour) and IPv6 loopback, unique-local and link-local addresses.
    static func isLocal(host rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        // `KnownProvider.host(of:)` may keep the port.
        if !host.contains("::"), host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.contains(":") {
            // IPv6 (possibly with a port from `host(of:)`).
            return host == "::1" || host.hasPrefix("::1:") || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, let second): return (16...31).contains(second)
        default: return false
        }
    }
}
#endif
