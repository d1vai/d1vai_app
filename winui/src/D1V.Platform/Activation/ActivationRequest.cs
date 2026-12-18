using System.Text.RegularExpressions;

namespace D1V.Platform.Activation;

/// <summary>What an activation asks the app to do, whatever started it (command line, d1v:// link, jump list, toast, Explorer verb, share).</summary>
public abstract record ActivationRequest
{
    /// <summary>Plain launch: show the main window.</summary>
    public sealed record Launch : ActivationRequest;

    /// <summary>Started at sign-in by the startup task: stay in the tray if it is on, else start minimised.</summary>
    public sealed record Background : ActivationRequest;

    /// <summary>Show a session, optionally in its own window.</summary>
    public sealed record OpenSession(string SessionId, bool NewWindow = false) : ActivationRequest;

    /// <summary>
    /// Open the New Session page, with a folder filled in when given. Never starts a session by itself:
    /// a d1v:// link can come from any web page, so the user confirms.
    /// </summary>
    public sealed record NewSession(string? Folder = null, string? Prompt = null) : ActivationRequest;

    public sealed record OpenSettings(string? Page = null) : ActivationRequest;

    public sealed record BackgroundTasks : ActivationRequest;

    /// <summary>A toast was clicked, or one of its buttons.</summary>
    public sealed record Notification(NotificationAction Action) : ActivationRequest;

    /// <summary>Text or files shared to D1V (share target), to start a new session with.</summary>
    public sealed record Share(string? Text, IReadOnlyList<string> Files) : ActivationRequest;

    /// <summary>A request that was malformed; carries why, for logging. Treated as <see cref="Launch"/>.</summary>
    public sealed record Invalid(string Reason) : ActivationRequest;
}

/// <summary>Options that only change how this process runs (not what it shows).</summary>
public sealed record LaunchOptions
{
    public bool Demo { get; init; }
    public string? ScreenshotPath { get; init; }
    public string? Theme { get; init; }
    public string? Language { get; init; }
    public string? DataRoot { get; init; }
    /// <summary>Quit after the screenshot (scripts).</summary>
    public bool ExitAfterScreenshot { get; init; } = true;
    /// <summary>
    /// <c>--isolated</c>: a separate instance (tests, scripts) that neither takes over the running app's
    /// activations nor touches Windows integration (d1v:// registration, jump list, tray, startup, Explorer verb).
    /// </summary>
    public bool Isolated { get; init; }

    /// <summary>False for screenshot runs and isolated instances: they leave the system as they found it.</summary>
    public bool TouchesSystem => ScreenshotPath is null && !Isolated;
}

/// <summary>Parses command lines and d1v:// URIs into <see cref="ActivationRequest"/>s. Pure, so it is unit-tested.</summary>
public static partial class ActivationParser
{
    public const string Scheme = "d1v";

    [GeneratedRegex("^[A-Za-z0-9_.:-]{1,128}$")]
    private static partial Regex SessionIdPattern();

    public static bool IsValidSessionId(string? id) => id is not null && SessionIdPattern().IsMatch(id);

    /// <summary>
    /// The command line (without the program name). Recognised:
    /// <c>--session &lt;id&gt; [--new-window]</c>, <c>--new-session [--folder &lt;path&gt;]</c>,
    /// <c>--open-folder &lt;path&gt;</c> (Explorer verb), <c>--settings [page]</c>, <c>--background-tasks</c>,
    /// <c>--background</c> (startup task), a lone <c>d1v://…</c> URI, plus the launch options
    /// <c>--demo</c>, <c>--screenshot &lt;png&gt;</c>, <c>--theme light|dark</c>, <c>--lang &lt;tag&gt;</c>, <c>--data-root &lt;dir&gt;</c>, <c>--isolated</c>.
    /// </summary>
    public static (ActivationRequest Request, LaunchOptions Options) ParseCommandLine(IReadOnlyList<string> args)
    {
        var options = new LaunchOptions();
        ActivationRequest request = new ActivationRequest.Launch();
        string? folder = null;
        bool newSession = false, newWindow = false;
        string? session = null;

        for (var i = 0; i < args.Count; i++)
        {
            var arg = args[i];
            string? Next() => i + 1 < args.Count ? args[++i] : null;
            switch (arg.ToLowerInvariant())
            {
                case "--demo": options = options with { Demo = true }; break;
                case "--screenshot": options = options with { ScreenshotPath = Next() }; break;
                case "--keep-open": options = options with { ExitAfterScreenshot = false }; break;
                case "--isolated": options = options with { Isolated = true }; break;
                case "--theme": options = options with { Theme = Next() }; break;
                case "--lang": options = options with { Language = Next() }; break;
                case "--data-root": options = options with { DataRoot = Next() }; break;
                case "--background": request = new ActivationRequest.Background(); break;
                case "--session": session = Next(); break;
                case "--new-window": newWindow = true; break;
                case "--new-session": newSession = true; break;
                case "--folder": folder = Next(); break;
                case "--open-folder": folder = Next(); newSession = true; break;
                case "--background-tasks": request = new ActivationRequest.BackgroundTasks(); break;
                case "--settings":
                    var page = i + 1 < args.Count && !args[i + 1].StartsWith("--", StringComparison.Ordinal) ? Next() : null;
                    request = new ActivationRequest.OpenSettings(page);
                    break;
                // Toast activations of an unpackaged app arrive as "----AppNotificationActivated:" plus arguments.
                default:
                    if (arg.StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase) && Uri.TryCreate(arg, UriKind.Absolute, out var uri))
                        request = ParseUri(uri);
                    break;
            }
        }

