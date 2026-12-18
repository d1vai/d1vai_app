using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Options;

/// <summary>
/// A model provider D1V knows by address. Known providers are suggested while the user types an
/// address, and an address that matches one is labelled with its name; any other address is a
/// third-party provider. Nothing here is a secret or a default connection: a provider is used
/// only after the user adds it with their own key.
/// </summary>
public sealed record KnownProvider
{
    public required string Id { get; init; }
    public required string Name { get; init; }
    public required string BaseUrl { get; init; }
    public LocalProviderProtocolChoice Protocol { get; init; } = LocalProviderProtocolChoice.Auto;
    /// <summary>Where the user gets a key; null when none is needed.</summary>
    public Uri? KeyPage { get; init; }
    /// <summary>True for servers on this computer, which take no key.</summary>
    public bool IsLocal { get; init; }
    /// <summary>Other words a search matches ("kimi" finds Moonshot).</summary>
    public ValueList<string> Aliases { get; init; } = ValueList<string>.Empty;

    private static KnownProvider Make(string id, string name, string baseUrl, LocalProviderProtocolChoice protocol = LocalProviderProtocolChoice.Auto,
        string? keyPage = null, bool isLocal = false, ValueList<string>? aliases = null) => new()
    {
        Id = id, Name = name, BaseUrl = baseUrl, Protocol = protocol,
        KeyPage = keyPage is not null && Uri.TryCreate(keyPage, UriKind.Absolute, out var page) ? page : null,
        IsLocal = isLocal, Aliases = aliases ?? ValueList<string>.Empty,
    };

    public string Host => HostOf(BaseUrl) ?? "";

