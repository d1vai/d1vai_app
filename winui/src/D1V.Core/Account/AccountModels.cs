using System.Globalization;
using System.Text;
using System.Text.Json;

namespace D1V.Core.Account;

// The account's models, read leniently as the Mac does (the backend sometimes sends numbers as
// strings and the other way round): User.swift, Membership.swift, Project.swift,
// DevEnvironmentService.swift, OAuthSession.swift.

internal static class Lenient
{
    public static string? Str(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return null;
        return v.ValueKind switch
        {
            JsonValueKind.String => v.GetString(),
            JsonValueKind.Number => v.GetRawText(),
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            _ => null,
        };
    }

    public static long? Long(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return null;
        return v.ValueKind switch
        {
            JsonValueKind.Number when v.TryGetInt64(out var l) => l,
            JsonValueKind.Number when v.TryGetDouble(out var d) => (long)d,
            JsonValueKind.String when long.TryParse(v.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var s) => s,
            _ => null,
        };
    }

    public static bool? Bool(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(name, out var v)) return null;
        return v.ValueKind switch
        {
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            JsonValueKind.Number when v.TryGetInt64(out var l) => l != 0,
            _ => null,
        };
    }

    public static JsonElement? Obj(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Object ? v : null;
}

/// <summary>The signed-in account, from <c>GET /api/user/info</c> (User.swift).</summary>
public sealed record AccountUser(long Id, string? Slug = null, string? Email = null, string Picture = "", bool IsOnboarded = true,
    bool IsAdmin = false, string ReferralCode = "", string? Nickname = null, string? LastLoginType = null)
{
    public static AccountUser Read(JsonElement e) => new(
        Lenient.Long(e, "id") ?? 0,
        Lenient.Str(e, "slug"),
        Lenient.Str(e, "email"),
        Lenient.Str(e, "picture") ?? "",
        Lenient.Bool(e, "is_onboarded") ?? false,
        Lenient.Bool(e, "is_admin") ?? false,
        Lenient.Str(e, "referral_code") ?? "",
        Lenient.Str(e, "nickname"),
        Lenient.Str(e, "last_login_type"));

    /// <summary>False when the account has not been attached to an invitation yet.</summary>
    public bool HasReferralCode => ReferralCode.Trim() is { Length: > 0 } code && code != "-";

    /// <summary>Best available name: nickname, slug, email, then <c>#id</c>.</summary>
    public string DisplayName =>
        !string.IsNullOrWhiteSpace(Nickname) ? Nickname! :
        !string.IsNullOrEmpty(Slug) ? Slug! :
        !string.IsNullOrEmpty(Email) ? Email! : "#" + Id.ToString(CultureInfo.InvariantCulture);

    /// <summary>One or two letters for an avatar.</summary>
    public string Initials
    {
        get
        {
            var name = DisplayName.TrimStart('#', '@');
            var letters = name.Split([' ', '.', '_', '-', '@'], StringSplitOptions.RemoveEmptyEntries).Where(p => char.IsLetterOrDigit(p[0])).Take(2).Select(p => char.ToUpperInvariant(p[0]));
            var text = new string(letters.ToArray());
            return text.Length > 0 ? text : "D";
        }
    }

    /// <summary>The cache form (no secrets; the Mac keeps the same in UserDefaults for offline launches).</summary>
    public string ToCacheJson()
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteNumber("id", Id);
            if (Slug is not null) w.WriteString("slug", Slug);
            if (Email is not null) w.WriteString("email", Email);
            w.WriteString("picture", Picture);
            w.WriteBoolean("is_onboarded", IsOnboarded);
            w.WriteBoolean("is_admin", IsAdmin);
            w.WriteString("referral_code", ReferralCode);
            if (Nickname is not null) w.WriteString("nickname", Nickname);
            if (LastLoginType is not null) w.WriteString("last_login_type", LastLoginType);
            w.WriteEndObject();
        }
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    public static AccountUser? FromCacheJson(string? json)
    {
        if (string.IsNullOrEmpty(json)) return null;
        try
        {
            using var document = JsonDocument.Parse(json);
            return Read(document.RootElement) is { Id: > 0 } user ? user : null;
        }
        catch (JsonException) { return null; }
    }
}

/// <summary>Subscription tiers (Membership.swift's Plan). Product names; not translated.</summary>
public enum AccountPlan { Free, Build, Launch }

public static class AccountPlans
{
    public static AccountPlan Parse(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "build" => AccountPlan.Build,
        "launch" => AccountPlan.Launch,
        _ => AccountPlan.Free,
    };

    public static string DisplayName(this AccountPlan plan) => plan switch
    {
        AccountPlan.Build => "Build",
        AccountPlan.Launch => "Launch",
        _ => "Free",
    };
}

