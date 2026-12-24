using System.Text.RegularExpressions;

namespace D1V.Workbench.Conversation;

/// <summary>Which background task ended and how, for the transcript's one-line summary.</summary>
public static partial class TaskOutcome
{
    [GeneratedRegex(@"exit code (\S+?)(?=[\s.,;)]|$)")]
    private static partial Regex ExitCode();

    /// <summary>"“Build” finished", "“Build” failed (exit code 1)"; null when the note names no task.</summary>
    public static string? Phrase(string? title, string status, bool failed)
    {
        if (string.IsNullOrWhiteSpace(title)) return null;
        var name = title.Length > 60 ? title[..59].TrimEnd() + "…" : title;
        if (!failed)
        {
            var stopped = status.Contains("stopped", StringComparison.OrdinalIgnoreCase) || status.Contains("cancel", StringComparison.OrdinalIgnoreCase);
            return ConversationStrings.Format(stopped ? "TaskStopped" : "TaskFinished", name);
        }
        if (status.Contains("timed out", StringComparison.OrdinalIgnoreCase)) return ConversationStrings.Format("TaskTimedOut", name);
        if (status.Contains("lost", StringComparison.OrdinalIgnoreCase)) return ConversationStrings.Format("TaskLost", name);
        var code = ExitCode().Match(status);
        return code.Success && code.Groups[1].Value != "0"
            ? ConversationStrings.Format("TaskFailedCode", name, code.Groups[1].Value)
            : ConversationStrings.Format("TaskFailed", name);
    }

    /// <summary><paramref name="summary"/> with the unnamed "a background task ended" replaced by <paramref name="phrase"/>.</summary>
    public static string Name(string summary, string unnamed, string phrase) =>
        summary.Replace(unnamed, phrase, StringComparison.OrdinalIgnoreCase);
}
