using System.Diagnostics;
using D1V.Core.Transport;

namespace D1V.Platform.Daemon;

public interface IDaemonLocator
{
    /// <summary>The daemon to start, or null when none is installed.</summary>
    DaemonCommand? Locate();
}

/// <summary>What a binary's version resource says about it (null fields: no resource, or no such field).</summary>
public sealed record BinaryVersionInfo(string? OriginalFilename, string? InternalName, string? ProductName)
{
    public static BinaryVersionInfo? Read(string path)
    {
        try
        {
            var info = FileVersionInfo.GetVersionInfo(path);
            return new BinaryVersionInfo(Blank(info.OriginalFilename), Blank(info.InternalName), Blank(info.ProductName));
        }
        catch (Exception e) when (e is FileNotFoundException or IOException or UnauthorizedAccessException) { return null; }
    }

    private static string? Blank(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();
}

/// <summary>
/// Only the <c>d1vd.exe</c> shipped with the app: next to <c>D1V.exe</c> (or in its <c>daemon\</c>
/// folder). Never a PATH lookup and never the <c>d1v</c> CLI (<c>d1v daemon run</c>): a <c>d1v.exe</c>
/// found on PATH may be anything, including this app's own MSIX alias, which would start the GUI as
/// the daemon. The file must be named <c>d1vd.exe</c>, and a version resource, when it has one, must
/// name it <c>d1vd</c> (so a renamed <c>D1V.exe</c> or another program is refused). In test mode
/// (<c>D1V_TEST_MODE=1</c>, never set by an activation) <c>%D1V_DAEMON_BIN%</c> may point at a
/// <c>d1vd.exe</c> elsewhere, for the end-to-end run.
/// </summary>
public sealed class DaemonLocator : IDaemonLocator
{
    public const string DaemonFile = "d1vd.exe";
    public const string OverrideVariable = "D1V_DAEMON_BIN";

    private readonly string _appDirectory;
    private readonly Func<string, bool> _fileExists;
    private readonly Func<string, string?> _environment;
    private readonly Func<string, BinaryVersionInfo?> _versionInfo;

    public DaemonLocator(string? appDirectory = null, Func<string, bool>? fileExists = null, Func<string, string?>? environment = null,
        Func<string, BinaryVersionInfo?>? versionInfo = null)
    {
        _appDirectory = appDirectory ?? AppContext.BaseDirectory;
        _fileExists = fileExists ?? File.Exists;
        _environment = environment ?? Environment.GetEnvironmentVariable;
        _versionInfo = versionInfo ?? BinaryVersionInfo.Read;
    }

    public DaemonCommand? Locate()
    {
        foreach (var bundled in new[] { Path.Combine(_appDirectory, DaemonFile), Path.Combine(_appDirectory, "daemon", DaemonFile) })
            if (_fileExists(bundled) && IsDaemonBinary(bundled)) return new(bundled, []);

        if (Activation.TestMode.IsOn(_environment) && _environment(OverrideVariable) is { Length: > 0 } custom)
        {
            var path = custom.Trim().Trim('"');
            if (Activation.ActivationParser.IsLocalDrivePath(path) && _fileExists(path) && IsDaemonBinary(path)) return new(path, []);
        }
        return null;
    }

    /// <summary>Named <c>d1vd.exe</c>, and not something else's version resource (a renamed <c>D1V.exe</c>, a shell).</summary>
    public bool IsDaemonBinary(string path) => IsDaemonBinary(path, _versionInfo(path));

