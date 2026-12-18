namespace D1V.Controls.Text;

/// <summary>
/// Which link targets from agent text may be opened. Only web and mail links open in the default
/// handler; <c>file:</c>, <c>javascript:</c>, custom protocol handlers and relative paths do not, so a
/// reply cannot launch an app or a local file by being clicked.
/// </summary>
public static class LinkSafety
{
    private static readonly string[] Allowed = ["http", "https", "mailto"];

    /// <summary>True when <paramref name="target"/> starts with <c>scheme:</c>.</summary>
    public static bool HasScheme(string target)
    {
        var colon = target.IndexOf(':');
        if (colon <= 0) return false;
        for (var i = 0; i < colon; i++)
        {
            var c = target[i];
            if (!(char.IsAsciiLetterOrDigit(c) || c is '+' or '-' or '.')) return false;
        }
        return char.IsAsciiLetter(target[0]);
    }

    /// <summary>The absolute URI to open for a link target, or null when it must not be opened.</summary>
    public static Uri? OpenableUri(string? target)
    {
        if (string.IsNullOrWhiteSpace(target)) return null;
        var trimmed = target.Trim();
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri)) return null;
        if (!Allowed.Contains(uri.Scheme.ToLowerInvariant())) return null;
        if (uri.Scheme is "http" or "https" && string.IsNullOrEmpty(uri.Host)) return null;
        return uri;
    }

    public static bool IsOpenable(string? target) => OpenableUri(target) is not null;
}
