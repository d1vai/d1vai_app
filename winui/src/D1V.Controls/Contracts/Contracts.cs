namespace D1V.Controls;

// The data contracts of the controls. They are deliberately small and framework-free: the
// workbench layer implements the interfaces over D1V.Core models (or fills the records), and the
// controls never see Core types. Every member is read once per build; to update a control, set
// its data property again (or call Rebuild) after the model changed.

#region Tool calls and steps

public enum ToolCallStatus { Running, Succeeded, Failed, Denied }

/// <summary>One tool call of the agent, as a transcript row shows it.</summary>
public interface IToolCallData
{
    /// <summary>The tool name, e.g. <c>edit_file</c>; shown in mono.</summary>
    string Name { get; }
    /// <summary>What it acted on: a path, a command, a pattern. Optional.</summary>
    string? Subject { get; }
    ToolCallStatus Status { get; }
    /// <summary>How long it ran; shown when a second or more.</summary>
    TimeSpan? Duration { get; }
    /// <summary>The command line for shell tools, shown in its own box.</summary>
    string? Command { get; }
    /// <summary>Output or error text (a tail is fine); shown in a mono box with a copy button.</summary>
    string? Output { get; }
    /// <summary>A unified diff for edit tools.</summary>
    string? Diff { get; }
    /// <summary>Shown in the collapsed row in the failure colour, e.g. "Refused: you declined it". Optional.</summary>
    string? Note => null;
}

public sealed record ToolCallData(string Name, string? Subject, ToolCallStatus Status, TimeSpan? Duration = null,
                                  string? Command = null, string? Output = null, string? Diff = null, string? Note = null) : IToolCallData;

/// <summary>Kinds of quiet steps; they choose the row icon.</summary>
public enum StepKind { Thought, Read, Search, Command, Browse, Computer, Todo, Message, Other, Task }

/// <summary>One row inside an expanded step group.</summary>
public interface IStepData
{
    /// <summary>"Read README.md", "Ran pnpm test", "Thought for 4s".</summary>
    string Title { get; }
    StepKind Kind { get; }
    bool IsRunning { get; }
    bool HasFailed { get; }
    /// <summary>The call was denied by the user (shows a hand instead of a cross).</summary>
    bool IsDenied { get; }
    TimeSpan? Duration { get; }
    /// <summary>Text shown when the row expands for steps without a call (thinking text, a message).</summary>
    string? Detail { get; }
    /// <summary>The tool call behind the step, shown expanded as a tool call detail.</summary>
    IToolCallData? Call { get; }
}

public sealed record StepData(string Title, StepKind Kind, bool IsRunning = false, bool HasFailed = false, bool IsDenied = false,
                              TimeSpan? Duration = null, string? Detail = null, IToolCallData? Call = null, string? TaskId = null) : IStepData;

/// <summary>
/// Consecutive quiet steps of a turn shown as one summary line, e.g.
/// "Read 5 files, ran 2 searches, and thought · 14s ›". The workbench composes the texts
/// (they depend on counts per kind); the control lays them out.
/// </summary>
public interface IStepGroupData
{
    /// <summary>"Read 5 files, ran 2 searches, and thought".</summary>
    string Summary { get; }
    /// <summary>"1 failed", shown in parentheses after the summary. Optional.</summary>
    string? FailureSummary { get; }
    string? ImageReadPath { get; }
    /// <summary>Total duration, shown when the group is finished.</summary>
    TimeSpan? Duration { get; }
    /// <summary>The group's last step is still running: shows the live indicator and ticking time.</summary>
    bool IsRunning { get; }
    /// <summary>"Running pnpm test…" while running; falls back to <see cref="Summary"/>.</summary>
    string? LiveLabel { get; }
    /// <summary>When the group started, for the ticking elapsed time while running.</summary>
    DateTimeOffset? StartedAt { get; }
    IReadOnlyList<IStepData> Steps { get; }
    /// <summary>The thought streaming while the group runs, read at the view's own pace; null otherwise.</summary>
    Func<string>? Thought => null;
    /// <summary>The latest finished sentence of a thought, for the live line.</summary>
    Func<string, string?>? Headline => null;
}

/// <summary>One file edit of an edit card.</summary>
/// <param name="Title">"Edited home_page.dart", "Editing home_page.dart".</param>
public sealed record EditData(string Id, string Title, string Name, string? Folder, string? Path, int Added, int Removed, IToolCallData Call);

/// <summary>Consecutive edits. An edit that failed changed nothing: its lines are not counted.</summary>
public sealed record EditGroupData(IReadOnlyList<EditData> Edits, string? CountLabel, string? FailedLabel, int Added, int Removed);

public sealed record StepGroupData(string Summary, IReadOnlyList<IStepData> Steps, string? FailureSummary = null, TimeSpan? Duration = null,
                                   bool IsRunning = false, string? LiveLabel = null, DateTimeOffset? StartedAt = null, string? ImageReadPath = null,
                                   Func<string>? Thought = null, Func<string, string?>? Headline = null) : IStepGroupData;

#endregion

#region Plan

public enum PlanStepState { Pending, InProgress, Done }

/// <summary>One step of a plan card. <see cref="Duration"/> is shown for done steps; a step in progress
/// ticks from <see cref="StartedAt"/> while the turn is live.</summary>
public sealed record PlanStep(string Title, PlanStepState State, TimeSpan? Duration = null, DateTimeOffset? StartedAt = null);

#endregion

#region Approvals and wrap-up

public enum ApprovalDecision { AllowOnce, AllowAlways, Reject }

