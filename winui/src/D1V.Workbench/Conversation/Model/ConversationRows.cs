using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Workbench.Conversation;

// The rows of the conversation page as plain records (no WinUI types), so the mapping from the
// store's transcript and every availability rule can be tested without a window. A row's Key is
// stable for the life of the row (the seq of the event that made it, or the live stream's key),
// so the view recycles and updates elements in place. Rows are value-equal: the view rebinds an
// element only when its row changed.

/// <summary>One row of the conversation page.</summary>
public abstract record ConversationRow(string Key)
{
    /// <summary>Indented under the main agent's rows (a subagent's work).</summary>
    public bool IsIndented { get; init; }

    /// <summary>The subagent's name shown above the row ("explore#2"), for messages, answers and tools.</summary>
    public string? AgentTag { get; init; }

    /// <summary>A row of tool work right after another: the two sit closer together.</summary>
    public bool IsTight { get; init; }

    /// <summary>The finished answer (TurnFinished seq) this row belongs to: hovering it shows that answer's actions.</summary>
    public long? AnswerEndSeq { get; init; }

    /// <summary>The seq of the transcript row, when the row stands for one.</summary>
    public virtual long? Seq => null;
}

/// <summary>What the hover bar under a user message offers. Each flag is computed from Core's <c>UserMessageActionsModel</c>.</summary>
public sealed record UserMessageActions(
    bool ShowsFork, bool ForkEnabled, string ForkDetail, long? ForkEndSeq,
    bool ShowsRewind, bool RewindEnabled, string RewindDetail,
    bool ShowsEdit, bool EditEnabled, string EditDetail)
{
    public static readonly UserMessageActions None = new(false, false, "", null, false, false, "", false, false, "");
}

/// <summary>The user's message (right-aligned), or one from the phone or the web.</summary>
/// <param name="Text">What was sent (a custom command's expansion).</param>
/// <param name="ShownText">What the bubble shows: the command as typed when <paramref name="Text"/> is its expansion.</param>
public sealed record UserMessageRow(string Key, LocalTranscriptItem Item, string Text, string ShownText, bool IsRemote,
    ValueList<LocalAttachment> Attachments, DateTimeOffset SentAt, UserMessageActions Actions) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
    /// <summary>The expansion, shown as the tooltip when the bubble shows a typed command.</summary>
    public string? TypedCommandExpansion => ShownText == Text ? null : Text;
}

/// <summary>An answer of the agent (Markdown).</summary>
/// <summary>
/// An answer, or one part of a long one (<see cref="AssistantChunks"/>): <see cref="Markdown"/> is what
/// this row shows, <see cref="FullText"/> the whole answer (Copy).
/// </summary>
public sealed record AssistantRow(string Key, LocalTranscriptItem Item, string Markdown, int Part = 0, int Parts = 1) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;

    /// <summary>The whole text of the answer this row belongs to.</summary>
    public string FullText => Item.Kind switch
    {
        LocalTranscriptKind.Assistant(_, var text) => LocalProposedPlan.Plain(text),
        LocalTranscriptKind.PartialAnswer partial => LocalProposedPlan.Plain(partial.Text),
        _ => Markdown,
    };

    /// <summary>What had streamed when the turn stopped before the answer was complete: shown with a note saying so.</summary>
    public bool IsPartial => Item.Kind is LocalTranscriptKind.PartialAnswer;

    /// <summary>The note under a partial answer (on its last part only).</summary>
    public bool ShowsPartialNote => IsPartial && Part == Parts - 1;
}

/// <summary>The buttons of the plan that waits for an answer.</summary>
/// <param name="Preset">The permission mode it will be carried out in.</param>
public sealed record PlanActions(LocalPermissionPreset Preset, bool Enabled);

/// <summary>An answer with a plan: what comes before it, the plan's card, what comes after. Actions only on the open plan.</summary>
public sealed record ProposedPlanRow(string Key, LocalTranscriptItem Item, LocalProposedPlan Proposed, PlanActions? Actions = null) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
    /// <summary>The whole answer without the tag lines (Copy).</summary>
    public string FullText => Item.Kind is LocalTranscriptKind.Assistant(_, var text) ? LocalProposedPlan.Plain(text) : Proposed.Plan;
}

/// <summary>A tool call shown on its own (not part of a step group).</summary>
public sealed record ToolRow(string Key, LocalTranscriptItem Item, LocalToolCallEntry Call) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>Consecutive quiet steps as one collapsed line; <paramref name="IsLive"/> for the running turn's trailing group.</summary>
public sealed record StepGroupRow(string Key, ValueList<LocalTranscriptItem> Items, long? PreviousAt, bool IsLive) : ConversationRow(Key)
{
    public override long? Seq => Items.Count > 0 ? Items[0].Seq : null;
    public LocalStepGroup Group => new(Items, PreviousAt);

    /// <summary>What the model streams meanwhile (the live group only).</summary>
    public LocalLivePhase Phase { get; init; }

    /// <summary>The thought streaming meanwhile, which the group's own line tells of.</summary>
    public LocalLiveStream? Thought { get; init; }

    /// <summary>The line shows that the agent works: a running call, or the live group while no answer is being written.</summary>
    public bool IsRunning => (IsLive && Phase != LocalLivePhase.Writing) || Items.Any(i => i.Kind is LocalTranscriptKind.Tool { Call.IsRunning: true });
}

