using System.Security.Cryptography;
using System.Text;

namespace D1V.Core.Transport;

/// <summary>Where the daemon listens: a named pipe on a server (always "." for the local machine).</summary>
public sealed record DaemonEndpoint(string PipeName, string ServerName = ".")
{
    /// <summary>The full pipe path, e.g. <c>\\.\pipe\d1vd-0123…</c>.</summary>
    public string PipePath => $@"\\{ServerName}\pipe\{PipeName}";

    public override string ToString() => PipePath;

    /// <summary>
    /// True for a pipe on this machine. The daemon is always local: a pipe on another server would
    /// send the client's credentials over the network and talk to whoever runs that server.
    /// </summary>
    public bool IsLocal => ServerName == "." && PipeName.Length > 0 && PipeName.IndexOfAny(['\\', '/']) < 0;

    /// <summary>
    /// Reads <c>\\.\pipe\name</c> or a bare pipe name. A pipe on another server
    /// (<c>\\server\pipe\name</c>) is refused with a <see cref="FormatException"/>.
    /// </summary>
    public static DaemonEndpoint Parse(string text)
    {
        var trimmed = text.Trim();
        if (trimmed.StartsWith(@"\\", StringComparison.Ordinal))
        {
            var parts = trimmed[2..].Split('\\', 3);
            if (parts.Length == 3 && parts[1].Equals("pipe", StringComparison.OrdinalIgnoreCase) && parts[2].Length > 0)
            {
                var endpoint = new DaemonEndpoint(parts[2], parts[0]);
                return endpoint.IsLocal ? endpoint : throw new FormatException($"not a local pipe: {text}");
            }
            throw new FormatException($"not a pipe path: {text}");
        }
        var bare = new DaemonEndpoint(trimmed);
        return bare.IsLocal ? bare : throw new FormatException($"not a pipe name: {text}");
    }
}

/// <summary>
/// Finds the daemon's endpoint. Injectable so the app can use what <c>d1vd</c> reports, a test a
/// fixed pipe, and a later discovery mechanism its own rule.
/// </summary>
public interface IDaemonEndpointResolver
{
    /// <summary>The endpoint to connect to, or null when none is known (no daemon set up).</summary>
    ValueTask<DaemonEndpoint?> ResolveAsync(CancellationToken cancellationToken = default);
}

/// <summary>Always the same endpoint.</summary>
public sealed class FixedEndpointResolver(DaemonEndpoint endpoint) : IDaemonEndpointResolver
{
    public ValueTask<DaemonEndpoint?> ResolveAsync(CancellationToken cancellationToken = default) => ValueTask.FromResult<DaemonEndpoint?>(endpoint);
}

/// <summary>
/// The default rule, in order:
/// <list type="number">
/// <item><c>D1V_DAEMON_ENDPOINT</c> (a pipe path or name), for development and tests;</item>
/// <item>an endpoint file the daemon writes into its run directory (<see cref="EndpointFileName"/>;
/// the hook for an endpoint <c>d1vd</c> reports — the daemon does not write it yet);</item>
/// <item>the rule of d1v-core/src/paths.rs: <c>\\.\pipe\d1vd-&lt;key&gt;</c>, where key is the
/// first 16 bytes (hex) of SHA-256 of the daemon root, made absolute, <c>/</c> as <c>\</c>, without
/// a trailing <c>\</c> (except a drive root) and ASCII-lowercased. The root is
/// <c>D1V_LOCAL_HOME</c>, else <c>%LOCALAPPDATA%\ai.d1v\local</c>.</item>
/// </list>
/// </summary>
public sealed class DefaultDaemonEndpointResolver : IDaemonEndpointResolver
{
    public const string OverrideVariable = "D1V_DAEMON_ENDPOINT";
    public const string RootVariable = "D1V_LOCAL_HOME";
    public const string EndpointFileName = @"run\d1vd.endpoint";

    private readonly Func<string, string?> _environment;
    private readonly Func<string, string?> _readFile;

