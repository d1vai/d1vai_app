using System.Text.RegularExpressions;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// Removes secrets and personal details from text before it is written to a log, a crash report or
/// the "Copy diagnostics" text. Logs never contain prompts or file contents in the first place (the
/// app logs events, not data); this is the second line of defence for what slips into exception
/// messages: API keys, bearer tokens, passwords in URLs, query-string credentials, the user name in
/// paths and e-mail addresses.
/// </summary>
public static partial class Redactor
{
    public const string Mask = "[REDACTED]";

    // Well-known token shapes (prefix + body). Kept broad: a false positive costs a log line's detail.
    [GeneratedRegex(@"\b(?:sk-ant-[A-Za-z0-9_\-]{8,}|sk-(?:proj-|live-|test-)?[A-Za-z0-9_\-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_\-]{16,}|xox[abprs]-[A-Za-z0-9\-]{10,}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|AIza[0-9A-Za-z_\-]{30,}|hf_[A-Za-z0-9]{20,}|d1v_[A-Za-z0-9_\-]{16,}|rk_(?:live|test)_[A-Za-z0-9]{16,}|pk_(?:live|test)_[A-Za-z0-9]{16,})")]
    private static partial Regex KnownTokens();

    // JSON Web Tokens: three base64url parts, the first two starting with eyJ.
    [GeneratedRegex(@"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}")]
    private static partial Regex Jwt();

    // Authorization: Bearer xxx / Basic xxx / token xxx
    [GeneratedRegex(@"(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=\-]{8,}")]
    private static partial Regex AuthScheme();

    // key=value, key: value, "key": "value" for secret-sounding keys.
    [GeneratedRegex(@"(?i)(""?\b[\w\-]*(?:api[_\-]?key|apikey|secret|token|password|passwd|pwd|credential|private[_\-]?key|access[_\-]?key|auth(?:orization)?|session[_\-]?id|cookie)\b""?\s*[:=]\s*)(""[^""]*""|'[^']*'|[^\s,;&}\]]+)")]
    private static partial Regex KeyValue();

    // Credentials in URLs: scheme://user:password@host
    [GeneratedRegex(@"(?i)\b([a-z][a-z0-9+.\-]*://)[^/\s:@]+:[^/\s@]+@")]
    private static partial Regex UrlUserInfo();

    // Signed-URL query parameters (S3, Azure SAS, GCS) and similar.
    [GeneratedRegex(@"(?i)([?&](?:sig|signature|x-amz-signature|x-amz-credential|x-amz-security-token|x-goog-signature|se|sp|sv|code|access_token|id_token|refresh_token|key)=)[^&\s""']+")]
    private static partial Regex QueryCredential();

    // PEM blocks (private keys, certificates).
    [GeneratedRegex(@"-----BEGIN [A-Z ]+-----[\s\S]*?-----END [A-Z ]+-----")]
    private static partial Regex Pem();

    [GeneratedRegex(@"\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b")]
    private static partial Regex Email();

    // Long opaque strings (hex or base64 of 40+ characters) are likely keys or tokens.
    [GeneratedRegex(@"(?<![A-Za-z0-9+/_\-])[A-Za-z0-9+/_\-]{48,}={0,2}(?![A-Za-z0-9+/_\-])")]
    private static partial Regex LongOpaque();

    /// <summary>Redacts <paramref name="text"/>. <paramref name="userProfile"/> (default: this user's) becomes %USERPROFILE%.</summary>
    public static string Redact(string? text, string? userProfile = null, string? userName = null)
    {
        if (string.IsNullOrEmpty(text)) return text ?? "";
        var result = Pem().Replace(text, Mask);
        result = UrlUserInfo().Replace(result, m => m.Groups[1].Value + Mask + "@");
        result = QueryCredential().Replace(result, m => m.Groups[1].Value + Mask);
        result = Jwt().Replace(result, Mask);
        result = KnownTokens().Replace(result, Mask);
        result = AuthScheme().Replace(result, m => m.Groups[1].Value + " " + Mask);
        result = KeyValue().Replace(result, m => m.Groups[1].Value + Mask);
        result = Email().Replace(result, "[email]");
        result = LongOpaque().Replace(result, m => LooksLikePathOrName(m.Value) ? m.Value : Mask);

        userProfile ??= SafeEnvironment("USERPROFILE");
        if (!string.IsNullOrEmpty(userProfile) && userProfile.Length > 3)
            result = result.Replace(userProfile, "%USERPROFILE%", StringComparison.OrdinalIgnoreCase);
        userName ??= SafeEnvironment("USERNAME");
        if (!string.IsNullOrEmpty(userName) && userName.Length >= 3)
            result = Regex.Replace(result, @"(?i)(\\Users\\|/Users/|/home/)" + Regex.Escape(userName) + @"(?=[\\/]|\b)", "$1[user]");
        return result;
    }

    /// <summary>Stack frames and type names are long but harmless: keep dotted or path-like runs.</summary>
    private static bool LooksLikePathOrName(string value) => value.Contains('/') && value.Count(c => c == '/') >= 3;

    private static string? SafeEnvironment(string name)
    {
        try { return Environment.GetEnvironmentVariable(name); } catch (Exception) { return null; }
    }
}