    /// <summary>Lower-cased host and port of an address, accepting one typed without a scheme.</summary>
    public static string? HostOf(string address)
    {
        var text = address.Trim();
        if (text.Length == 0) return null;
        if (!text.Contains("://", StringComparison.Ordinal)) text = "https://" + text;
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || uri.Host.Length == 0) return null;
        return uri.Host.ToLowerInvariant() + (uri.IsDefaultPort ? "" : ":" + uri.Port);
    }

    /// <summary>
    /// The known provider an address belongs to, by host and port (<c>127.0.0.1</c> and <c>::1</c>
    /// count as <c>localhost</c>). When several share a host, the one whose address the text contains wins.
    /// </summary>
    public static KnownProvider? Match(string address)
    {
        if (HostOf(address) is not { } raw) return null;
        var host = LoopbackAsLocalhost(raw);
        var candidates = All.Where(p => LoopbackAsLocalhost(p.Host) == host).ToList();
        if (candidates.Count <= 1) return candidates.FirstOrDefault();
        var text = address.ToLowerInvariant();
        return candidates.FirstOrDefault(p => text.Contains(p.BaseUrl.ToLowerInvariant().Replace("https://", "", StringComparison.Ordinal), StringComparison.Ordinal))
            ?? candidates[0];
    }

    private static string LoopbackAsLocalhost(string host)
    {
        foreach (var loopback in (string[])["127.0.0.1", "[::1]", "::1"])
            if (host == loopback || host.StartsWith(loopback + ":", StringComparison.Ordinal)) return "localhost" + host[loopback.Length..];
        return host;
    }

    /// <summary>Providers matching what the user typed in the address field: by name, alias or address. Empty text suggests them all.</summary>
    public static ValueList<KnownProvider> Suggestions(string text)
    {
        var query = text.Trim().ToLowerInvariant().Replace("https://", "", StringComparison.Ordinal).Replace("http://", "", StringComparison.Ordinal);
        if (query.Length == 0) return All;
        return All.Where(p =>
            p.Name.ToLowerInvariant().Contains(query, StringComparison.Ordinal)
            || p.Aliases.Any(a => a.Contains(query, StringComparison.Ordinal))
            || p.BaseUrl.ToLowerInvariant().Contains(query, StringComparison.Ordinal)
            || query.StartsWith(p.Host, StringComparison.Ordinal)).ToValueList();
    }

    /// <summary>Ordered as they are suggested: the most used first, servers on this computer last.</summary>
    public static readonly ValueList<KnownProvider> All =
    [
        Make("openai", "OpenAI", "https://api.openai.com/v1", keyPage: "https://platform.openai.com/api-keys", aliases: ["gpt", "chatgpt", "codex"]),
        Make("anthropic", "Anthropic", "https://api.anthropic.com", LocalProviderProtocolChoice.Anthropic,
            keyPage: "https://console.anthropic.com/settings/keys", aliases: ["claude"]),
        Make("gemini", "Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai",
            keyPage: "https://aistudio.google.com/apikey", aliases: ["google", "gemini"]),
        Make("openrouter", "OpenRouter", "https://openrouter.ai/api/v1", keyPage: "https://openrouter.ai/keys"),
        Make("deepseek", "DeepSeek", "https://api.deepseek.com", keyPage: "https://platform.deepseek.com/api_keys", aliases: ["深度求索"]),
        Make("moonshot", "Moonshot (Kimi)", "https://api.moonshot.cn/v1",
            keyPage: "https://platform.moonshot.cn/console/api-keys", aliases: ["kimi", "月之暗面"]),
        Make("moonshot-global", "Moonshot (Kimi) Global", "https://api.moonshot.ai/v1",
            keyPage: "https://platform.moonshot.ai/console/api-keys", aliases: ["kimi"]),
        Make("zhipu", "Zhipu GLM", "https://open.bigmodel.cn/api/paas/v4",
            keyPage: "https://open.bigmodel.cn/usercenter/apikeys", aliases: ["glm", "智谱", "bigmodel"]),
        Make("zai", "Z.ai (GLM) Global", "https://api.z.ai/api/paas/v4",
            keyPage: "https://z.ai/manage-apikey/apikey-list", aliases: ["glm", "zai"]),
        Make("dashscope", "Alibaba Qwen (DashScope)", "https://dashscope.aliyuncs.com/compatible-mode/v1",
            keyPage: "https://bailian.console.aliyun.com/?apiKey=1", aliases: ["qwen", "通义", "百炼", "aliyun"]),
        Make("dashscope-intl", "Alibaba Qwen International", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
            keyPage: "https://modelstudio.console.alibabacloud.com/", aliases: ["qwen", "alibaba"]),
        Make("volcengine", "Volcengine Ark (Doubao)", "https://ark.cn-beijing.volces.com/api/v3",
            keyPage: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey", aliases: ["doubao", "豆包", "火山", "ark"]),
        Make("siliconflow", "SiliconFlow", "https://api.siliconflow.cn/v1", keyPage: "https://cloud.siliconflow.cn/account/ak", aliases: ["硅基流动"]),
        Make("minimax", "MiniMax", "https://api.minimaxi.com/v1",
            keyPage: "https://platform.minimaxi.com/user-center/basic-information/interface-key"),
        Make("minimax-global", "MiniMax Global", "https://api.minimax.io/v1",
            keyPage: "https://www.minimax.io/platform/user-center/basic-information/interface-key", aliases: ["minimax"]),
        Make("xai", "xAI", "https://api.x.ai/v1", keyPage: "https://console.x.ai", aliases: ["grok"]),
        Make("groq", "Groq", "https://api.groq.com/openai/v1", keyPage: "https://console.groq.com/keys"),
        Make("mistral", "Mistral", "https://api.mistral.ai/v1", keyPage: "https://console.mistral.ai/api-keys", aliases: ["codestral"]),
        Make("together", "Together AI", "https://api.together.xyz/v1", keyPage: "https://api.together.ai/settings/api-keys"),
        Make("fireworks", "Fireworks AI", "https://api.fireworks.ai/inference/v1", keyPage: "https://fireworks.ai/account/api-keys"),
        Make("opencode", "OpenCode Zen", "https://opencode.ai/zen/v1", keyPage: "https://opencode.ai/auth", aliases: ["zen"]),
        Make("ollama", "Ollama", "http://localhost:11434/v1", isLocal: true),
        Make("lmstudio", "LM Studio", "http://localhost:1234/v1", isLocal: true),
    ];
}