/// <summary>A tool call waiting for the user's permission (or already decided).</summary>
public interface IApprovalData
{
    /// <summary>"Edit PayButtons.svelte (+11 −1)".</summary>
    string Summary { get; }
    /// <summary>The tool, shown as a chip.</summary>
    string Tool { get; }
    /// <summary>The path or command, in mono.</summary>
    string Subject { get; }
    string? Diff { get; }
    /// <summary>When set, "Always Allow" is offered for this pattern (e.g. <c>src/lib/**</c>).</summary>
    string? GrantPattern { get; }
    /// <summary>Only the local user can confirm (hint text instead of remote confirmation).</summary>
    bool LocalOnly { get; }
    /// <summary>Null while pending.</summary>
    ApprovalDecision? Decision { get; }
}

public sealed record ApprovalData(string Summary, string Tool, string Subject, string? Diff = null, string? GrantPattern = null,
                                  bool LocalOnly = false, ApprovalDecision? Decision = null, string? Feedback = null, bool Unsandboxed = false) : IApprovalData;

/// <summary>The decision of an approval card; <see cref="Note"/> is the rejection note for the agent, if any.</summary>
public sealed class ApprovalDecidedEventArgs(ApprovalDecision decision, string? note) : EventArgs
{
    public ApprovalDecision Decision { get; } = decision;
    public string? Note { get; } = note;
}

/// <summary>The wrap-up box at the end of a turn: recap (Markdown), an optional question, and quick replies.</summary>
public sealed record WrapUpData(string Recap, string? Ask = null, IReadOnlyList<string>? Actions = null);

#endregion

#region Messages and actions

public enum AttachmentKind { Image, File, Folder, PastedText, Mention }

/// <summary>An attachment or mention chip. <see cref="ThumbnailPath"/> is a local image file shown as a thumbnail.</summary>
public sealed record AttachmentChipData(string Id, string Name, AttachmentKind Kind, string? Detail = null, string? ThumbnailPath = null,
                                        bool IsPreparing = false, string? Error = null);

/// <summary>An icon button of a turn or message action bar, with its quick tooltip.</summary>
/// <param name="Id">Raised back through <c>ActionInvoked</c>.</param>
/// <param name="Glyph">A Segoe Fluent Icons glyph (see <see cref="Theme.Glyph"/>); <c>"fork"</c> draws the fork icon.</param>
public sealed record TurnAction(string Id, string Glyph, string Title, string? Detail = null, bool IsEnabled = true);

public sealed class ActionInvokedEventArgs(string id) : EventArgs
{
    public string Id { get; } = id;
}

public sealed class TextEventArgs(string text) : EventArgs
{
    public string Text { get; } = text;
}

/// <summary>How a not-yet-sent message is delivered.</summary>
public enum PendingDelivery { Queue, Steer }

public enum MarkerKind { Compaction, ForkOrigin, Error, Idle, System, Info }

#endregion

#region Composer

/// <summary>A row of the slash-command or mention popup.</summary>
/// <param name="Insert">The text that replaces the typed trigger, e.g. <c>/review</c> or <c>@src/app.ts</c>.</param>
public sealed record SuggestionItem(string Insert, string Title, string? Detail = null, string? Glyph = null, string? Shortcut = null);

/// <summary>An option of the model or permission picker under the composer.</summary>
public sealed record ComposerOption(string Id, string Title, string? Detail = null, string? Glyph = null, bool IsEnabled = true, string? Group = null);

public sealed class SuggestionRequestedEventArgs(char trigger, string query) : EventArgs
{
    /// <summary><c>'/'</c> or <c>'@'</c>.</summary>
    public char Trigger { get; } = trigger;
    public string Query { get; } = query;
}

/// <summary>Files or images pasted or dropped on the composer.</summary>
public sealed class AttachmentsAddedEventArgs(IReadOnlyList<string> paths, IReadOnlyList<Windows.Storage.Streams.IRandomAccessStream> images) : EventArgs
{
    /// <summary>Paths of dropped or pasted files.</summary>
    public IReadOnlyList<string> Paths { get; } = paths;
    /// <summary>Bitmaps from the clipboard (PNG streams).</summary>
    public IReadOnlyList<Windows.Storage.Streams.IRandomAccessStream> Images { get; } = images;
}

#endregion

#region Side panel and sidebar

/// <summary>A tab of the inspector strip.</summary>
public sealed record InspectorTab(string Id, string Title, string Glyph, bool IsClosable = true);

/// <summary>A changed file with its line counts.</summary>
public sealed record ChangedFile(string Path, int Additions, int Deletions, string? Status = null);

/// <summary>A file tree node; children load on first expansion.</summary>
public interface IFileNode
{
    string Name { get; }
    string Path { get; }
    bool IsDirectory { get; }
    /// <summary>Children of a directory, loaded lazily (called once per expansion).</summary>
    Task<IReadOnlyList<IFileNode>> LoadChildrenAsync(CancellationToken cancellation);
}

public enum TaskRunState { Starting, Running, Succeeded, Failed, Stopped }

/// <summary>A background task: dev server, build, test watcher or subagent.</summary>
public sealed record TaskRowData(string Id, string Title, string? Command, TaskRunState State, string? Kind = null,
                                 double? CpuPercent = null, double? MemoryMegabytes = null, string? OutputTail = null,
                                 int? ExitCode = null, string? Port = null, TimeSpan? Elapsed = null);

public enum SessionState { Idle, Running, Waiting, Failed, Interrupted }

/// <summary>A session row of the sidebar.</summary>
/// <param name="Symbol">An emoji, or empty for the default glyph.</param>
/// <param name="ColorIndex">Index into the session tag palette.</param>
public sealed record SessionRowData(string Id, string Title, string Symbol, SessionState State, int ColorIndex = 6,
                                    int Forks = 0, int Subtasks = 0, int RunningTasks = 0, bool IsSelected = false,
                                    string? Subtitle = null, int Depth = 0);

#endregion