        if (session is not null)
            request = IsValidSessionId(session) ? new ActivationRequest.OpenSession(session, newWindow) : new ActivationRequest.Invalid("bad session id");
        else if (newSession)
            request = folder is null ? new ActivationRequest.NewSession() :
                NormalizeFolder(folder) is { } f ? new ActivationRequest.NewSession(f) : new ActivationRequest.Invalid("bad folder");
        return (request, options);
    }

    /// <summary>
    /// <c>d1v://session/&lt;id&gt;</c>, <c>d1v://open?session=&lt;id&gt;[&amp;window=new]</c>,
    /// <c>d1v://new[?folder=&lt;path&gt;][&amp;prompt=…]</c>, <c>d1v://settings[/page]</c>, <c>d1v://tasks</c>.
    /// </summary>
    public static ActivationRequest ParseUri(Uri uri)
    {
        if (!uri.Scheme.Equals(Scheme, StringComparison.OrdinalIgnoreCase)) return new ActivationRequest.Invalid("not a d1v link");
        var host = uri.Host.ToLowerInvariant();
        var segments = uri.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Uri.UnescapeDataString).ToArray();
        var query = ParseQuery(uri.Query);
        switch (host)
        {
            case "session":
            case "open":
            {
                var id = segments.FirstOrDefault() ?? query.GetValueOrDefault("session") ?? query.GetValueOrDefault("id");
                if (!IsValidSessionId(id)) return new ActivationRequest.Invalid("bad session id");
                var newWindow = string.Equals(query.GetValueOrDefault("window"), "new", StringComparison.OrdinalIgnoreCase);
                return new ActivationRequest.OpenSession(id!, newWindow);
            }
            case "new":
            {
                var prompt = query.GetValueOrDefault("prompt");
                if (prompt is { Length: > 4000 }) prompt = prompt[..4000];
                if (query.GetValueOrDefault("folder") is not { } folder) return new ActivationRequest.NewSession(null, prompt);
                return NormalizeFolder(folder) is { } f ? new ActivationRequest.NewSession(f, prompt) : new ActivationRequest.Invalid("bad folder");
            }
            case "settings":
                return new ActivationRequest.OpenSettings(segments.FirstOrDefault());
            case "tasks":
                return new ActivationRequest.BackgroundTasks();
            case "":
                return new ActivationRequest.Launch();
            default:
                return new ActivationRequest.Invalid($"unknown link: {host}");
        }
    }

    /// <summary>
    /// A folder from outside: must be an absolute local path (drive letter), no device paths, no
    /// UNC (a link must not make the app reach a network share). Trailing separators are dropped.
    /// </summary>
    public static string? NormalizeFolder(string folder)
    {
        var text = folder.Trim().Trim('"');
        if (text.Length < 3 || text.Length > 32_000) return null;
        if (text.StartsWith(@"\\", StringComparison.Ordinal) || text.StartsWith("//", StringComparison.Ordinal)) return null;
        if (!(char.IsAsciiLetter(text[0]) && text[1] == ':' && (text[2] == '\\' || text[2] == '/'))) return null;
        if (text.IndexOfAny(['\0', '<', '>', '|', '"', '*', '?']) >= 0) return null;
        if (text.IndexOf(':', 2) >= 0) return null; // no alternate data streams
        text = text.Replace('/', '\\');
        var parts = new List<string>();
        foreach (var part in text[3..].Split('\\', StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == ".") continue;
            if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); continue; }
            parts.Add(part);
        }
        return char.ToUpperInvariant(text[0]) + @":\" + string.Join('\\', parts);
    }

    public static Dictionary<string, string> ParseQuery(string query)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var pair in query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = pair.IndexOf('=');
            var key = Uri.UnescapeDataString((eq < 0 ? pair : pair[..eq]).Replace('+', ' '));
            var value = eq < 0 ? "" : Uri.UnescapeDataString(pair[(eq + 1)..].Replace('+', ' '));
            result.TryAdd(key, value);
        }
        return result;
    }

    /// <summary>Builds the link that opens a session (used by the jump list and toasts).</summary>
    public static string SessionUri(string sessionId, bool newWindow = false) =>
        $"{Scheme}://session/{Uri.EscapeDataString(sessionId)}" + (newWindow ? "?window=new" : "");

    public static string NewSessionUri(string? folder = null) =>
        folder is null ? $"{Scheme}://new" : $"{Scheme}://new?folder={Uri.EscapeDataString(folder)}";
}
