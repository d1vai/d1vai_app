using D1V.Core.Transport;

namespace D1V.Platform.Daemon;

/// <summary>How to run the daemon and where it keeps its state.</summary>
public sealed record DaemonOptions
{
    /// <summary>
    /// The daemon root, passed as <c>D1V_LOCAL_HOME</c>. Default <c>%LOCALAPPDATA%\ai.d1v\local</c>,
    /// the daemon's own default, so the app and the <c>d1v</c> CLI share one daemon.
    /// </summary>
    public required string DataRoot { get; init; }

    /// <summary>
    /// Arguments that make <c>d1vd</c> print its endpoint and exit (first line of stdout). The rule
    /// belongs to the daemon; the app only asks. Null or empty: don't ask, use the computed rule.
    /// </summary>
    public IReadOnlyList<string>? EndpointQueryArguments { get; init; } = ["--print-endpoint"];

    public TimeSpan StartTimeout { get; init; } = TimeSpan.FromSeconds(10);

    /// <summary>Pauses between restart attempts after the daemon went away; the last one repeats.</summary>
    public IReadOnlyList<TimeSpan> RestartBackoff { get; init; } =
        [TimeSpan.FromMilliseconds(500), TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(30)];

    /// <summary>How often a running daemon is checked.</summary>
    public TimeSpan HealthInterval { get; init; } = TimeSpan.FromSeconds(15);

    /// <summary>
    /// Test runs only (CI runners are administrators): start the daemon with <c>--allow-elevated</c>
    /// and skip the app's own refusal to use a daemon while elevated. Never set for a user's run.
    /// </summary>
    public bool AllowElevated { get; init; }

    public string LogPath => Path.Combine(DataRoot, "logs", "d1vd.log");

    public static DaemonOptions Default(Func<string, string?>? environment = null) =>
        new() { DataRoot = DefaultDaemonEndpointResolver.DefaultRoot(environment ?? Environment.GetEnvironmentVariable) ?? Path.Combine(Path.GetTempPath(), "ai.d1v", "local") };
}

/// <summary>An executable and its arguments.</summary>
public sealed record DaemonCommand(string Executable, IReadOnlyList<string> Arguments)
{
    /// <summary>True for <c>d1v daemon run</c> (the CLI) rather than a standalone <c>d1vd</c>.</summary>
    public bool IsCli => Arguments.Count > 0;
}

public enum DaemonStatus { Unknown, Starting, Running, Reconnecting, NotInstalled, Failed, Stopped }

public sealed record DaemonState(DaemonStatus Status, DaemonEndpoint? Endpoint = null, string? Error = null, int Attempt = 0)
{
    public static DaemonState Unknown { get; } = new(DaemonStatus.Unknown);
}

public enum DaemonLaunchError
{
    NotInstalled,
    SpawnFailed,
    Timeout,
    ExitedEarly,
    /// <summary>D1V runs as administrator: the daemon refuses to start elevated and refuses elevated clients.</summary>
    Elevated,
}

public sealed class DaemonLaunchException(DaemonLaunchError error, string message, Exception? inner = null) : Exception(message, inner)
{
    public DaemonLaunchError Error { get; } = error;
}

/// <summary>Pure backoff arithmetic, tested.</summary>
public static class Backoff
{
    public static TimeSpan Delay(IReadOnlyList<TimeSpan> steps, int attempt) =>
        steps.Count == 0 ? TimeSpan.Zero : steps[Math.Clamp(attempt, 0, steps.Count - 1)];
}