    public DefaultDaemonEndpointResolver(Func<string, string?>? environment = null, Func<string, string?>? readFile = null)
    {
        _environment = environment ?? Environment.GetEnvironmentVariable;
        _readFile = readFile ?? (path => File.Exists(path) ? File.ReadAllText(path) : null);
    }

    public ValueTask<DaemonEndpoint?> ResolveAsync(CancellationToken cancellationToken = default) => ValueTask.FromResult<DaemonEndpoint?>(Resolve());

    public DaemonEndpoint? Resolve()
    {
        if (_environment(OverrideVariable) is { Length: > 0 } explicitEndpoint) return DaemonEndpoint.Parse(explicitEndpoint);
        var root = DefaultRoot(_environment);
        if (root is null) return null;
        try
        {
            if (_readFile(Path.Combine(root, EndpointFileName.Replace('\\', Path.DirectorySeparatorChar))) is { } reported &&
                reported.Trim().Length > 0)
                return DaemonEndpoint.Parse(reported);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or FormatException)
        {
            // Fall back to the computed name.
        }
        return ForRoot(root);
    }

    /// <summary><c>D1V_LOCAL_HOME</c>, else <c>%LOCALAPPDATA%\ai.d1v\local</c> (then <c>%USERPROFILE%\AppData\Local</c>).</summary>
    public static string? DefaultRoot(Func<string, string?> environment)
    {
        if (environment(RootVariable) is { Length: > 0 } root) return root;
        var local = environment("LOCALAPPDATA") is { Length: > 0 } l ? l
            : environment("USERPROFILE") is { Length: > 0 } home ? home + @"\AppData\Local"
            : environment("HOME") is { Length: > 0 } h ? h + @"\AppData\Local" : null;
        return local is null ? null : local.TrimEnd('\\', '/') + @"\ai.d1v\local";
    }

    public static DaemonEndpoint ForRoot(string root) => new("d1vd-" + EndpointKey(root));

    /// <summary>SHA-256 of <see cref="EndpointKeyText"/>, first 16 bytes as lowercase hex.</summary>
    public static string EndpointKey(string root)
    {
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(EndpointKeyText(root)));
        return Convert.ToHexString(digest, 0, 16).ToLowerInvariant();
    }

    /// <summary>The root made absolute (Windows rules), <c>\</c>-separated, without a trailing <c>\</c> except <c>C:\</c>, ASCII-lowercased.</summary>
    public static string EndpointKeyText(string root)
    {
        var text = WindowsFullPath(root);
        while (text.EndsWith('\\') && !text.EndsWith(@":\", StringComparison.Ordinal) && text.Length > 1) text = text[..^1];
        var chars = text.ToCharArray();
        for (var i = 0; i < chars.Length; i++)
            if (chars[i] is >= 'A' and <= 'Z') chars[i] = (char)(chars[i] + 32);
        return new string(chars);
    }

    /// <summary>
    /// <c>GetFullPathNameW</c> for drive-absolute paths (<c>/</c> becomes <c>\</c>, <c>.</c> and
    /// <c>..</c> fold), done by hand so the rule is the same on every OS; other paths go through
    /// <see cref="Path.GetFullPath(string)"/> on Windows.
    /// </summary>
    public static string WindowsFullPath(string path)
    {
        var text = path.Replace('/', '\\');
        if (text.Length >= 3 && char.IsAsciiLetter(text[0]) && text[1] == ':' && text[2] == '\\')
        {
            var parts = new List<string>();
            foreach (var part in text[3..].Split('\\'))
            {
                if (part.Length == 0 || part == ".") continue;
                if (part == "..") { if (parts.Count > 0) parts.RemoveAt(parts.Count - 1); continue; }
                parts.Add(part);
            }
            var trailing = text.EndsWith('\\') && parts.Count > 0 ? @"\" : "";
            return text[..3] + string.Join('\\', parts) + trailing;
        }
        return OperatingSystem.IsWindows() ? Path.GetFullPath(text) : text;
    }
}
