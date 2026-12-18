using System.Collections.Concurrent;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

/// <summary>The exceptions a wire reader throws for a value of the wrong shape.</summary>
public static class LocalWireErrors
{
    public static bool IsDecodeError(Exception error) =>
        error is WireFormatException or InvalidOperationException or FormatException or KeyNotFoundException or OverflowException;
}

/// <summary>
/// Reports protocol data this client had to skip (an event body it could not decode). Each kind of
/// problem is written once per process, so a daemon that keeps sending it does not flood the log.
/// </summary>
public static class LocalProtocolDiagnostics
{
    private static readonly ConcurrentDictionary<string, bool> Reported = new(StringComparer.Ordinal);

    /// <summary>Where the lines go; <see cref="System.Diagnostics.Trace"/> by default. Tests replace it.</summary>
    public static Action<string> Sink { get; set; } = line => System.Diagnostics.Trace.WriteLine(line);

    /// <summary>How many events were read as <see cref="LocalEventBody.Unknown"/> or left out because they were malformed.</summary>
    public static long UndecodableEvents => Interlocked.Read(ref _undecodableEvents);
    private static long _undecodableEvents;

    /// <summary>An event whose body (or, with no <paramref name="type"/>, whose envelope) could not be read.</summary>
    internal static void UndecodableEvent(string? type, string? sessionId, long? seq, Exception error)
    {
        Interlocked.Increment(ref _undecodableEvents);
        var key = "event:" + (type ?? "<envelope>");
        if (!Reported.TryAdd(key, true)) return;
        var where = seq is { } s ? $" (session {sessionId}, seq {s})" : "";
        var what = type is null ? "an event with a malformed envelope was skipped" : $"a \"{type}\" event could not be decoded and is shown as unknown";
        try { Sink($"d1v: {what}{where}: {error.Message}. Further ones are not logged."); }
        catch (Exception) { /* a log sink never breaks decoding */ }
    }

    /// <summary>Forgets what was reported (tests).</summary>
    public static void Reset()
    {
        Reported.Clear();
        Interlocked.Exchange(ref _undecodableEvents, 0);
    }
}
