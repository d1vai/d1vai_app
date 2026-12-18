using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace D1V.Core.Account;

/// <summary>
/// Removes secrets from text before it is traced or shown: JWTs (the session token, OAuth
/// exchange codes), bearer values, <c>sk-…</c> keys (PAI keys), and the values of
/// <c>code=</c>, <c>token=</c>, <c>password=</c>, <c>pai_api_key</c>, <c>D1V_PAI_API_KEY</c>.
/// Every trace line of the account code passes through <see cref="Redact"/>.
/// </summary>
public static partial class AccountRedactor
{
    public const string Mask = "<redacted>";

    [GeneratedRegex(@"eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]*")]
    private static partial Regex JwtPattern();

    [GeneratedRegex(@"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+")]
    private static partial Regex BearerPattern();

    [GeneratedRegex(@"\bsk-[A-Za-z0-9_-]{6,}")]
    private static partial Regex KeyPattern();

    [GeneratedRegex(@"(?i)((?:[?&\s""']|^)(?:code|token|access_token|refresh_token|password|verify_code|pai_api_key|d1v_pai_api_key|api_key)[""']?\s*[=:]\s*[""']?)[^&\s""',}]+")]
    private static partial Regex AssignmentPattern();

    /// <summary>The text with every secret replaced by <see cref="Mask"/>.</summary>
    public static string Redact(string? text)
    {
        if (string.IsNullOrEmpty(text)) return text ?? "";
        var result = JwtPattern().Replace(text, Mask);
        result = BearerPattern().Replace(result, "Bearer " + Mask);
        result = KeyPattern().Replace(result, Mask);
        result = AssignmentPattern().Replace(result, m => m.Groups[1].Value + Mask);
        return result;
    }

    /// <summary>True when <paramref name="text"/> still holds something token-shaped (tests scan logs with it).</summary>
    public static bool LooksSecret(string text) =>
        JwtPattern().IsMatch(text) || KeyPattern().IsMatch(text) || BearerPattern().Matches(text).Any(m => !m.Value.EndsWith(Mask, StringComparison.Ordinal));
}

/// <summary>Where the account code traces (the app's log file). Every message is redacted before it gets here.</summary>
public interface IAccountLog
{
    void Write(string message);
}

public static class AccountLogExtensions
{
    /// <summary>Writes <paramref name="message"/> after <see cref="AccountRedactor.Redact"/>.</summary>
    public static void Trace(this IAccountLog? log, string message)
    {
        if (log is null) return;
        try { log.Write(AccountRedactor.Redact(message)); }
        catch (Exception) { }
    }
}

/// <summary>An <see cref="IAccountLog"/> over a delegate.</summary>
public sealed class DelegateAccountLog(Action<string> write) : IAccountLog
{
    public void Write(string message) => write(message);
}

/// <summary>
/// The claims of a login JWT that the sliding refresh needs (<c>auth-token-refresh.ts</c>):
/// <c>exp</c> and <c>iat</c>. Decoded without verifying: the app only decides when to ask the
/// server for a fresh token, the server decides whether the token is good.
/// </summary>
public readonly record struct LoginTokenClaims(DateTimeOffset? ExpiresAt, DateTimeOffset? IssuedAt)
{
    /// <summary>Refresh once a quarter of the lifetime has passed…</summary>
    public const double RefreshAfterLifetimeRatio = 0.25;
    /// <summary>…or 12 hours, whichever comes first.</summary>
    public static readonly TimeSpan RefreshAfterAge = TimeSpan.FromHours(12);

    public static LoginTokenClaims? Decode(string? token)
    {
        var parts = (token ?? "").Split('.');
        if (parts.Length != 3) return null;
        try
        {
            var payload = parts[1].Replace('-', '+').Replace('_', '/');
            payload += new string('=', (4 - payload.Length % 4) % 4);
            using var document = JsonDocument.Parse(Encoding.UTF8.GetString(Convert.FromBase64String(payload)));
            if (document.RootElement.ValueKind != JsonValueKind.Object) return null;
            return new LoginTokenClaims(Seconds(document.RootElement, "exp"), Seconds(document.RootElement, "iat"));
        }
        catch (Exception e) when (e is FormatException or JsonException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>
    /// True when a still-valid token should be exchanged for a fresher one. API keys (<c>sk-</c>),
    /// tokens without <c>exp</c> and expired tokens are left alone (an expired one goes the 401 way).
    /// </summary>
    public static bool ShouldRefresh(string? token, DateTimeOffset now)
    {
        if (string.IsNullOrEmpty(token) || token.StartsWith("sk-", StringComparison.Ordinal)) return false;
        if (Decode(token) is not { ExpiresAt: { } exp } claims) return false;
        if (exp <= now) return false;
        if (claims.IssuedAt is not { } iat) return true;
        var lifetime = exp - iat;
        if (lifetime <= TimeSpan.Zero) lifetime = TimeSpan.FromMilliseconds(1);
        var age = now - iat;
        return age >= lifetime * RefreshAfterLifetimeRatio || age >= RefreshAfterAge;
    }

    private static DateTimeOffset? Seconds(JsonElement root, string name) =>
        root.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out var s)
            ? DateTimeOffset.FromUnixTimeMilliseconds((long)(s * 1000)) : null;

    public override string ToString() => $"LoginTokenClaims(exp: {ExpiresAt:O}, iat: {IssuedAt:O})";
}
