using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Workbench;

// WorkbenchRewind.swift without UI: what the rewind confirmation offers and says.

/// <summary>Whether the confirmation is for Rewind on a message or for saving an edited one.</summary>
public enum RewindPurpose { Rewind, Edit }

/// <summary>What is known about the files a rewind would take back.</summary>
public abstract record RewindFiles
{
    public sealed record Checking : RewindFiles;
    public sealed record Known(LocalFileRestoreReport Report) : RewindFiles;
    /// <summary>The daemon predates restoring files: only the conversation can go back.</summary>
    public sealed record Unsupported : RewindFiles;
    /// <summary>The check failed; nothing is known, so only the conversation is offered.</summary>
    public sealed record Failed(string Message) : RewindFiles;
}

public sealed record RewindOptions(RewindPurpose Purpose, RewindFiles Files)
{
    /// <summary>The choices to show: an older daemon has one, so there is nothing to choose.</summary>
    public IReadOnlyList<LocalRewindScope> Scopes => Files is RewindFiles.Unsupported ? [LocalRewindScope.Conversation] : LocalRewindScopes.All;

    public bool IsAvailable(LocalRewindScope scope) => !scope.IncludesFiles() || Files is RewindFiles.Known { Report.Files.Count: > 0 };

    public LocalFileRestoreReport? Report => (Files as RewindFiles.Known)?.Report;

    /// <summary>Why files cannot be chosen, or null when they can.</summary>
    public string? FilesUnavailable => Files switch
    {
        RewindFiles.Checking => L.T("Checking which files can go back…"),
        RewindFiles.Failed failed => L.T("Files could not be checked: {0}", failed.Message),
        RewindFiles.Known { Report: var report } when report.Files.IsEmpty => report.Skipped.IsEmpty
            ? L.T("The agent's editing tools changed no files after this point.")
            : L.T("None of the files changed after this point can be restored."),
        _ => null,
    };

    public static string Title(LocalRewindScope scope) => scope switch
    {
        LocalRewindScope.Files => L.T("Files only"),
        LocalRewindScope.Both => L.T("Conversation and files"),
        _ => L.T("Conversation only"),
    };

    public string Detail(LocalRewindScope scope) => (scope, Purpose) switch
    {
        (LocalRewindScope.Files, RewindPurpose.Rewind) => L.T("Files go back to how they were before this message. The conversation stays as it is."),
        (LocalRewindScope.Files, _) => L.T("Files go back to how they were before this message. The conversation stays, and the edited text is sent as a new message."),
        (LocalRewindScope.Both, RewindPurpose.Rewind) => L.T("Both go back to just before this message, and the message is put back in the message field."),
        (LocalRewindScope.Both, _) => L.T("Both go back to just before this message, and the edited message is sent."),
        (_, RewindPurpose.Rewind) => L.T("The conversation goes back to just before this message, and the message is put back in the message field. Files the agent changed stay as they are."),
        _ => L.T("The conversation goes back to just before this message, and the edited message is sent. Files the agent changed stay as they are."),
    };
}

/// <summary>The words for a file restore, planned or done.</summary>
public static class FileRestoreText
{
    /// <summary>"Restore 3 · Move 1 to the trash · Leave 2 as is", before anything happens.</summary>
    public static string Planned(LocalFileRestoreReport report)
    {
        var parts = new List<string>();
        int restore = report.Count(LocalFileRestoreAction.Restore), recreate = report.Count(LocalFileRestoreAction.Recreate),
            delete = report.Count(LocalFileRestoreAction.Delete);
        if (restore > 0) parts.Add(L.T("Restore {0}", restore));
        if (recreate > 0) parts.Add(L.T("Recreate {0}", recreate));
        if (delete > 0) parts.Add(L.T("Move {0} to D1V's trash", delete));
        if (!report.Skipped.IsEmpty) parts.Add(L.T("Leave {0} as is", report.Skipped.Count));
        return string.Join(" · ", parts);
    }

    public static string Done(LocalFileRestoreReport report)
    {
        var parts = new List<string>();
        if (!report.Files.IsEmpty || report.Skipped.IsEmpty) parts.Add(report.Files.Count == 1 ? L.T("1 file went back") : L.T("{0} files went back", report.Files.Count));
        if (!report.Skipped.IsEmpty) parts.Add(report.Skipped.Count == 1 ? L.T("1 file left as it was") : L.T("{0} files left as they were", report.Skipped.Count));
        return string.Join(" · ", parts);
    }

    public static string Action(LocalFileRestoreAction action) => action switch
    {
        LocalFileRestoreAction.Restore => L.T("Earlier content"),
        LocalFileRestoreAction.Delete => L.T("Moved to D1V's trash"),
        LocalFileRestoreAction.Recreate => L.T("Written again"),
        _ => L.T("Changed"),
    };

    public static string Reason(LocalFileSkip skip) => skip.Reason switch
    {
        LocalFileSkipReason.ChangedSince => L.T("Changed by something else since the agent last wrote it"),
        LocalFileSkipReason.ChangedBetween => L.T("Also changed by something else between the agent's edits"),
        LocalFileSkipReason.SplitTurn => L.T("Changed both before and after this point in the same turn"),
        LocalFileSkipReason.ContentMissing => L.T("Its earlier content is no longer stored"),
        LocalFileSkipReason.OutsideRoot => L.T("Outside the session's folder"),
        LocalFileSkipReason.Symlink => L.T("The path now goes through a symbolic link"),
        LocalFileSkipReason.NotAFile => L.T("No longer a regular file"),
        LocalFileSkipReason.InUse => L.T("Another session is changing it"),
        LocalFileSkipReason.Failed => skip.Message ?? L.T("Could not be read or written"),
        _ => L.T("Cannot be restored"),
    };

    /// <summary>What ran and left no record of the files it changed; null when nothing did.</summary>
    public static string? Unrecorded(LocalFileRestoreReport report)
    {
        var parts = new List<string>();
        if (report.ShellCommands > 0) parts.Add(report.ShellCommands == 1 ? L.T("1 shell command") : L.T("{0} shell commands", report.ShellCommands));
        if (report.BackgroundTasks > 0) parts.Add(report.BackgroundTasks == 1 ? L.T("1 background command") : L.T("{0} background commands", report.BackgroundTasks));
        if (report.OtherTools > 0) parts.Add(report.OtherTools == 1 ? L.T("1 call to another tool") : L.T("{0} calls to other tools", report.OtherTools));
        return parts.Count == 0 ? null
            : L.T("Ran after this point: {0}. Files they changed are not recorded, so those changes stay.", L.JoinList(parts));
    }

    /// <summary><paramref name="path"/> as shown: relative to the session's folder when it is inside.</summary>
    public static string Shown(string path, string? folder)
    {
        if (string.IsNullOrEmpty(folder)) return path;
        var root = folder.TrimEnd('/', '\\');
        // Windows paths: the daemon may report another case or separator than the session's folder.
        var normal = path.Replace('\\', '/');
        var prefix = root.Replace('\\', '/') + "/";
        var comparison = root.Length > 1 && root[1] == ':' ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
        return normal.StartsWith(prefix, comparison) ? path[prefix.Length..] : path;
    }
}
