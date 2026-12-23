using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Workbench;

/// <summary>
/// The session's Background Tasks tab: its running tasks and its finished ones
/// (the logic of WorkbenchSessionTasks.swift).
/// </summary>
public sealed record SessionTaskSummary
{
    /// <summary>Queued, running or waiting, in board order (running, waiting, queued; newest first).</summary>
    public ValueList<LocalTaskInfo> Running { get; }
    /// <summary>Ended, most recently ended first.</summary>
    public ValueList<LocalTaskInfo> Finished { get; }

    public SessionTaskSummary(IReadOnlyList<LocalTaskInfo> tasks)
    {
        var sorted = TaskBoardModel.Sorted(tasks);
        Running = sorted.Where(t => t.State.IsActive()).ToValueList();
        // OrderByDescending is stable, like the Swift sort over an already sorted list in practice.
        Finished = sorted.Where(t => !t.State.IsActive()).OrderByDescending(t => t.EndedAt ?? t.CreatedAt).ToValueList();
    }

    public int FailedCount => Finished.Count(t => t.State is LocalTaskState.Failed or LocalTaskState.Lost);
    public bool IsEmpty => Running.IsEmpty && Finished.IsEmpty;

    /// <summary>"3 background tasks running" under the last message; null when nothing runs.</summary>
    public static string? RunningPillText(int running) =>
        running == 1 ? L.T("1 background task running") : running > 0 ? L.T("{0} background tasks running", running) : null;

    /// <summary>The header of the running section: "Running 2".</summary>
    public string RunningHeader => L.T("Running {0}", Running.Count);

    /// <summary>The header of the finished section: "Finished 4".</summary>
    public string FinishedHeader => L.T("Finished {0}", Finished.Count);

    /// <summary>"2 failed" beside the finished header; null when none failed.</summary>
    public string? FailedText => FailedCount > 0 ? L.T("{0} failed", FailedCount) : null;

    /// <summary>"Stop All" is offered when more than one task runs.</summary>
    public bool OffersStopAll => Running.Count > 1;

    public static string EmptyText => L.T("Commands and servers the agent starts show up here.");
}

/// <summary>
/// The daemon's note that a background task ended, split for one compact row:
/// <c>Background task "Build" (task_…) succeeded with exit code 0 after 0.1s.</c> then its output.
/// </summary>
public sealed record TaskNoteSummary
{
    private const string Prefix = "Background task \"";

    /// <summary>The task's title, when the note quotes one.</summary>
    public string? Title { get; }
    /// <summary>How it ended: "succeeded with exit code 0 after 0.1s".</summary>
    public string Status { get; }
    /// <summary>The rest of the note: the last output, or "(no output)".</summary>
    public string Detail { get; }

    public TaskNoteSummary(string text)
    {
        var trimmed = text.Trim();
        var newline = trimmed.IndexOf('\n');
        var head = newline < 0 ? trimmed : trimmed[..newline];
        Detail = newline < 0 ? "" : trimmed[(newline + 1)..].Trim();
        if (head.StartsWith(Prefix, StringComparison.Ordinal))
        {
            var close = head.IndexOf("\" (task_", Prefix.Length, StringComparison.Ordinal);
            if (close < 0) close = head.IndexOf("\" (", Prefix.Length, StringComparison.Ordinal);
            var paren = close < 0 ? -1 : head.IndexOf(") ", close + 3, StringComparison.Ordinal);
            if (paren >= 0)
            {
                Title = head[Prefix.Length..close];
                var rest = head[(paren + 2)..];
                Status = rest.EndsWith('.') ? rest[..^1] : rest;
                return;
            }
        }
        Title = null;
        Status = head;
    }
}