/// <summary>Plan, limits and usage, from <c>GET /api/user/membership</c> (Membership.swift).</summary>
public sealed record AccountMembership(AccountPlan Plan, bool IsMember = false, string Source = "free", string? ExpiresAt = null, bool Enforced = false,
    int MaxProjects = 0, long? WorkspaceSecondsPerMonth = null, int Projects = 0, long WorkspaceSeconds = 0, string? PeriodEnd = null,
    bool CanCreateProject = true, bool CanUseCloudWorkspace = true)
{
    public static AccountMembership Read(JsonElement e)
    {
        var limits = Lenient.Obj(e, "limits");
        var usage = Lenient.Obj(e, "usage");
        return new AccountMembership(
            AccountPlans.Parse(Lenient.Str(e, "plan")),
            Lenient.Bool(e, "is_member") ?? false,
            Lenient.Str(e, "source") ?? "free",
            Lenient.Str(e, "expires_at"),
            Lenient.Bool(e, "enforced") ?? false,
            limits is { } l ? (int)(Lenient.Long(l, "max_projects") ?? 0) : 0,
            limits is { } l2 ? Lenient.Long(l2, "workspace_seconds_per_month") : null,
            usage is { } u ? (int)(Lenient.Long(u, "projects") ?? 0) : 0,
            usage is { } u2 ? Lenient.Long(u2, "workspace_seconds") ?? 0 : 0,
            usage is { } u3 ? Lenient.Str(u3, "period_end") : null,
            Lenient.Bool(e, "can_create_project") ?? true,
            Lenient.Bool(e, "can_use_cloud_workspace") ?? true);
    }

    public bool HasUnlimitedWorkspaceHours => WorkspaceSecondsPerMonth is null;
    public double WorkspaceHoursUsed => WorkspaceSeconds / 3600.0;
    public double? WorkspaceHoursLimit => WorkspaceSecondsPerMonth / 3600.0;

    public string ToCacheJson()
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteString("plan", Plan.ToString().ToLowerInvariant());
            w.WriteBoolean("is_member", IsMember);
            w.WriteString("source", Source);
            if (ExpiresAt is not null) w.WriteString("expires_at", ExpiresAt);
            w.WriteBoolean("enforced", Enforced);
            w.WriteStartObject("limits");
            w.WriteNumber("max_projects", MaxProjects);
            if (WorkspaceSecondsPerMonth is { } limit) w.WriteNumber("workspace_seconds_per_month", limit); else w.WriteNull("workspace_seconds_per_month");
            w.WriteEndObject();
            w.WriteStartObject("usage");
            w.WriteNumber("projects", Projects);
            w.WriteNumber("workspace_seconds", WorkspaceSeconds);
            if (PeriodEnd is not null) w.WriteString("period_end", PeriodEnd);
            w.WriteEndObject();
            w.WriteBoolean("can_create_project", CanCreateProject);
            w.WriteBoolean("can_use_cloud_workspace", CanUseCloudWorkspace);
            w.WriteEndObject();
        }
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    public static AccountMembership? FromCacheJson(string? json)
    {
        if (string.IsNullOrEmpty(json)) return null;
        try
        {
            using var document = JsonDocument.Parse(json);
            return Read(document.RootElement);
        }
        catch (JsonException) { return null; }
    }
}

/// <summary>The fields of a project the default-environment bootstrap needs (Project.swift).</summary>
public sealed record AccountProject(string Id, string Name, string? Kind = null, string? DeviceTag = null)
{
    public const string DevEnvironmentKind = "dev_environment";

    public static AccountProject Read(JsonElement e) => new(
        Lenient.Str(e, "id") ?? "",
        Lenient.Str(e, "project_name") ?? "",
        Lenient.Str(e, "project_kind"),
        Lenient.Str(e, "device_tag"));

    public bool IsDevEnvironment => Kind == DevEnvironmentKind;
    public bool IsDeviceDefault => !string.IsNullOrEmpty(DeviceTag);
}

/// <summary>
/// Body of <c>POST /api/projects/create-with-integrations</c> for a device's default project: PAI
/// only, personal, marked with the device tag (DevEnvironmentRequest in DevEnvironmentService.swift).
/// </summary>
public sealed record DevEnvironmentRequest(string ProjectName, string? DeviceTag)
{
    public const string TemplateRepo = "d1v-community/empty-only-env-template";

    public byte[] ToJson()
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            var name = ProjectName.Trim();
            w.WriteStartObject();
            w.WriteString("prompt", $"Create a minimal project environment named \"{name}\" for securely managing project service credentials.");
            w.WriteString("project_name", name);
            w.WriteString("project_kind", AccountProject.DevEnvironmentKind);
            w.WriteNumber("max_desc_len", 120);
            w.WriteString("template_repo", TemplateRepo);
            w.WriteBoolean("auto_deploy_on_execute", false);
            w.WriteBoolean("wait_for_integrations", true);
            w.WriteBoolean("enable_newapi", true);
            w.WriteBoolean("enable_storage", false);
            w.WriteBoolean("enable_pay", false);
            w.WriteBoolean("enable_database", false);
            w.WriteBoolean("enable_resend", false);
            w.WriteBoolean("enable_d1v_login", false);
            if (DeviceTag is not null) w.WriteString("device_tag", DeviceTag);
            w.WriteEndObject();
        }
        return stream.ToArray();
    }
}