/// <summary>Addresses that stay on this computer or the local network.</summary>
public static class LocalNetworkAddress
{
    /// <summary>
    /// <c>localhost</c>, loopback, private IPv4 ranges (10/8, 172.16/12, 192.168/16), link-local,
    /// <c>*.local</c> (Bonjour) and IPv6 loopback, unique-local and link-local addresses.
    /// </summary>
    public static bool IsLocal(string rawHost)
    {
        var host = rawHost.ToLowerInvariant();
        if (host.StartsWith('[') && host.EndsWith(']') && host.Length >= 2) host = host[1..^1];
        // KnownProvider.HostOf may keep the port.
        if (!host.Contains("::", StringComparison.Ordinal) && host.Count(c => c == ':') == 1) host = host[..host.IndexOf(':')];
        if (host == "localhost" || host.EndsWith(".localhost", StringComparison.Ordinal) || host.EndsWith(".local", StringComparison.Ordinal)) return true;
        if (host.Contains(':'))
        {
            // IPv6 (possibly with a port from HostOf).
            if (host.StartsWith('[') && host.IndexOf(']') is var close and > 0) host = host[1..close];
            return host == "::1" || host.StartsWith("::1:", StringComparison.Ordinal) || host.StartsWith("fe80:", StringComparison.Ordinal)
                || host.StartsWith("fc", StringComparison.Ordinal) || host.StartsWith("fd", StringComparison.Ordinal);
        }
        var pieces = host.Split('.');
        if (pieces.Length != 4) return false;
        var parts = new byte[4];
        for (var i = 0; i < 4; i++)
            if (!byte.TryParse(pieces[i], System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out parts[i])) return false;
        return parts[0] switch
        {
            127 or 10 => true,
            192 => parts[1] == 168,
            169 => parts[1] == 254,
            172 => parts[1] is >= 16 and <= 31,
            _ => false,
        };
    }
}

public enum ProviderDraftProblem { NoAddress, BadAddress, KeyNeededForNewHost }

/// <summary>
/// What the provider editor holds, and the rules it follows: which known provider the address
/// belongs to, when it is a third-party one, the name it suggests, and what Save sends.
/// ToString never shows the typed key.
/// </summary>
public sealed record ProviderDraft
{
    /// <summary>The profile being edited; null for a new one.</summary>
    public string? Id { get; set; }
    public string Address { get; set; } = "";
    public string Name { get; set; } = "";
    /// <summary>Typed key; empty keeps the saved one when editing.</summary>
    public string Key { get; set; } = "";
    public LocalProviderProtocolChoice Protocol { get; set; } = LocalProviderProtocolChoice.Auto;
    /// <summary>Comma- or line-separated model ids; empty uses the provider's own list.</summary>
    public string ModelsText { get; set; } = "";
    public bool MakeDefault { get; set; }
    /// <summary>The name was typed by the user, so picking another address no longer replaces it.</summary>
    public bool NameEdited { get; set; }
    /// <summary>The address the profile was saved with, to tell when its host changes.</summary>
    public string? SavedAddress { get; set; }

    public ProviderDraft() { }

    public ProviderDraft(LocalModelProvider editing)
    {
        Id = editing.Id;
        Address = editing.BaseUrl ?? "";
        SavedAddress = editing.BaseUrl;
        Name = editing.Name;
        NameEdited = true;
        Protocol = editing.RequestedProtocol ?? LocalProviderProtocolChoice.Auto;
        ModelsText = string.Join(", ", editing.PinnedModels);
        MakeDefault = editing.IsDefault;
    }

    public override string ToString() =>
        $"ProviderDraft(id: {Id ?? "new"}, address: {Address}, key: {(Key.Length == 0 ? "none" : "<redacted>")})";

    public bool IsEditing => Id is not null;