/// <summary>Consecutive file edits in one card: closed, the latest one; open, every edit with its diff.</summary>
public sealed record EditGroupRow(string Key, ValueList<LocalTranscriptItem> Items) : ConversationRow(Key)
{
    public override long? Seq => Items.Count > 0 ? Items[0].Seq : null;
    public IReadOnlyList<LocalToolCallEntry> Calls => Items.Select(i => ((LocalTranscriptKind.Tool)i.Kind).Call).ToList();
}

/// <summary>The <c>connect_browser</c> tool's card: one button for the step only the user can take.</summary>
public sealed record BrowserConnectRow(string Key, LocalTranscriptItem Item) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>Above the first row while older events exist: they load when the reader gets here.</summary>
public sealed record EarlierRow(string Key, string? Error) : ConversationRow(Key);

/// <summary>The turn's plan, inline. Live while its turn runs: the step in progress ticks.</summary>
public sealed record PlanRow(string Key, LocalTranscriptItem Item, LocalTodoList List, bool IsLive) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>A tool call waiting for permission, or decided.</summary>
public sealed record ApprovalRow(string Key, LocalTranscriptItem Item, LocalApprovalEntry Entry) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>What the bar under a finished answer offers (Core's <c>TurnActionBarModel</c>).</summary>
public sealed record AnswerActions(bool ShowsFork, bool ForkEnabled, bool ShowsSideChat, bool ShowsReadAloud, bool IsSpeaking, string? Detail)
{
    public static readonly AnswerActions None = new(false, false, false, false, false, null);
}

/// <summary>
/// The end of a turn: the wrap-up box (its buttons only on the latest turn), a marker when the turn
/// did not complete (always visible), and the answer's action bar (main agent only).
/// </summary>
public sealed record TurnEndRow(string Key, LocalTranscriptItem Item, LocalTurnOutcome Outcome, LocalWrapUp? WrapUp, bool IsLatest,
    string? Detail, AnswerActions? Actions) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
    /// <summary>A turn that did not finish says so all the time, not only under the pointer.</summary>
    public string? OutcomeMarker => WrapUp is null && Outcome != LocalTurnOutcome.Completed ? Core.Workbench.LocalAgentStyle.OutcomeTitle(Outcome) : null;
    /// <summary>A subagent's completed turn without a recap: a quiet "Completed · 12s" line.</summary>
    public bool ShowsSubagentDone => IsIndented && WrapUp is null && Outcome == LocalTurnOutcome.Completed;

    /// <summary>The message Retry sends again: set on the latest main-agent turn that failed, while no turn runs.</summary>
    public string? RetryText { get; init; }

    /// <summary>The "Turn failed" line offers Retry.</summary>
    public bool CanRetry => OutcomeMarker is not null && !string.IsNullOrWhiteSpace(RetryText);
}

public enum ConversationMarkerKind { Compaction, ForkOrigin, Idle, System, TaskNote, Error }

/// <summary>Quiet one-line rows: compaction, where a fork came from, idle notices, system notes, task notes and errors.</summary>
/// <param name="Target">What activating the marker opens: a session id (origin, idle notice) or a task id (task note).</param>
public sealed record MarkerRow(string Key, LocalTranscriptItem Item, ConversationMarkerKind MarkerKind, string Text, string? Detail = null,
    string? Target = null) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>A background task's result delivered as a message.</summary>
public sealed record BackgroundResultRow(string Key, LocalTranscriptItem Item, LocalBackgroundResult Result) : ConversationRow(Key)
{
    public override long? Seq => Item.Seq;
}

/// <summary>
/// Text streaming in: the first <paramref name="Length"/> characters of <paramref name="Stream"/>, of
/// which the first <paramref name="SettledLength"/> no longer change.
/// </summary>
/// <remarks>
/// The row holds the stream and a length, not the text: the view appends only what arrived since
/// it last looked (<see cref="Appended"/>). Copying the whole answer into the row on every frame
/// (settled part, unsettled part, then both joined) made each frame allocate three times the answer;
/// past ~42,000 characters each copy is a large-object-heap string, which only a full collection
/// frees. Rows are equal when they show the same stream up to the same length.
/// </remarks>
public sealed record LiveTextRow(string Key, LocalLiveStream Stream, int Length, int SettledLength) : ConversationRow(Key)
{
    /// <summary>The text this row shows (a copy: for Copy, not for every frame).</summary>
    public string Text => Stream.Slice(0, Length);

    /// <summary>What this row adds after the first <paramref name="shownLength"/> characters (empty when nothing).</summary>
    public string Appended(int shownLength) => shownLength >= Length ? "" : Stream.Slice(shownLength, Length - shownLength);
}

/// <summary>
/// The main agent's turn ended because the local service stopped mid-turn (it never sent the turn's
/// end). Shown after the rows instead of a "Thinking" line that would never end; Retry sends the
/// user's last message again.
/// </summary>
public sealed record InterruptedRow(string Key, string TurnId, string? RetryText) : ConversationRow(Key)
{
    public bool CanRetry => !string.IsNullOrWhiteSpace(RetryText);
}

/// <summary>Reasoning streaming in: the last few lines and the elapsed time.</summary>
public sealed record LiveReasoningRow(string Key, string Preview, long? Since) : ConversationRow(Key);

/// <summary>"Thinking" and the elapsed time, while nothing else shows that the agent works.</summary>
public sealed record LiveStatusRow(string Key, long? Since) : ConversationRow(Key);

/// <summary>A message the session has not taken yet (Core's <c>PendingMessageRowModel</c>).</summary>
public sealed record PendingRow(string Key, LocalInboxEntry Entry, string ShownText, string? Tooltip, string Caption, bool ShowsSendNow,
    bool SendNowEnabled, bool CancelEnabled, string CopyText) : ConversationRow(Key);
