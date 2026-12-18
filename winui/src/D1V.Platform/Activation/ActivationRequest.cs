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
    /// a d1v:// link can come from any web page, so the user confirms. Links never carry a prompt
    /// (<c>prompt=</c> is ignored): a page could otherwise word the first instruction for the agent.
    /// <see cref="Prompt"/> is only set for text the user shared to D1V themselves.
    /// </summary>
    public sealed record NewSession(string? Folder = null, string? Prompt = null) : ActivationRequest;

    public sealed record OpenSettings(string? Page = null) : ActivationRequest;

    public sealed record BackgroundTasks : ActivationRequest;

    /// <summary>A toast was clicked, or one of its buttons.</summary>
    public sealed record Notification(NotificationAction Action) : ActivationRequest;

    /// <summary>Text or files shared to D1V (share target), to start a new session with.</summary>
    public sealed record Share(string? Text, IReadOnlyList<string> Files) : ActivationRequest;

    /// <summary>
    /// The <c>d1vai://login?…</c> callback of a web sign-in (the backend's OAuth bridge opens it).
    /// The account finishes it only when a sign-in started in this app is waiting for it. The URL
    /// carries a one-time exchange code: <see cref="ToString"/> never shows it.
    /// </summary>
    public sealed record SignInCallback(Uri Url) : ActivationRequest
    {
        public override string ToString() => "SignInCallback(d1vai://login)";
    }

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

    /// <summary>
    /// The process was started for a link (<c>--uri</c> or a lone <c>d1v:</c>/<c>d1vai:</c> argument):
    /// every other argument was ignored, and development switches such as <c>--pane</c> must be too.
    /// </summary>
    public bool FromLink { get; init; }

    /// <summary><c>D1V_TEST_MODE=1</c> in the environment: <c>--screenshot</c>, <c>--keep-open</c> and <c>--data-root</c> are accepted.</summary>
    public bool TestMode { get; init; }

    /// <summary>False for screenshot runs and isolated instances: they leave the system as they found it.</summary>
    public bool TouchesSystem => ScreenshotPath is null && !Isolated;
}

/// <summary>
/// The explicit test mode: <c>D1V_TEST_MODE=1</c> in the process environment. Scripts and the
/// end-to-end run set it; a link or any other activation cannot (they only reach the command line,
/// and a link's command line is reduced to the link alone).
/// </summary>
public static class TestMode
{
    public const string Variable = "D1V_TEST_MODE";

    public static bool IsOn(Func<string, string?>? environment = null) =>
        (environment ?? Environment.GetEnvironmentVariable)(Variable) is "1" or "true";
}

/// <summary>Parses command lines and d1v:// URIs into <see cref="ActivationRequest"/>s. Pure, so it is unit-tested.</summary>
public static partial class ActivationParser
{
    public const string Scheme = "d1v";
    /// <summary>The web sign-in callback scheme (the same as the Mac app's), registered by D1V.Platform.Auth.LoginProtocolRegistration.</summary>
    public const string SignInScheme = D1V.Core.Account.OAuthCallback.Scheme;

    /// <summary>
    /// Session ids as the daemon makes them (<c>ses_…</c>): a letter or digit first, then letters,
    /// digits, <c>_ . -</c>. No spaces, quotes, colons or a leading dash, so an id can never read as
    /// a switch or a link on a command line.
    /// </summary>
    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$")]
    private static partial Regex SessionIdPattern();

    public static bool IsValidSessionId(string? id) => id is not null && SessionIdPattern().IsMatch(id);

    /// <summary>The switch the unpackaged <c>d1v://</c> and <c>d1vai://</c> registrations put before the link.</summary>
    public const string UriSwitch = "--uri";

    /// <summary>
    /// The arguments that open a session (jump list): <c>--session "&lt;id&gt;"</c>. Throws for an id that
    /// does not match the strict pattern, so nothing else can ride along.
    /// </summary>
    public static string SessionArguments(string sessionId) =>
        IsValidSessionId(sessionId) ? $"--session \"{sessionId}\"" : throw new ArgumentException("not a session id", nameof(sessionId));

