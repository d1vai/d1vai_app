using System.Text;
using System.Text.Json;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Workbench;

/// <summary>Colour roles the WinUI layer maps to its theme brushes.</summary>
public enum LocalStatusTone { Running, Waiting, Failure, Success, Idle }

/// <summary>Texts and status tones shared by the workbench views (the text parts of LocalAgentStyle.swift).</summary>
public static class LocalAgentStyle
{
    public static LocalStatusTone Tone(LocalSessionState state) => state switch
    {
        LocalSessionState.Running => LocalStatusTone.Running,
        LocalSessionState.Waiting => LocalStatusTone.Waiting,
        LocalSessionState.Interrupted => LocalStatusTone.Failure,
        _ => LocalStatusTone.Idle,
    };

    public static string Title(LocalSessionState state) => state switch
    {
        LocalSessionState.Idle => L.T("Idle"),
        LocalSessionState.Running => L.T("Running"),
        LocalSessionState.Waiting => L.T("Needs you"),
        LocalSessionState.Interrupted => L.T("Interrupted"),
        LocalSessionState.Archived => L.T("Archived"),
        _ => L.T("Unknown"),
    };

    public static LocalStatusTone Tone(LocalTaskState state) => state switch
    {
        LocalTaskState.Running => LocalStatusTone.Running,
        LocalTaskState.Queued or LocalTaskState.Waiting => LocalStatusTone.Waiting,
        LocalTaskState.Succeeded => LocalStatusTone.Success,
        LocalTaskState.Failed or LocalTaskState.Lost => LocalStatusTone.Failure,
        _ => LocalStatusTone.Idle,
    };

    public static string DecisionTitle(LocalDecision decision) => decision switch
    {
        LocalDecision.AllowOnce => L.T("Allowed once"),
        LocalDecision.AllowAlways => L.T("Always allowed"),
        LocalDecision.Reject => L.T("Rejected"),
        LocalDecision.Cancelled => L.T("Cancelled"),
        LocalDecision.Unavailable => L.T("Timed out"),
        _ => L.T("Answered"),
    };

    /// <summary>A session's title, else the title a message carried, else the start of its id.</summary>
    public static string SessionTitle(string id, LocalSessionInfo? session, string? fallback)
    {
        if (session?.Title is { Length: > 0 } title) return title;
        if (fallback is { Length: > 0 }) return fallback;
        return id.Length > 8 ? id[..8] : id;
    }

    /// <summary>The row title of a sessions_list / session_send call.</summary>
    public static string BusTitle(LocalSessionBusCall call, Func<string, string?> sessionTitle)
    {
        switch (call)
        {
            case LocalSessionBusCall.List { Count: null }:
                return L.T("Listing sessions");
            case LocalSessionBusCall.List list:
                return L.T("Listed {0} other sessions", list.Count!.Value);
            case LocalSessionBusCall.Send send:
                var name = send.Title ?? sessionTitle(send.To) ?? (send.To.Length == 0 ? L.T("a session") : send.To.Length > 8 ? send.To[..8] : send.To);
                return send.Delivery switch
                {
                    LocalSessionBusDelivery.Pending => send.Message is null ? L.T("Watching {0}", name) : L.T("Sending to {0}", name),
                    LocalSessionBusDelivery.Delivered => L.T("Sent to {0}", name),
                    LocalSessionBusDelivery.Queued => L.T("Queued for {0}", name),
                    LocalSessionBusDelivery.Subscribed => L.T("Watching {0}", name),
                    _ => send.Message is null ? L.T("Could not watch {0}", name) : L.T("Not sent to {0}", name),
                };
            default:
                return "";
        }
    }

    public static string? BusSubject(LocalSessionBusCall call) => call is LocalSessionBusCall.Send send ? send.Message : null;

    /// <summary>"2m 12s · 13,074 tokens" under a finished turn; null when there is nothing to show.</summary>
    public static string? TurnDetail(long? duration, LocalUsage usage)
    {
        var parts = new List<string>();
        if (LocalDurationFormat.Shown(duration) is { } shown) parts.Add(shown);
        if (usage.OutputTokens > 0) parts.Add(L.T("{0} tokens", L.Grouped(usage.InputTokens + usage.OutputTokens)));
        return parts.Count == 0 ? null : string.Join(" · ", parts);
    }

    public static string OutcomeTitle(LocalTurnOutcome outcome) => outcome switch
    {
        LocalTurnOutcome.Completed => L.T("Turn finished"),
        LocalTurnOutcome.Interrupted => L.T("Turn interrupted"),
        LocalTurnOutcome.Failed => L.T("Turn failed"),
        LocalTurnOutcome.StepLimit => L.T("Stopped at the step limit"),
        _ => L.T("Turn ended"),
    };

    public static string ConnectionTitle(LocalConnectionState state) => state.Kind switch
    {
        LocalConnectionKind.Idle or LocalConnectionKind.Connecting => L.T("Connecting to the local agent…"),
        LocalConnectionKind.Connected => L.T("Local agent {0}", state.DaemonVersion ?? ""),
        LocalConnectionKind.Reconnecting => L.T("Local agent not running. Retrying…"),
        LocalConnectionKind.Incompatible => L.T("The local agent is a different version. Update D1V."),
        _ => L.T("Disconnected"),
    };

    /// <summary>JSON with indentation and sorted keys, for a tool call's arguments.</summary>
    public static string PrettyJson(JsonValue value)
    {
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Indented = true, Encoder = Wire.WriterOptions.Encoder }))
            value.WriteTo(writer);
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    /// <summary>How a line of a unified diff is drawn.</summary>
    public enum DiffLineKind { Context, Hunk, FileHeader, Added, Removed }

    public static DiffLineKind DiffLine(string line)
    {
        if (line.StartsWith("@@", StringComparison.Ordinal)) return DiffLineKind.Hunk;
        if (line.StartsWith("+++", StringComparison.Ordinal) || line.StartsWith("---", StringComparison.Ordinal)) return DiffLineKind.FileHeader;
        if (line.StartsWith('+')) return DiffLineKind.Added;
        if (line.StartsWith('-')) return DiffLineKind.Removed;
        return DiffLineKind.Context;
    }
}