/// <summary>
/// The project created for the device and the variables provisioned with it. The values are
/// secrets: they only pass on to the daemon, and <see cref="ToString"/> never shows them.
/// </summary>
public sealed record DevEnvironmentResult(AccountProject Project, IReadOnlyDictionary<string, string> Variables)
{
    public static DevEnvironmentResult Read(JsonElement e)
    {
        var project = Lenient.Obj(e, "project") is { } p ? AccountProject.Read(p) : throw new AccountApiException(AccountErrorKind.Decoding, "missing project");
        var variables = new Dictionary<string, string>(StringComparer.Ordinal);
        if (e.TryGetProperty("environment_variables", out var list) && list.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in list.EnumerateArray())
                if (Lenient.Str(item, "key") is { Length: > 0 } key) variables[key] = Lenient.Str(item, "value") ?? "";
        }
        return new DevEnvironmentResult(project, variables);
    }

    public override string ToString() => $"DevEnvironmentResult(project: {Project.Id}, variables: [{string.Join(", ", Variables.Keys)}])";
}

/// <summary>Web OAuth providers (OAuthSession.swift). Brand names; not translated.</summary>
public enum OAuthProvider { Google, GitHub, Microsoft, Apple }

public static class OAuthProviders
{
    public static string Id(this OAuthProvider provider) => provider switch
    {
        OAuthProvider.Google => "google",
        OAuthProvider.GitHub => "github",
        OAuthProvider.Microsoft => "microsoft",
        _ => "apple",
    };

    public static string DisplayName(this OAuthProvider provider) => provider switch
    {
        OAuthProvider.Google => "Google",
        OAuthProvider.GitHub => "GitHub",
        OAuthProvider.Microsoft => "Microsoft",
        _ => "Apple",
    };

    public static OAuthProvider? Parse(string? id) => id?.Trim().ToLowerInvariant() switch
    {
        "google" => OAuthProvider.Google,
        "github" => OAuthProvider.GitHub,
        "microsoft" => OAuthProvider.Microsoft,
        "apple" => OAuthProvider.Apple,
        _ => null,
    };
}

/// <summary>
/// The <c>d1vai://login?…&amp;code=…</c> callback the backend's OAuth bridge opens after a web
/// sign-in (OAuthCallback in OAuthSession.swift). The backend only accepts <c>d1vai://login</c> (or
/// its own web origins) as <c>redirectTo</c> and keeps its query, so the app adds a one-time
/// <c>app_state</c> there and only finishes a callback that brings it back.
/// </summary>
public static class OAuthCallback
{
    public const string Scheme = "d1vai";
    public const string Redirect = "d1vai://login";
    public const string StateParameter = "app_state";

    public static bool IsLoginCallback(Uri? url)
    {
        if (url is null || !url.IsAbsoluteUri || !url.Scheme.Equals(Scheme, StringComparison.OrdinalIgnoreCase)) return false;
        var path = url.AbsolutePath.Trim('/');
        return url.Host.Equals("login", StringComparison.OrdinalIgnoreCase) || path.Equals("login", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>The redirect for one sign-in: <c>d1vai://login?app_state=&lt;state&gt;</c>.</summary>
    public static string RedirectFor(string state) => $"{Redirect}?{StateParameter}={Uri.EscapeDataString(state)}";

    public static Dictionary<string, string> Query(Uri url)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var pair in url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = pair.IndexOf('=');
            var key = Uri.UnescapeDataString((eq < 0 ? pair : pair[..eq]).Replace('+', ' '));
            var value = eq < 0 ? "" : Uri.UnescapeDataString(pair[(eq + 1)..].Replace('+', ' '));
            result.TryAdd(key, value.Trim());
        }
        return result;
    }

    /// <summary>The authorization code, or the error the provider reported (as <see cref="AccountErrorKind.OAuth"/>).</summary>
    public static string Code(Uri url)
    {
        if (!IsLoginCallback(url)) throw new AccountApiException(AccountErrorKind.InvalidUrl);
        var query = Query(url);
        string? Value(string name) => query.TryGetValue(name, out var v) && v.Length > 0 ? v : null;
        if ((Value("oauth_error") ?? Value("error")) is { } failure)
            throw new AccountApiException(AccountErrorKind.OAuth, Value("oauth_error_description") ?? Value("error_description") ?? failure);
        return Value("code") ?? throw new AccountApiException(AccountErrorKind.OAuth);
    }

    public static OAuthProvider? Provider(Uri url) =>
        Query(url).TryGetValue("provider", out var p) ? OAuthProviders.Parse(p) :
        Query(url).TryGetValue("oauth", out var o) ? OAuthProviders.Parse(o) : null;

    public static string? State(Uri url) => Query(url).TryGetValue(StateParameter, out var s) && s.Length > 0 ? s : null;
}
