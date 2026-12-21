using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Port of the wire parts of LocalSessionOptions.swift (models.list, env.status, env.merge,
// sessions.archive result), LocalProviders.swift (providers.save / remove / test) and
// LocalAccount.swift (account.*). Types that carry a secret never show it in ToString().

public sealed record LocalModelsListParams(string? Cwd) : IWire<LocalModelsListParams>
{
    public static LocalModelsListParams Read(JsonElement e) => new(e.OptStr("cwd"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Opt("cwd", Cwd); w.WriteBoolean("include_agents", true); w.WriteEndObject(); }
}

public sealed record LocalModelInfo(string Id, string? Name = null, bool SupportsEffort = false) : IWire<LocalModelInfo>
{
    /// <summary>The name shown in menus.</summary>
    public string DisplayName => Name?.Trim() is { Length: > 0 } t ? t : Id;

    public static LocalModelInfo Read(JsonElement e) => new(e.Str("id"), e.OptStr("name"), e.BoolOr("supports_effort", false));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.Opt("name", Name);
        w.WriteBoolean("supports_effort", SupportsEffort);
        w.WriteEndObject();
    }
}

/// <summary>One provider of models.list. A null <c>Id</c> is the folder's D1V PAI key.</summary>
public sealed record LocalModelProvider : IWire<LocalModelProvider>
{
    public string? Id { get; init; }
    public required string Name { get; init; }
    public LocalProviderKind Kind { get; init; } = LocalProviderKind.Profile;
    public bool Available { get; init; } = true;
    /// <summary>Why the provider cannot be used, when it is not available.</summary>
    public string? Reason { get; init; }
    public LocalWireProtocol Protocol { get; init; } = LocalWireProtocol.Chat;
    public ValueList<LocalModelInfo> Models { get; init; } = ValueList<LocalModelInfo>.Empty;
    /// <summary>PAI only: the account's default environment supplies the key.</summary>
    public bool AccountDefault { get; init; }
    public string? BaseUrl { get; init; }
    public LocalProviderProtocolChoice? RequestedProtocol { get; init; }
    public ValueList<string> PinnedModels { get; init; } = ValueList<string>.Empty;
    public bool IsDefault { get; init; }
    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public string Key => Id ?? "";
    public bool IsPai => Id is null;
    public bool UsesAccountDefault => IsPai && Available && AccountDefault;
    public string DisplayName => Name.Trim() is { Length: > 0 } t ? t : Id ?? "D1V PAI";
    public LocalModelInfo? Model(string id) => Models.FirstOrDefault(m => m.Id == id);

    public static LocalModelProvider Read(JsonElement e)
    {
        var id = e.OptStr("id");
        var names = new WireEnumNames.Builder();
        return new()
        {
            Id = id,
            Name = e.OptStr("name") ?? id ?? "D1V PAI",
            Kind = e.EnumOr("kind", id is null ? LocalProviderKind.Pai : LocalProviderKind.Profile, names),
            Available = e.BoolOr("available", true),
            Reason = e.OptStr("reason"),
            Protocol = e.EnumOr("protocol", LocalWireProtocol.Chat, names),
            Models = e.ListOr("models", LocalModelInfo.Read),
            AccountDefault = Tolerant(() => e.BoolOr("account_default", false), false),
            BaseUrl = Tolerant(() => e.OptStr("base_url"), null),
            RequestedProtocol = Tolerant(() => e.OptEnum<LocalProviderProtocolChoice>("requested_protocol", names), null),
            PinnedModels = Tolerant(() => e.StringsOr("pinned_models"), ValueList<string>.Empty),
            IsDefault = Tolerant(() => e.BoolOr("is_default", false), false),
            UnknownEnumNames = names.Build(),
        };
    }

    private static T Tolerant<T>(Func<T> read, T fallback)
    {
        try { return read(); } catch (WireFormatException) { return fallback; }
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Opt("id", Id);
        w.WriteString("name", Name);
        w.Enum("kind", Kind, UnknownEnumNames);
        w.WriteBoolean("available", Available);
        w.Opt("reason", Reason);
        w.Enum("protocol", Protocol, UnknownEnumNames);
        w.List("models", Models);
        w.WriteBoolean("account_default", AccountDefault);
        w.Opt("base_url", BaseUrl);
        w.OptEnum("requested_protocol", RequestedProtocol, UnknownEnumNames);
        w.Strings("pinned_models", PinnedModels);
        w.WriteBoolean("is_default", IsDefault);
        w.WriteEndObject();
    }
}

public sealed record LocalModelDefault(string? Provider, string Model) : IWire<LocalModelDefault>
{
    public static LocalModelDefault Read(JsonElement e) => new(e.OptStr("provider"), e.Str("model"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Opt("provider", Provider); w.WriteString("model", Model); w.WriteEndObject(); }
}

public sealed record LocalModelsListResult(ValueList<LocalModelProvider> Providers, LocalModelDefault? Default) : IWire<LocalModelsListResult>
{
    public LocalModelProvider? Provider(string? id) => Providers.FirstOrDefault(p => p.Id == id);

    public static LocalModelsListResult Read(JsonElement e) => new(e.ListOr("providers", LocalModelProvider.Read), e.OptObj<LocalModelDefault>("default"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("providers", Providers); w.OptObj("default", Default); w.WriteEndObject(); }
}

public sealed record LocalEnvStatusParams(string Cwd) : IWire<LocalEnvStatusParams>
{
    public static LocalEnvStatusParams Read(JsonElement e) => new(e.Str("cwd"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("cwd", Cwd); w.WriteEndObject(); }
}

/// <summary>What a folder's .env holds. Key names only, never values.</summary>
public sealed record LocalEnvStatus(bool EnvFile, string? ProjectId = null, bool HasPaiKey = false, ValueList<string>? Keys = null) : IWire<LocalEnvStatus>
{
    public ValueList<string> KeyNames => Keys ?? ValueList<string>.Empty;
    /// <summary>True when the folder is bound to a D1V project environment.</summary>
    public bool IsBound => !string.IsNullOrEmpty(ProjectId);

    public static LocalEnvStatus Read(JsonElement e) =>
        new(e.BoolOr("env_file", false), e.OptStr("project_id"), e.BoolOr("has_pai_key", false), e.StringsOr("keys"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteBoolean("env_file", EnvFile);
        w.Opt("project_id", ProjectId);
        w.WriteBoolean("has_pai_key", HasPaiKey);
        w.Strings("keys", KeyNames);
        w.WriteEndObject();
    }
}

/// <summary>One variable sent to env.merge. Its value is a secret: ToString never shows it.</summary>
public sealed record LocalEnvMergeVariable(string Key, string Value) : IWire<LocalEnvMergeVariable>
{
    public override string ToString() => $"{Key}=<redacted>";
    public static LocalEnvMergeVariable Read(JsonElement e) => new(e.Str("key"), e.Str("value"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("key", Key); w.WriteString("value", Value); w.WriteEndObject(); }
}

public sealed record LocalEnvMergeParams(string Cwd, ValueList<LocalEnvMergeVariable> Variables, LocalEnvMergeMode Mode = LocalEnvMergeMode.Fill)
    : IWire<LocalEnvMergeParams>
{
    public override string ToString() => $"LocalEnvMergeParams(cwd: {Cwd}, variables: [{string.Join(", ", Variables)}], mode: {Mode})";
    public static LocalEnvMergeParams Read(JsonElement e) =>
        new(e.Str("cwd"), e.List("variables", LocalEnvMergeVariable.Read), e.EnumOr("mode", LocalEnvMergeMode.Fill));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("cwd", Cwd);
        w.List("variables", Variables);
        w.Enum("mode", Mode);
        w.WriteEndObject();
    }
}

public sealed record LocalEnvMergeResult(ValueList<string> Added, ValueList<string> Replaced, ValueList<string> Kept) : IWire<LocalEnvMergeResult>
{
    public static LocalEnvMergeResult Read(JsonElement e) => new(e.StringsOr("added"), e.StringsOr("replaced"), e.StringsOr("kept"));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Strings("added", Added);
        w.Strings("replaced", Replaced);
        w.Strings("kept", Kept);
        w.WriteEndObject();
    }
}

/// <summary>sessions.archive result: whether a worktree session's worktree was kept, where and why. Decodes from anything.</summary>
public sealed record LocalArchiveResult(bool WorktreeKept = false, string? Path = null, string? Reason = null) : IWire<LocalArchiveResult>
{
    public static LocalArchiveResult Read(JsonElement e)
    {
        if (e.ValueKind != JsonValueKind.Object) return new();
        bool kept = e.TryGetProperty("worktree_kept", out var k) && k.ValueKind == JsonValueKind.True;
        string? Str(string name) => e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        return new(kept, Str("path"), Str("reason"));
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteBoolean("worktree_kept", WorktreeKept);
        w.Opt("path", Path);
        w.Opt("reason", Reason);
        w.WriteEndObject();
    }
}

// MARK: - providers.* (LocalProviders.swift)

public static class LocalProviderProtocolChoices
{
    public static readonly IReadOnlyList<LocalProviderProtocolChoice> Offered =
        [LocalProviderProtocolChoice.Auto, LocalProviderProtocolChoice.Chat, LocalProviderProtocolChoice.Responses, LocalProviderProtocolChoice.Anthropic];
}

/// <summary>Saves a provider profile. The key goes only when non-empty and never shows in ToString().</summary>
public sealed record LocalProvidersSaveParams(string Name, string BaseUrl, LocalProviderProtocolChoice Protocol = LocalProviderProtocolChoice.Auto,
    string? ApiKey = null, ValueList<string>? Models = null, bool? MakeDefault = null, string? Id = null) : IWire<LocalProvidersSaveParams>
{
    public override string ToString() =>
        $"LocalProvidersSaveParams(id: {Id ?? "new"}, base_url: {BaseUrl}, api_key: {(string.IsNullOrEmpty(ApiKey) ? "none" : "<redacted>")})";

    public static LocalProvidersSaveParams Read(JsonElement e) => new(e.Str("name"), e.Str("base_url"), e.EnumOr("protocol", LocalProviderProtocolChoice.Auto),
        e.OptStr("api_key"), e.StringsOr("models"), e.OptBool("make_default"), e.OptStr("id"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Opt("id", Id);
        w.WriteString("name", Name);
        w.WriteString("base_url", BaseUrl);
        w.Enum("protocol", Protocol);
        if (!string.IsNullOrEmpty(ApiKey)) w.WriteString("api_key", ApiKey);
        w.Strings("models", Models ?? ValueList<string>.Empty);
        w.Opt("make_default", MakeDefault);
        w.WriteEndObject();
    }
}

public sealed record LocalProvidersSaveResult(string Id) : IWire<LocalProvidersSaveResult>
{
    public static LocalProvidersSaveResult Read(JsonElement e) => new(e.Str("id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("id", Id); w.WriteEndObject(); }
}

public sealed record LocalProvidersRemoveParams(string Id) : IWire<LocalProvidersRemoveParams>
{
    public static LocalProvidersRemoveParams Read(JsonElement e) => new(e.Str("id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("id", Id); w.WriteEndObject(); }
}

/// <param name="Bearer">
/// <c>bearer</c>: send an Anthropic-protocol key as a bearer token instead of <c>x-api-key</c>. Always written, as
/// serde does (<c>#[serde(default)] pub bearer: bool</c>). The daemon uses this flag, not the saved profile's
/// <c>auth</c>, when it tests; nothing in the protocol reports or saves a profile's key header (<c>providers.save</c>
/// has no such field, <c>models.list</c> does not show it), so like the Mac app this client sends false.
/// </param>
public sealed record LocalProvidersTestParams(string BaseUrl, LocalProviderProtocolChoice Protocol = LocalProviderProtocolChoice.Auto,
    string? ApiKey = null, string? Id = null, bool Bearer = false) : IWire<LocalProvidersTestParams>
{
    public override string ToString() =>
        $"LocalProvidersTestParams(base_url: {BaseUrl}, api_key: {(string.IsNullOrEmpty(ApiKey) ? "none" : "<redacted>")})";

    public static LocalProvidersTestParams Read(JsonElement e) =>
        new(e.Str("base_url"), e.EnumOr("protocol", LocalProviderProtocolChoice.Auto), e.OptStr("api_key"), e.OptStr("id"), e.BoolOr("bearer", false));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("base_url", BaseUrl);
        w.Enum("protocol", Protocol);
        if (!string.IsNullOrEmpty(ApiKey)) w.WriteString("api_key", ApiKey);
        w.Opt("id", Id);
        w.WriteBoolean("bearer", Bearer);
        w.WriteEndObject();
    }
}

public sealed record LocalProvidersTestResult(bool Ok, ValueList<LocalModelInfo> Models, LocalWireProtocol? Protocol = null, string? Error = null)
    : IWire<LocalProvidersTestResult>
{
    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalProvidersTestResult Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.BoolOr("ok", false), e.ListOr("models", LocalModelInfo.Read), e.OptEnum<LocalWireProtocol>("protocol", names), e.OptStr("error"))
        {
            UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteBoolean("ok", Ok);
        w.List("models", Models);
        w.OptEnum("protocol", Protocol, UnknownEnumNames);
        w.Opt("error", Error);
        w.WriteEndObject();
    }
}

// MARK: - account.* (LocalAccount.swift)

/// <summary>Params of account.status and account.clear_default_env: <c>{}</c>.</summary>
public sealed record LocalAccountEmptyParams : IWire<LocalAccountEmptyParams>
{
    public static readonly LocalAccountEmptyParams Instance = new();
    public static LocalAccountEmptyParams Read(JsonElement e) => Instance;
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteEndObject(); }
}

public sealed record LocalDefaultEnv(string ProjectId, string? BaseUrl = null) : IWire<LocalDefaultEnv>
{
    public static LocalDefaultEnv Read(JsonElement e) => new(e.StrOr("project_id", ""), e.OptStr("base_url"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("project_id", ProjectId); w.Opt("base_url", BaseUrl); w.WriteEndObject(); }
}

/// <summary>account.status: the account's default environment, or null. An empty project id reads as none.</summary>
public sealed record LocalAccountStatus(LocalDefaultEnv? DefaultEnv = null) : IWire<LocalAccountStatus>
{
    public static LocalAccountStatus Read(JsonElement e)
    {
        LocalDefaultEnv? env = null;
        try { env = e.OptObj<LocalDefaultEnv>("default_env"); } catch (WireFormatException) { }
        return new(string.IsNullOrEmpty(env?.ProjectId) ? null : env);
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WritePropertyName("default_env");
        if (DefaultEnv is null) w.WriteNullValue(); else DefaultEnv.Write(w);
        w.WriteEndObject();
    }
}

public sealed record LocalSetDefaultEnvParams(string ProjectId, string PaiApiKey, string? BaseUrl = null) : IWire<LocalSetDefaultEnvParams>
{
    public override string ToString() => $"LocalSetDefaultEnvParams(project_id: {ProjectId}, pai_api_key: <redacted>)";
    public static LocalSetDefaultEnvParams Read(JsonElement e) => new(e.StrOr("project_id", ""), e.StrOr("pai_api_key", ""), e.OptStr("base_url"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("project_id", ProjectId);
        w.WriteString("pai_api_key", PaiApiKey);
        w.Opt("base_url", BaseUrl);
        w.WriteEndObject();
    }
}

public sealed record LocalAgentUsage(JsonElement Data) : IWire<LocalAgentUsage>
{
    public sealed record Window(string Label, double Used);
    public sealed record Provider(string Id, string Name, string Status, string Account, string[] Accounts, Window[] Windows);
    public static LocalAgentUsage Read(JsonElement e) => new(e.Clone());
    public void Write(Utf8JsonWriter w) => Data.WriteTo(w);
    public IEnumerable<Provider> Providers => Data.GetProperty("providers").EnumerateArray().Select(p =>
        new Provider(p.Str("id"), p.Str("name"), p.Str("status"), p.Str("account"),
            p.GetProperty("accounts").EnumerateArray().Select(a => a.GetString()!).ToArray(),
            p.GetProperty("windows").EnumerateArray().Select(w => new Window(w.Str("label"), w.GetProperty("used").GetDouble())).ToArray()));
}