    /// <summary>The address as it is sent: <c>https://</c> added when no scheme was typed, no trailing slash.</summary>
    public string? NormalizedAddress
    {
        get
        {
            var text = Address.Trim();
            if (text.Length == 0 || text.Any(char.IsWhiteSpace)) return null;
            if (!text.Contains("://", StringComparison.Ordinal))
            {
                // Servers on this computer or the local network usually speak plain HTTP.
                var host = Uri.TryCreate("http://" + text, UriKind.Absolute, out var probe) ? probe.Host : "";
                text = (LocalNetworkAddress.IsLocal(host) ? "http://" : "https://") + text;
            }
            text = text.TrimEnd('/');
            if (!Uri.TryCreate(text, UriKind.Absolute, out var uri)) return null;
            var scheme = uri.Scheme.ToLowerInvariant();
            if (scheme is not ("https" or "http") || uri.Host.Length == 0) return null;
            // A bare word ("kimi") is a search for a provider, not an address: an address names a
            // domain, an IP address, localhost or a port.
            if (!(uri.Host.Contains('.') || uri.Host.Contains(':') || uri.Host == "localhost" || !uri.IsDefaultPort)) return null;
            return text;
        }
    }

    public string? Host => NormalizedAddress is { } a ? KnownProvider.HostOf(a) : null;

    /// <summary>The known provider of the address, if any.</summary>
    public KnownProvider? Known => NormalizedAddress is { } a ? KnownProvider.Match(a) : null;

    /// <summary>A valid address no known provider has.</summary>
    public bool IsThirdParty => NormalizedAddress is not null && Known is null;

    public bool IsLocal => Known?.IsLocal ?? false;

    /// <summary>The address is on this computer or the local network: it works offline and usually needs no key.</summary>
    public bool IsOnLocalNetwork => Host is { } h && LocalNetworkAddress.IsLocal(h);

    /// <summary>The host differs from the saved one, so the saved key will not be sent there.</summary>
    public bool HostChanged => SavedAddress is { } saved && Host is { } host && KnownProvider.HostOf(saved) != host;

    public string TrimmedKey => Key.Trim();

    /// <summary>Why Save is not possible yet; null when it is.</summary>
    public ProviderDraftProblem? Problem
    {
        get
        {
            if (NormalizedAddress is null) return Address.Trim(' ', '\t').Length == 0 ? ProviderDraftProblem.NoAddress : ProviderDraftProblem.BadAddress;
            if (IsEditing && HostChanged && TrimmedKey.Length == 0) return ProviderDraftProblem.KeyNeededForNewHost;
            return null;
        }
    }

    public ValueList<string> Models =>
        ModelsText.Split([',', '\n', '\r', '\u2028', '\u2029', '\u0085'], StringSplitOptions.None)
            .Select(m => m.Trim(' ', '\t')).Where(m => m.Length > 0).ToValueList();

    /// <summary>The name to save: the typed one, else the known provider's, else the host.</summary>
    public string EffectiveName => Name.Trim() is { Length: > 0 } typed ? typed : Known?.Name ?? Host ?? "";

    /// <summary>Picks a suggested provider: its address, protocol and (unless typed) its name.</summary>
    public void Apply(KnownProvider provider)
    {
        Address = provider.BaseUrl;
        Protocol = provider.Protocol;
        if (!NameEdited) Name = provider.Name;
    }

    /// <summary>Keeps the suggested name in step with the address while the user has not typed one.</summary>
    public void AddressChanged()
    {
        if (!NameEdited) Name = Known?.Name ?? "";
    }

    public LocalProvidersSaveParams? SaveParams()
    {
        if (Problem is not null || NormalizedAddress is not { } url) return null;
        return new LocalProvidersSaveParams(EffectiveName, url, Protocol, TrimmedKey.Length == 0 ? null : TrimmedKey, Models, MakeDefault, Id);
    }

    public LocalProvidersTestParams? TestParams() =>
        NormalizedAddress is { } url ? new LocalProvidersTestParams(url, Protocol, TrimmedKey.Length == 0 ? null : TrimmedKey, Id) : null;
}