    /// <summary>
    /// The whole command line of this process (<see cref="Environment.CommandLine"/>, program name
    /// included) with its argv split by the runtime. A link activation (<c>--uri</c>, or any argument
    /// that is a <c>d1v:</c>/<c>d1vai:</c> link) is read from the raw text, not from argv, and every
    /// other argument is dropped: quotes in a link cannot split it into extra switches.
    /// </summary>
    public static (ActivationRequest Request, LaunchOptions Options) ParseProcessCommandLine(string rawCommandLine, IReadOnlyList<string> args, bool testMode)
    {
        if (LinkFromRawCommandLine(rawCommandLine, skipProgram: true) is { } link) return ParseLink(link);
        return ParseCommandLine(args, testMode);
    }

    /// <summary>
    /// The arguments of a redirected launch (another D1V process's command line, as one string; it
    /// may start with the program path). The same link rule; never test mode.
    /// </summary>
    public static ActivationRequest ParseRedirectedArguments(string arguments, IReadOnlyList<string> args)
    {
        var skipProgram = args.Count > 0 && args[0].EndsWith(".exe", StringComparison.OrdinalIgnoreCase);
        if (LinkFromRawCommandLine(arguments, skipProgram) is { } link) return ParseLink(link).Request;
        return ParseCommandLine(skipProgram ? args.Skip(1).ToList() : args, testMode: false).Request;
    }

