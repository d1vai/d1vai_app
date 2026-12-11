#if os(macOS)
import Foundation

/// Model providers D1V knows by address. They are suggested while the user types an address,
/// and an address that matches one is labelled with its name; any other address is a
/// third-party provider. Nothing here is a secret or a default connection: a provider is used
/// only after the user adds it with their own key.
public struct KnownProvider: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var `protocol`: LocalProfileProtocol
    /// Where the user gets a key; nil when none is needed.
    public var keyPage: URL?
    /// True for servers on this Mac, which take no key.
    public var isLocal: Bool
    /// Other words a search matches ("kimi" finds Moonshot).
    public var aliases: [String]

    public init(id: String, name: String, baseURL: String, protocol: LocalProfileProtocol = .auto,
                keyPage: String? = nil, isLocal: Bool = false, aliases: [String] = []) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.protocol = `protocol`
        self.keyPage = keyPage.flatMap(URL.init(string:))
        self.isLocal = isLocal
        self.aliases = aliases
    }

    public var host: String { Self.host(of: baseURL) ?? "" }

    /// Lowercased host and port of an address, accepting one typed without a scheme.
    public static func host(of address: String) -> String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text), let host = components.host, !host.isEmpty else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        return host.lowercased() + port
    }

    /// The known provider an address belongs to, by host and port (`127.0.0.1` and `::1` count
    /// as `localhost`). When several share a host, the one whose address the text contains wins.
    public static func match(_ address: String) -> KnownProvider? {
        guard let host = host(of: address).map(loopbackAsLocalhost) else { return nil }
        let candidates = all.filter { loopbackAsLocalhost($0.host) == host }
        guard candidates.count > 1 else { return candidates.first }
        let text = address.lowercased()
        return candidates.first { text.contains($0.baseURL.lowercased().replacingOccurrences(of: "https://", with: "")) }
            ?? candidates.first
    }

    private static func loopbackAsLocalhost(_ host: String) -> String {
        for loopback in ["127.0.0.1", "[::1]", "::1"] where host == loopback || host.hasPrefix(loopback + ":") {
            return "localhost" + host.dropFirst(loopback.count)
        }
        return host
    }

    /// Providers matching what the user typed in the address field: by name, alias or address.
    /// Empty text suggests them all.
    public static func suggestions(for text: String) -> [KnownProvider] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        guard !query.isEmpty else { return all }
        return all.filter { provider in
            provider.name.lowercased().contains(query)
                || provider.aliases.contains { $0.contains(query) }
                || provider.baseURL.lowercased().contains(query)
                || query.hasPrefix(provider.host)
        }
    }

    /// Ordered as they are suggested: the most used first, servers on this Mac last.
    public static let all: [KnownProvider] = [
        KnownProvider(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1",
                      keyPage: "https://platform.openai.com/api-keys", aliases: ["gpt", "chatgpt", "codex"]),
        KnownProvider(id: "anthropic", name: "Anthropic", baseURL: "https://api.anthropic.com", protocol: .anthropic,
                      keyPage: "https://console.anthropic.com/settings/keys", aliases: ["claude"]),
        KnownProvider(id: "gemini", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                      keyPage: "https://aistudio.google.com/apikey", aliases: ["google", "gemini"]),
        KnownProvider(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1",
                      keyPage: "https://openrouter.ai/keys"),
        KnownProvider(id: "deepseek", name: "DeepSeek", baseURL: "https://api.deepseek.com",
                      keyPage: "https://platform.deepseek.com/api_keys", aliases: ["深度求索"]),
        KnownProvider(id: "moonshot", name: "Moonshot (Kimi)", baseURL: "https://api.moonshot.cn/v1",
                      keyPage: "https://platform.moonshot.cn/console/api-keys", aliases: ["kimi", "月之暗面"]),
        KnownProvider(id: "moonshot-global", name: "Moonshot (Kimi) Global", baseURL: "https://api.moonshot.ai/v1",
                      keyPage: "https://platform.moonshot.ai/console/api-keys", aliases: ["kimi"]),
        KnownProvider(id: "zhipu", name: "Zhipu GLM", baseURL: "https://open.bigmodel.cn/api/paas/v4",
                      keyPage: "https://open.bigmodel.cn/usercenter/apikeys", aliases: ["glm", "智谱", "bigmodel"]),
        KnownProvider(id: "zai", name: "Z.ai (GLM) Global", baseURL: "https://api.z.ai/api/paas/v4",
                      keyPage: "https://z.ai/manage-apikey/apikey-list", aliases: ["glm", "zai"]),
        KnownProvider(id: "dashscope", name: "Alibaba Qwen (DashScope)", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                      keyPage: "https://bailian.console.aliyun.com/?apiKey=1", aliases: ["qwen", "通义", "百炼", "aliyun"]),
        KnownProvider(id: "dashscope-intl", name: "Alibaba Qwen International", baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
                      keyPage: "https://modelstudio.console.alibabacloud.com/", aliases: ["qwen", "alibaba"]),
        KnownProvider(id: "volcengine", name: "Volcengine Ark (Doubao)", baseURL: "https://ark.cn-beijing.volces.com/api/v3",
                      keyPage: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey", aliases: ["doubao", "豆包", "火山", "ark"]),
        KnownProvider(id: "siliconflow", name: "SiliconFlow", baseURL: "https://api.siliconflow.cn/v1",
                      keyPage: "https://cloud.siliconflow.cn/account/ak", aliases: ["硅基流动"]),
        KnownProvider(id: "minimax", name: "MiniMax", baseURL: "https://api.minimaxi.com/v1",
                      keyPage: "https://platform.minimaxi.com/user-center/basic-information/interface-key"),
        KnownProvider(id: "minimax-global", name: "MiniMax Global", baseURL: "https://api.minimax.io/v1",
                      keyPage: "https://www.minimax.io/platform/user-center/basic-information/interface-key", aliases: ["minimax"]),
        KnownProvider(id: "xai", name: "xAI", baseURL: "https://api.x.ai/v1",
                      keyPage: "https://console.x.ai", aliases: ["grok"]),
        KnownProvider(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1",
                      keyPage: "https://console.groq.com/keys"),
        KnownProvider(id: "mistral", name: "Mistral", baseURL: "https://api.mistral.ai/v1",
                      keyPage: "https://console.mistral.ai/api-keys", aliases: ["codestral"]),
        KnownProvider(id: "together", name: "Together AI", baseURL: "https://api.together.xyz/v1",
                      keyPage: "https://api.together.ai/settings/api-keys"),
        KnownProvider(id: "fireworks", name: "Fireworks AI", baseURL: "https://api.fireworks.ai/inference/v1",
                      keyPage: "https://fireworks.ai/account/api-keys"),
        KnownProvider(id: "opencode", name: "OpenCode Zen", baseURL: "https://opencode.ai/zen/v1",
                      keyPage: "https://opencode.ai/auth", aliases: ["zen"]),
        KnownProvider(id: "ollama", name: "Ollama", baseURL: "http://localhost:11434/v1", isLocal: true),
        KnownProvider(id: "lmstudio", name: "LM Studio", baseURL: "http://localhost:1234/v1", isLocal: true),
    ]
}
#endif