    public static bool IsDaemonBinary(string path, BinaryVersionInfo? version)
    {
        var name = path.Replace('/', '\\');
        name = name[(name.LastIndexOf('\\') + 1)..];
        if (!name.Equals(DaemonFile, StringComparison.OrdinalIgnoreCase)) return false;
        // d1vd built by cargo has no version resource yet; one that has a resource must be d1vd's.
        if (version is null) return true;
        static bool IsD1vd(string? text) => text is null
            || text.Equals("d1vd", StringComparison.OrdinalIgnoreCase) || text.Equals(DaemonFile, StringComparison.OrdinalIgnoreCase);
        return IsD1vd(version.OriginalFilename) && IsD1vd(version.InternalName);
    }
}

/// <summary>
/// The endpoint rule, owned by the daemon: first <c>D1V_DAEMON_ENDPOINT</c>, then what the daemon
/// binary prints for <see cref="DaemonOptions.EndpointQueryArguments"/> (cached per binary and root),
/// then D1V.Core's computed rule (endpoint file, then <c>\\.\pipe\d1vd-&lt;key&gt;</c>) for the same root.
/// </summary>
public sealed class DaemonEndpointResolver : IDaemonEndpointResolver
{
    private readonly DaemonOptions _options;
    private readonly IDaemonLocator _locator;
    private readonly Func<DaemonCommand, IReadOnlyList<string>, IReadOnlyDictionary<string, string>, TimeSpan, string?> _query;
    private readonly Func<string, string?> _environment;
    private readonly Dictionary<string, DaemonEndpoint?> _cache = new();

    public DaemonEndpointResolver(DaemonOptions options, IDaemonLocator locator,
        Func<DaemonCommand, IReadOnlyList<string>, IReadOnlyDictionary<string, string>, TimeSpan, string?>? query = null,
        Func<string, string?>? environment = null)
    {
        _options = options;
        _locator = locator;
        _query = query ?? RunAndReadFirstLine;
        _environment = environment ?? Environment.GetEnvironmentVariable;
    }

    public ValueTask<DaemonEndpoint?> ResolveAsync(CancellationToken cancellationToken = default) => ValueTask.FromResult(Resolve());

    public DaemonEndpoint? Resolve()
    {
        if (_environment(DefaultDaemonEndpointResolver.OverrideVariable) is { Length: > 0 } explicitEndpoint)
            return DaemonEndpoint.Parse(explicitEndpoint);
        if (_options.EndpointQueryArguments is { Count: > 0 } args && _locator.Locate() is { IsCli: false } command)
        {
            var key = command.Executable + "|" + _options.DataRoot;
            lock (_cache)
            {
                if (!_cache.TryGetValue(key, out var cached))
                {
                    cached = null;
                    var env = new Dictionary<string, string> { [DefaultDaemonEndpointResolver.RootVariable] = _options.DataRoot };
                    if (_query(command, args, env, TimeSpan.FromSeconds(3)) is { } line && line.Trim().Length > 0)
                    {
                        try { cached = DaemonEndpoint.Parse(line); } catch (FormatException) { }
                    }
                    _cache[key] = cached;
                }
                if (cached is not null) return cached;
            }
        }
        // The same root the daemon is started with.
        var computed = new DefaultDaemonEndpointResolver(
            name => name == DefaultDaemonEndpointResolver.RootVariable ? _options.DataRoot
                : name == DefaultDaemonEndpointResolver.OverrideVariable ? null : _environment(name));
        return computed.Resolve();
    }

    /// <summary>Runs the binary hidden and returns the first line it prints, or null (old daemon, error, timeout).</summary>
    public static string? RunAndReadFirstLine(DaemonCommand command, IReadOnlyList<string> arguments, IReadOnlyDictionary<string, string> environment, TimeSpan timeout)
    {
        try
        {
            var info = new ProcessStartInfo(command.Executable)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            foreach (var argument in command.Arguments.Concat(arguments)) info.ArgumentList.Add(argument);
            foreach (var (key, value) in environment) info.Environment[key] = value;
            using var process = Process.Start(info);
            if (process is null) return null;
            var line = process.StandardOutput.ReadLineAsync().WaitAsync(timeout).GetAwaiter().GetResult();
            if (!process.WaitForExit((int)timeout.TotalMilliseconds)) { try { process.Kill(); } catch (InvalidOperationException) { } return null; }
            return process.ExitCode == 0 ? line : null;
        }
        catch (Exception) { return null; }
    }
}
