using System.Diagnostics;
using System.IO;
using D1V.Core.Protocol;

namespace D1V.Platform.Terminal;

/// <summary>Explicit quota checks via the CLI. The usage subcommand does not start interactive login.</summary>
public sealed class AntigravityUsage
{
    private LocalAgentUsage.Provider? _snapshot;
    private DateTimeOffset _expires;
    private int _request;

    public LocalAgentUsage.Provider? Snapshot => DateTimeOffset.UtcNow < _expires ? _snapshot : null;

    public void Clear()
    {
        ++_request;
        _snapshot = null;
        _expires = default;
    }

    public async Task<LocalAgentUsage.Provider?> RefreshAsync()
    {
        Clear();
        var request = _request;
        var executable = (Environment.GetEnvironmentVariable("PATH") ?? "")
            .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)
            .Select(path => path.Trim().Trim('"'))
            .Where(Path.IsPathFullyQualified)
            .Select(path => Path.Combine(path, "agy.exe"))
            .FirstOrDefault(File.Exists);
        if (executable is null) return null;
        var versionOutput = await ReadAsync(executable, ["--version"], TimeSpan.FromSeconds(5));
        var versionText = versionOutput?.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).LastOrDefault();
        if (!Version.TryParse(versionText?.TrimStart('v').Split('-')[0], out var version) || version < new Version(1, 5, 22))
            return null;

        var output = await ReadAsync(executable, ["usage", "--output-format", "json"], TimeSpan.FromSeconds(22));
        if (output is null || request != _request) return null;
        var windows = AntigravityUsageWindows.Parse(output);
        if (windows.Length == 0) return null;
        _snapshot = new("antigravity", "Antigravity", "ok", "default", [], windows);
        _expires = DateTimeOffset.UtcNow.AddMinutes(5);
        return _snapshot;
    }

    private static async Task<string?> ReadAsync(string executable, string[] arguments, TimeSpan timeout)
    {
        using var process = new Process
        {
            StartInfo = new ProcessStartInfo(executable)
            {
                WorkingDirectory = Environment.SystemDirectory,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            }
        };
        foreach (var argument in arguments) process.StartInfo.ArgumentList.Add(argument);
        using var deadline = new CancellationTokenSource(timeout);
        try
        {
            if (!process.Start()) return null;
            var output = process.StandardOutput.ReadToEndAsync(deadline.Token);
            var error = process.StandardError.ReadToEndAsync(deadline.Token);
            await Task.WhenAll(output, error, process.WaitForExitAsync(deadline.Token));
            return process.ExitCode == 0 ? await output : null;
        }
        catch (OperationCanceledException)
        {
            try { process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception) { }
            return null;
        }
        catch (System.ComponentModel.Win32Exception) { return null; }
    }
}