    /// <summary>
    /// The link in a raw command line, or null when it is not a link activation: everything after
    /// <c>--uri</c> (one pair of enclosing quotes removed), else the first argument that starts with
    /// <c>d1v:</c> or <c>d1vai:</c>, re-joined with everything after it.
    /// </summary>
    public static string? LinkFromRawCommandLine(string raw, bool skipProgram)
    {
        var text = raw.TrimStart();
        if (skipProgram) text = SkipFirstToken(text);
        var index = FindToken(text, UriSwitch);
        if (index >= 0) return Unquote(text[(index + UriSwitch.Length)..].Trim());
        // A lone link (older registrations, a link typed after the exe): from the first link argument to the end.
        for (var i = 0; i < text.Length; i++)
        {
            if (i > 0 && !char.IsWhiteSpace(text[i - 1])) continue;
            var rest = text[i..].TrimStart('"');
            if (rest.StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase) || rest.StartsWith(SignInScheme + ":", StringComparison.OrdinalIgnoreCase))
                return Unquote(text[i..].Trim());
        }
        return null;
    }

    /// <summary>A link activation: only the link counts. A link that does not parse is <see cref="ActivationRequest.Invalid"/>.</summary>
    private static (ActivationRequest Request, LaunchOptions Options) ParseLink(string link)
    {
        var options = new LaunchOptions { FromLink = true };
        if (link.Length > 8_192 || !Uri.TryCreate(link, UriKind.Absolute, out var uri)) return (new ActivationRequest.Invalid("bad link"), options);
        return (ParseUri(uri), options);
    }

    private static string SkipFirstToken(string text)
    {
        if (text.StartsWith('"'))
        {
            var end = text.IndexOf('"', 1);
            return end < 0 ? "" : text[(end + 1)..];
        }
        var space = text.IndexOfAny([' ', '\t']);
        return space < 0 ? "" : text[space..];
    }

    /// <summary>Index of <paramref name="token"/> standing alone (whitespace or the ends around it), or -1.</summary>
    private static int FindToken(string text, string token)
    {
        for (var at = text.IndexOf(token, StringComparison.OrdinalIgnoreCase); at >= 0; at = text.IndexOf(token, at + 1, StringComparison.OrdinalIgnoreCase))
        {
            var before = at == 0 || char.IsWhiteSpace(text[at - 1]);
            var end = at + token.Length;
            var after = end == text.Length || char.IsWhiteSpace(text[end]);
            if (before && after) return at;
        }
        return -1;
    }

    private static string Unquote(string text) =>
        text.Length >= 2 && text[0] == '"' && text[^1] == '"' ? text[1..^1] : text.TrimStart('"');

    /// <summary>
    /// The command line (without the program name). Recognised:
    /// <c>--session &lt;id&gt; [--new-window]</c>, <c>--new-session [--folder &lt;path&gt;]</c>,
    /// <c>--open-folder &lt;path&gt;</c> (Explorer verb), <c>--settings [page]</c>, <c>--background-tasks</c>,
    /// <c>--background</c> (startup task), <c>--uri &lt;link&gt;</c> or a lone <c>d1v://…</c> link (then
    /// every other argument is ignored), plus the launch options <c>--demo</c>, <c>--theme light|dark</c>,
    /// <c>--lang &lt;tag&gt;</c>, <c>--isolated</c>, and in test mode only <c>--screenshot &lt;png&gt;</c>,
    /// <c>--keep-open</c> and <c>--data-root &lt;local dir&gt;</c>.
    /// </summary>
    public static (ActivationRequest Request, LaunchOptions Options) ParseCommandLine(IReadOnlyList<string> args, bool testMode = false)
    {
        // A link wins over everything: no switch can come with it.
        if (LinkFromRawCommandLine(JoinForLinkSearch(args), skipProgram: false) is { } link) return ParseLink(link);

        var options = new LaunchOptions { TestMode = testMode };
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
                case "--screenshot":
                    var shot = Next();
                    if (testMode && shot is not null && IsLocalDrivePath(shot)) options = options with { ScreenshotPath = shot };
                    break;
                case "--keep-open": if (testMode) options = options with { ExitAfterScreenshot = false }; break;
                case "--isolated": options = options with { Isolated = true }; break;
                case "--theme": options = options with { Theme = Next() }; break;
                case "--lang": options = options with { Language = Next() }; break;
                case "--data-root":
                    var root = Next();
                    if (testMode && root is not null && IsLocalDrivePath(root)) options = options with { DataRoot = NormalizeFolder(root) };
                    break;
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

    /// <summary>argv joined back (quoted where needed) so a link argument is found the same way as in the raw text.</summary>
    private static string JoinForLinkSearch(IReadOnlyList<string> args)
    {
        var index = -1;
        for (var i = 0; i < args.Count; i++)
        {
            var arg = args[i].Trim().TrimStart('"');
            if (args[i].Equals(UriSwitch, StringComparison.OrdinalIgnoreCase) || arg.StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase)
                || arg.StartsWith(SignInScheme + ":", StringComparison.OrdinalIgnoreCase))
            {
                index = i;
                break;
            }
        }
        if (index < 0) return "";
        // --uri takes the rest as one link; a bare link argument is the link (what followed it is dropped).
        if (args[index].Equals(UriSwitch, StringComparison.OrdinalIgnoreCase))
            return UriSwitch + " " + string.Join(' ', args.Skip(index + 1));
        return args[index].Trim();
    }

    /// <summary>An absolute path on a local drive (<c>C:\…</c>): no UNC, no device paths (<c>\\?\</c>, <c>\\.\</c>), no streams.</summary>
    public static bool IsLocalDrivePath(string path) => NormalizeFolder(path) is not null;

    /// <summary>
    /// <c>d1v://session/&lt;id&gt;</c>, <c>d1v://open?session=&lt;id&gt;[&amp;window=new]</c>,
    /// <c>d1v://new[?folder=&lt;path&gt;]</c> (a <c>prompt=</c> is ignored), <c>d1v://settings[/page]</c>, <c>d1v://tasks</c>.
    /// </summary>
    public static ActivationRequest ParseUri(Uri uri)
    {
        if (uri.Scheme.Equals(SignInScheme, StringComparison.OrdinalIgnoreCase))
            return D1V.Core.Account.OAuthCallback.IsLoginCallback(uri) ? new ActivationRequest.SignInCallback(uri) : new ActivationRequest.Invalid("unknown sign-in link");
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
                // No prompt from links (a page must not write the agent's first instruction); the folder is
                // only shown, checked by the user and confirmed before anything reads it.
                if (query.GetValueOrDefault("folder") is not { } folder) return new ActivationRequest.NewSession();
                return NormalizeFolder(folder) is { } f ? new ActivationRequest.NewSession(f) : new ActivationRequest.Invalid("bad folder");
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
        if (text.IndexOfAny(['\0', '<', '>', '|', '"', '*', '?']) >= 0 || text.Any(char.IsControl)) return null;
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
