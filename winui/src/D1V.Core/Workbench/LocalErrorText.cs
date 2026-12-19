using System.Text.RegularExpressions;
using D1V.Core.Localization;

namespace D1V.Core.Workbench;

/// <summary>What kind of failure an error the daemon logged in a transcript describes.</summary>
public enum LocalErrorCategory
{
    /// <summary>The model server's port answered with a refusal (nothing listens there).</summary>
    ConnectionRefused,
    /// <summary>No network path to the server: no route, network down, or its name did not resolve.</summary>
    HostUnreachable,
    /// <summary>The server did not answer, or stopped answering, in time.</summary>
    Timeout,
    /// <summary>Anything else (the model's own error, a rate limit…): shown as the daemon wrote it.</summary>
    Other,
}

/// <summary>
/// Turns the raw text of a transcript error (the HTTP client's English, followed on Windows by the
/// system's message in the system's language and an "os error" number) into one concise line in
/// the app's language, keeping the raw text for a "Details" expander. Only connection failures are
/// rewritten; other errors read best as the daemon wrote them.
/// </summary>
public static class LocalErrorText
{
    // Winsock codes as the HTTP client reports them ("(os error 10061)"), and the Unix ones.
    private static readonly Dictionary<int, LocalErrorCategory> OsErrors = new()
    {
        [10061] = LocalErrorCategory.ConnectionRefused, // WSAECONNREFUSED
        [111] = LocalErrorCategory.ConnectionRefused,   // ECONNREFUSED (Linux)
        [61] = LocalErrorCategory.ConnectionRefused,    // ECONNREFUSED (macOS)
        [10060] = LocalErrorCategory.Timeout,           // WSAETIMEDOUT
        [110] = LocalErrorCategory.Timeout,             // ETIMEDOUT (Linux)
        [60] = LocalErrorCategory.Timeout,              // ETIMEDOUT (macOS)
        [10065] = LocalErrorCategory.HostUnreachable,   // WSAEHOSTUNREACH
        [10051] = LocalErrorCategory.HostUnreachable,   // WSAENETUNREACH
        [10050] = LocalErrorCategory.HostUnreachable,   // WSAENETDOWN
        [11001] = LocalErrorCategory.HostUnreachable,   // WSAHOST_NOT_FOUND
        [11002] = LocalErrorCategory.HostUnreachable,   // WSATRY_AGAIN
        [11004] = LocalErrorCategory.HostUnreachable,   // WSANO_DATA
        [101] = LocalErrorCategory.HostUnreachable,     // ENETUNREACH (Linux)
        [113] = LocalErrorCategory.HostUnreachable,     // EHOSTUNREACH (Linux)
        [51] = LocalErrorCategory.HostUnreachable,      // ENETUNREACH (macOS)
        [65] = LocalErrorCategory.HostUnreachable,      // EHOSTUNREACH (macOS)
    };

    private static readonly Regex OsError = new(@"os error (\d+)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static readonly Regex Refused = new(@"connection refused|actively refused|ECONNREFUSED", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // The patterns of d1v-agent's transport::UNREACHABLE (OC's UNREACHABLE_CODES).
    private static readonly Regex Unreachable = new(
        @"dns error|failed to lookup address|nodename nor servname provided|name or service not known|temporary failure in name resolution|" +
        @"network is unreachable|no route to host|host is unreachable|network is down|no such host is known|\b(?:ENOTFOUND|EAI_AGAIN|ENETUNREACH|EHOSTUNREACH|ENETDOWN)\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static readonly Regex Timeout = new(
        @"timed out|timeout|operation timed out|deadline has elapsed|returned 408\b|ETIMEDOUT|stream went quiet|idle timeout",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>The category of <paramref name="raw"/>: the OS error number first, then the client's English wording.</summary>
    public static LocalErrorCategory Classify(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return LocalErrorCategory.Other;
        foreach (Match match in OsError.Matches(raw))
            if (int.TryParse(match.Groups[1].Value, out var code) && OsErrors.TryGetValue(code, out var byCode))
                return byCode;
        if (Refused.IsMatch(raw)) return LocalErrorCategory.ConnectionRefused;
        if (Unreachable.IsMatch(raw)) return LocalErrorCategory.HostUnreachable;
        if (Timeout.IsMatch(raw)) return LocalErrorCategory.Timeout;
        return LocalErrorCategory.Other;
    }

    /// <summary>The line shown for a category, in the app's language; null for <see cref="LocalErrorCategory.Other"/>.</summary>
    public static string? Summary(LocalErrorCategory category) => category switch
    {
        LocalErrorCategory.ConnectionRefused => L.T("Could not connect to the model server: the connection was refused. Is the server running?"),
        LocalErrorCategory.HostUnreachable => L.T("Could not reach the model server: no network path to it, or its name could not be resolved. Check the network and the address."),
        LocalErrorCategory.Timeout => L.T("The model server did not answer in time."),
        _ => null,
    };

    /// <summary>
    /// The text of an error row and the detail behind "Details": a concise localized line with the raw
    /// text as detail for connection failures; the raw text itself, without detail, otherwise.
    /// </summary>
    public static (string Text, string? Detail) Describe(string? raw)
    {
        var text = (raw ?? "").Trim();
        return Summary(Classify(text)) is { } summary ? (summary, text) : (text, null);
    }
}
