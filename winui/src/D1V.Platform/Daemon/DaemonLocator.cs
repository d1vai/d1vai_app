using System.Diagnostics;
using D1V.Core.Transport;

namespace D1V.Platform.Daemon;

public interface IDaemonLocator
{
    /// <summary>The daemon to start, or null when none is installed.</summary>
    DaemonCommand? Locate();
}

/// <summary>
/// Same order as the Mac's LocalDaemonLauncher.command: the bundled <c>d1vd.exe</c> next to the app
/// (or in <c>daemon\</c>), then <c>%D1V_DAEMON_BIN%</c>, then a standalone <c>d1vd.exe</c> where the CLI
/// is installed, then <c>d1v daemon run</c> from the CLI.
/// </summary>
public sealed class DaemonLocator : IDaemonLocator
{
    public const string DaemonFile = "d1vd.exe";
    public const string CliFile = "d1v.exe";

    private readonly string _appDirectory;
    private readonly Func<string, bool> _fileExists;
    private readonly Func<string, string?> _environment;

    public DaemonLocator(string? appDirectory = null, Func<string, bool>? fileExists = null, Func<string, string?>? environment = null)
    {
        _appDirectory = appDirectory ?? AppContext.BaseDirectory;
        _fileExists = fileExists ?? File.Exists;
        _environment = environment ?? Environment.GetEnvironmentVariable;
    }

    public DaemonCommand? Locate()
    {
        foreach (var bundled in new[] { Path.Combine(_appDirectory, DaemonFile), Path.Combine(_appDirectory, "daemon", DaemonFile) })
            if (_fileExists(bundled)) return new(bundled, []);

        if (_environment("D1V_DAEMON_BIN") is { Length: > 0 } custom)
        {
            var expanded = Environment.ExpandEnvironmentVariables(custom.Trim('"'));
            if (_fileExists(expanded)) return new(expanded, []);
        }

        var cli = LocateCli();
        var home = _environment("USERPROFILE") ?? "";
        var local = _environment("LOCALAPPDATA") ?? Path.Combine(home, "AppData", "Local");
        var directories = new List<string>
        {
            Path.Combine(home, ".d1v", "bin"),
            Path.Combine(local, "Programs", "d1v"),
            Path.Combine(home, ".cargo", "bin"),
        };
        if (cli is not null) directories.Insert(0, Path.GetDirectoryName(cli)!);
        foreach (var directory in directories)
        {
            var daemon = Path.Combine(directory, DaemonFile);
            if (_fileExists(daemon)) return new(daemon, []);
        }
        return cli is not null ? new(cli, ["daemon", "run"]) : null;
    }

    private string? LocateCli()
    {
        foreach (var dir in (_environment("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            var candidate = Path.Combine(dir.Trim().Trim('"'), CliFile);
            if (_fileExists(candidate)) return candidate;
        }
        var home = _environment("USERPROFILE") ?? "";
        var fallback = Path.Combine(home, ".d1v", "bin", CliFile);
        return _fileExists(fallback) ? fallback : null;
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
