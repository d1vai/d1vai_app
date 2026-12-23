using System.Text;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Transcript;

// Port of the row types of LocalTranscript.swift.

/// <summary>One finished or running tool call, paired with its result when it arrives.</summary>
public sealed record LocalToolCallEntry(string CallId, string TurnId, string? Name, JsonValue Arguments,
    LocalToolCallEntry.Outcome? Result = null, long? FinishedAt = null)
{
    public sealed record Outcome(LocalToolStatus Status, string Output, JsonValue? Detail);

    /// <summary>True until the result arrives.</summary>
    public bool IsRunning => Result is null;

    /// <summary>Unified diff a file-editing tool attached to its result (<c>detail.diff</c>).</summary>
    public string? Diff => Result?.Detail?["diff"]?.StringValue;

    /// <summary>The file the tool worked on: <c>detail.path</c>, else the <c>path</c> / <c>file_path</c> argument.</summary>
    public string? Path => Result?.Detail?["path"]?.StringValue ?? Arguments["path"]?.StringValue ?? Arguments["file_path"]?.StringValue;

    /// <summary>One line describing the call: the command, the path, or the first string argument (by key).</summary>
    public string? Subject
    {
        get
        {
            if (Arguments["command"]?.StringValue is { } command) return command;
            if (Path is { } path) return path;
            if (Arguments.ObjectValue is { } fields)
                return fields.OrderBy(f => f.Key, StringComparer.Ordinal).Select(f => f.Value.StringValue).FirstOrDefault(v => v is not null);
            return null;
        }
    }

    /// <summary>Task the call started (<c>detail.task_id</c>), for tools that run in the background.</summary>
    public string? TaskId => Result?.Detail?["task_id"]?.StringValue;

    /// <summary>Set for <c>sessions_list</c> and <c>session_send</c> calls.</summary>
    public LocalSessionBusCall? SessionBus => LocalSessionBusCall.From(this);

    /// <summary>The kind of step this call is in a collapsed group; null when it needs its own row.</summary>
    public LocalStepKind? StepKind
    {
        get
        {
            if (Name is null || LocalStepKinds.Of(Name) is not { } kind) return null;
            // A result with a diff changed a file: it gets its diff card.
            if (!string.IsNullOrEmpty(Diff)) return null;
            return kind;
        }
    }

    /// <summary>It changes files: consecutive ones share one card.</summary>
    public bool IsEdit => !string.IsNullOrEmpty(Diff) || (Name is not null && EditTools.Contains(Name));

    private static readonly HashSet<string> EditTools = new(StringComparer.Ordinal)
        { "edit", "write", "apply_patch", "multi_edit", "edit_file", "write_file", "create_file" };

    /// <summary>Claude Code says every 30 seconds that a long call still runs, under an id of its own.</summary>
    public static bool IsHeartbeat(string callId) => callId.Contains("-heartbeat-", StringComparison.Ordinal);

    /// <summary>The <c>connect_browser</c> tool asks the user to connect a browser: the transcript draws a card.</summary>
    public bool AsksToConnectBrowser => Result?.Detail?["connect_browser"]?.BoolValue == true;

    /// <summary>The result reported a failure (an error, a denial, or the daemon stopping first).</summary>
    public bool HasFailed => Result is { } r && r.Status != LocalToolStatus.Ok && r.Status != LocalToolStatus.Unknown;
}

public enum LocalSessionBusDelivery { Pending, Delivered, Queued, Subscribed, Failed }

/// <summary>A call of the session bus tools, read for a readable row title.</summary>
public abstract record LocalSessionBusCall
{
    public const string ListTool = "sessions_list";
    public const string SendTool = "session_send";

    /// <summary><c>Count</c> is the number of sessions listed, null until the result arrives.</summary>
    public sealed record List(int? Count) : LocalSessionBusCall;

    /// <summary><c>Title</c> is the target's title from the result, null until it arrives.</summary>
    public sealed record Send(string To, string? Title, LocalSessionBusDelivery Delivery, string? Message) : LocalSessionBusCall;

    public static LocalSessionBusCall? From(LocalToolCallEntry call)
    {
        switch (call.Name)
        {
            case ListTool:
                int? count = call.Result is { } r
                    ? r.Detail?["sessions"]?.ArrayValue is { } sessions ? sessions.Count : r.Status == LocalToolStatus.Ok ? 0 : null
                    : null;
                return new List(count);
            case SendTool:
                var detail = call.Result?.Detail;
                var to = detail?["to"]?.StringValue ?? call.Arguments["to"]?.StringValue ?? "";
                var message = call.Arguments["message"]?.StringValue is { Length: > 0 } m ? m : null;
                LocalSessionBusDelivery delivery;
                if (call.Result is null) delivery = LocalSessionBusDelivery.Pending;
                else if (call.Result.Status != LocalToolStatus.Ok) delivery = LocalSessionBusDelivery.Failed;
                else delivery = call.Result.Detail?["delivery"]?.StringValue switch
                {
                    "pending" => LocalSessionBusDelivery.Pending,
                    "delivered" => LocalSessionBusDelivery.Delivered,
                    "queued" => LocalSessionBusDelivery.Queued,
                    "subscribed" => LocalSessionBusDelivery.Subscribed,
                    "failed" => LocalSessionBusDelivery.Failed,
                    _ => LocalSessionBusDelivery.Delivered,
                };
                return new Send(to, detail?["to_title"]?.StringValue, delivery, message);
            default:
                return null;
        }
    }
}

/// <summary>An approval card, pending until <c>Decision</c> is set.</summary>
public sealed record LocalApprovalEntry(string TurnId, LocalApproval Approval, LocalDecision? Decision = null, LocalMessageSource? DecidedBy = null)
{
    /// <summary>The note the person wrote with a rejection (<c>approval_resolved.feedback</c>), for the card to show; null when none.</summary>
    public string? Feedback { get; init; }

    public bool IsPending => Decision is null;
}

/// <summary>What a transcript row shows.</summary>
public abstract record LocalTranscriptKind
{
    public sealed record Message(LocalMessageSource Source, string Text) : LocalTranscriptKind;
    public sealed record Assistant(string TurnId, string Text) : LocalTranscriptKind;
    public sealed record Reasoning(string TurnId, string Text) : LocalTranscriptKind;
    public sealed record Tool(LocalToolCallEntry Call) : LocalTranscriptKind;
    public sealed record Approval(LocalApprovalEntry Entry) : LocalTranscriptKind;
    /// <summary>End of a turn, with the recap box when the agent wrote one.</summary>
    public sealed record TurnFinished(string TurnId, LocalTurnOutcome Outcome, LocalWrapUp? WrapUp, LocalUsage Usage) : LocalTranscriptKind;
    /// <summary>The step list of one turn, where the turn first wrote it, updated in place.</summary>
    public sealed record Plan(LocalTodoList List) : LocalTranscriptKind;
    /// <summary>History up to <c>ThroughSeq</c> is summarized for the model.</summary>
    public sealed record Compacted(long ThroughSeq, string Summary) : LocalTranscriptKind;
    public sealed record TaskNote(string TaskId, string Text) : LocalTranscriptKind;
    /// <summary>The user took files back to an earlier point.</summary>
    public sealed record FilesRestored(LocalFilesRestored Restored) : LocalTranscriptKind;
    public sealed record Error(string MessageText) : LocalTranscriptKind;
    /// <summary>
    /// What the main agent had streamed of an answer when its turn stopped before the answer was
    /// written (interrupted, failed, or the local service died mid-turn). The daemon logs an answer
    /// only once it is complete, so without this row the text the reader was reading vanished.
    /// Kept by the client only: a transcript read again from the daemon does not have it.
    /// </summary>
    public sealed record PartialAnswer(string TurnId, string Text, LocalTurnOutcome Outcome) : LocalTranscriptKind;
}

/// <summary>One row of a session's transcript. <c>Id</c> is the seq of the event that created it.</summary>
public sealed record LocalTranscriptItem(long Seq, long At, ValueList<string> AgentPath, LocalTranscriptKind Kind,
    LocalMessageExtras? Extras = null, long? TurnStartedAt = null)
{
    public long Id => Seq;

    /// <summary>How long the turn of a TurnFinished row took, null when its start is unknown.</summary>
    public long? TurnDuration => Kind is LocalTranscriptKind.TurnFinished && TurnStartedAt is { } start && At >= start ? At - start : null;

    /// <summary>True when a subagent, not the session's main agent, produced the row.</summary>
    public bool IsFromSubagent => AgentPath.Count > 1;

    /// <summary>The kind of step this row is in a collapsed group; null for rows shown on their own.</summary>
    public LocalStepKind? StepKind => Kind switch
    {
        LocalTranscriptKind.Reasoning => LocalStepKind.Thought,
        LocalTranscriptKind.Tool t => t.Call.StepKind,
        LocalTranscriptKind.Message { Source.Kind: LocalMessageSourceKind.Session } m =>
            LocalBackgroundResult.Parse(m.Text) is null ? LocalStepKind.Message : null,
        LocalTranscriptKind.TaskNote => LocalStepKind.Task,
        _ => null,
    };

    /// <summary>The session that sent this row's message and its title then, for a message step.</summary>
    public (string Id, string? Title)? MessageSender =>
        Kind is LocalTranscriptKind.Message { Source: { Kind: LocalMessageSourceKind.Session } source } ? (source.SessionId!, source.Title) : null;

    /// <summary>The turn of a reasoning or tool row.</summary>
    internal string? StepTurnId => Kind switch
    {
        LocalTranscriptKind.Reasoning r => r.TurnId,
        LocalTranscriptKind.Tool t => t.Call.TurnId,
        _ => null,
    };
}

/// <summary>What the main agent streams right now.</summary>
public enum LocalLivePhase { Waiting, Thinking, Writing }

/// <summary>Identifies a live stream: one step of one agent on one channel.</summary>
public readonly record struct LocalLiveStreamKey(string TurnId, ValueList<string> AgentPath, LocalStreamChannel Channel);

/// <summary>
/// Text of a step that is still streaming, merged from <c>stream.delta</c>. <see cref="SettledLength"/>
/// (UTF-16 units) is the leading part that ends where Markdown blocks cannot run on into what
/// follows, so it renders the same on its own and only the rest is parsed again as deltas arrive.
/// </summary>
public sealed class LocalLiveStream
{
    private readonly StringBuilder _text = new();
    private string? _cached;
    private LiveMarkdownSplitter _splitter = new();

    public LocalLiveStream(LocalLiveStreamKey key, string text)
    {
        Key = key;
        Append(text);
    }

    public LocalLiveStreamKey Key { get; internal set; }
    public LocalLiveStreamKey Id => Key;
    public string Text => _cached ??= _text.ToString();
    public int Length => _text.Length;
    public int SettledLength { get; private set; }

    public string SettledText => Text[..SettledLength];
    public string UnsettledText => Text[SettledLength..];

    /// <summary>
    /// <paramref name="length"/> characters from <paramref name="start"/>, copied out of the buffer
    /// without materializing the whole text. Views that follow a stream read only what arrived since
    /// they last looked: reading <see cref="Text"/> on every frame copies the whole answer each time
    /// (a large answer is a large-object-heap string per frame).
    /// </summary>
    public string Slice(int start, int length)
    {
        if (length <= 0) return "";
        if (_cached is not null) return _cached.Substring(start, length);
        return _text.ToString(start, length);
    }

    /// <summary>At most the last <paramref name="max"/> characters (live reasoning previews only show the end).</summary>
    public string Tail(int max) => _text.Length <= max ? Text : Slice(_text.Length - max, max);

    public void Append(string delta)
    {
        if (delta.Length == 0) return;
        _text.Append(delta);
        _cached = null;
        if (_splitter.Advance(_text, SettledLength) is { } settled) SettledLength = settled;
    }

    internal LocalLiveStream Clone()
    {
        var copy = new LocalLiveStream(Key, "");
        copy._text.Append(_text);
        copy._splitter = _splitter.Clone();
        copy.SettledLength = SettledLength;
        return copy;
    }
}

/// <summary>
/// Finds where streaming Markdown can be cut so parse(prefix) + parse(rest) equals parse(whole):
/// at the start of a line that follows a blank line, outside a code fence, not indented and not a
/// list item, with something other than blank lines before it. Scans each complete line once.
/// </summary>
internal sealed class LiveMarkdownSplitter
{
    /// <summary>Unsettled text shorter than this is re-parsed as a whole rather than moving the cut.</summary>
    public const int MinimumTail = 2048;

    private int _scanned;
    private int _searched;
    private char _fenceChar;
    private int _fenceCount;
    private bool _blankBefore;
    private bool _sawContent;
    private int _candidate;
    private bool _disabled;

    public LiveMarkdownSplitter Clone() => (LiveMarkdownSplitter)MemberwiseClone();

    /// <summary>Classifies the lines completed since the last call; returns a new settled length when the cut moves.</summary>
    public int? Advance(StringBuilder text, int settled)
    {
        if (_disabled) return null;
        var start = _scanned;
        var index = Math.Max(_scanned, _searched);
        var count = text.Length;
        while (index < count)
        {
            if (text[index] == '\n')
            {
                var line = text.ToString(start, index - start);
                _scanned = index + 1;
                if (line.Contains('\r') || line.Contains('\t'))
                {
                    _disabled = true;
                    _searched = count;
                    return null;
                }
                Classify(line, start);
                start = index + 1;
            }
            index++;
        }
        _searched = count;
        if (_candidate <= settled || count - settled <= MinimumTail) return null;
        return _candidate;
    }

    private void Classify(string line, int offset)
    {
        var trimmed = line.Trim(' ');
        if (_fenceCount > 0)
        {
            if (trimmed.Length >= _fenceCount && trimmed.All(c => c == _fenceChar)) _fenceCount = 0;
            _blankBefore = false;
            return;
        }
        if (trimmed.Length == 0)
        {
            _blankBefore = true;
            return;
        }
        if (_blankBefore && _sawContent && line[0] != ' ' && !IsListItem(line)) _candidate = offset;
        _blankBefore = false;
        _sawContent = true;
        (_fenceChar, _fenceCount) = FenceOpening(trimmed);
        // An indented fence may belong to a list item, which the parser can end before the fence closes.
        if (_fenceCount > 0 && line[0] == ' ') _disabled = true;
    }

    private static (char, int) FenceOpening(string trimmed)
    {
        foreach (var character in "`~")
        {
            var run = 0;
            while (run < trimmed.Length && trimmed[run] == character) run++;
            if (run < 3) continue;
            if (character == '`' && trimmed.AsSpan(run).Contains('`')) return ('\0', 0);
            return (character, run);
        }
        return ('\0', 0);
    }

    private static bool IsListItem(string line)
    {
        if (line.Length == 0) return false;
        var first = line[0];
        if (first is '-' or '*' or '+') return line.Length > 1 && line[1] == ' ';
        var digits = 0;
        while (digits < line.Length && char.IsAsciiDigit(line[digits])) digits++;
        if (digits == 0) return false;
        return digits + 1 < line.Length && (line[digits] == '.' || line[digits] == ')') && line[digits + 1] == ' ';
    }
}

/// <summary>When one step of a step list started and finished, from the times of the step-list events.</summary>
public sealed record LocalTodoStepTiming(long? StartedAt = null, long? FinishedAt = null);

/// <summary>The step list of a turn, with how long each step took.</summary>
public sealed record LocalTodoList(string TurnId, ValueList<string> AgentPath, ValueList<LocalTodoItem> Items, ValueList<LocalTodoStepTiming> Timings,
    long FirstAt = 0, long? EndedAt = null)
{
    public LocalTodoList(string turnId, ValueList<string> agentPath, ValueList<LocalTodoItem> items)
        : this(turnId, agentPath, items, Enumerable.Repeat(new LocalTodoStepTiming(), items.Count).ToValueList()) { }

    public int CompletedCount => Items.Count(i => i.Status == LocalTodoStatus.Completed);

    /// <summary>
    /// How long step <paramref name="index"/> took: start to completion for a finished step, start
    /// to <paramref name="now"/> (or the turn's end) for the step in progress, null for a pending step.
    /// </summary>
    public long? Duration(int index, long now)
    {
        if (index < 0 || index >= Items.Count || index >= Timings.Count || Timings[index].StartedAt is not { } start) return null;
        return Items[index].Status switch
        {
            LocalTodoStatus.Completed => Timings[index].FinishedAt is { } end ? Math.Max(0, end - start) : null,
            LocalTodoStatus.InProgress => Math.Max(0, (EndedAt ?? now) - start),
            _ => null,
        };
    }

    /// <summary>True while a step is in progress and the turn has not ended.</summary>
    public bool IsTicking => EndedAt is null && Items.Any(i => i.Status == LocalTodoStatus.InProgress);

    /// <summary>
    /// The list after a step-list event at <paramref name="at"/>. Steps are matched to the previous
    /// list by text; a step keeps the time it was first seen in progress (within one turn) and the
    /// time it was first seen completed. A step completed without having been seen in progress is
    /// timed from the completion of the steps before it, or from the turn's first step-list event.
    /// </summary>
    public static LocalTodoList Next(LocalTodoList? previous, string turnId, ValueList<string> agentPath, ValueList<LocalTodoItem> items, long at)
    {
        var sameTurn = previous is not null && previous.TurnId == turnId && previous.AgentPath == agentPath;
        var firstAt = sameTurn ? previous!.FirstAt : at;
        var earlier = new Dictionary<string, Queue<int>>(StringComparer.Ordinal);
        if (previous is not null)
            for (var i = 0; i < previous.Items.Count; i++)
            {
                if (!earlier.TryGetValue(previous.Items[i].Content, out var queue)) earlier[previous.Items[i].Content] = queue = new Queue<int>();
                queue.Enqueue(i);
            }
        var timings = new List<LocalTodoStepTiming>(items.Count);
        long? lastFinish = null;
        foreach (var item in items)
        {
            (LocalTodoStatus Status, LocalTodoStepTiming Timing)? before = null;
            if (previous is not null && earlier.TryGetValue(item.Content, out var indexes) && indexes.Count > 0)
            {
                var index = indexes.Dequeue();
                before = (previous.Items[index].Status, index < previous.Timings.Count ? previous.Timings[index] : new LocalTodoStepTiming());
            }
            var timing = new LocalTodoStepTiming();
            switch (item.Status)
            {
                case LocalTodoStatus.InProgress:
                    timing = sameTurn && before is { Status: LocalTodoStatus.InProgress, Timing.StartedAt: { } start }
                        ? new LocalTodoStepTiming(start)
                        : new LocalTodoStepTiming(at);
                    break;
                case LocalTodoStatus.Completed:
                    if (before is { Status: LocalTodoStatus.Completed } b && b.Timing.FinishedAt is not null)
                        timing = b.Timing;
                    else if (sameTurn && before is { Status: LocalTodoStatus.InProgress, Timing.StartedAt: { } begun })
                        timing = new LocalTodoStepTiming(begun, at);
                    else
                        timing = new LocalTodoStepTiming(Math.Min(at, Math.Max(lastFinish ?? firstAt, firstAt)), at);
                    break;
            }
            if (timing.FinishedAt is { } finish) lastFinish = Math.Max(lastFinish ?? finish, finish);
            timings.Add(timing);
        }
        return new LocalTodoList(turnId, agentPath, items, timings, firstAt, sameTurn ? previous!.EndedAt : null);
    }
}

/// <summary>A file change taken from a tool result's diff, for the Changes pane.</summary>
public sealed record LocalFileChange(string CallId, string Path, string Diff, long Seq)
{
    public string Id => CallId;

    /// <summary>Added and removed line counts of the diff.</summary>
    public (int Added, int Removed) Stats
    {
        get
        {
            int added = 0, removed = 0;
            foreach (var line in Diff.Split('\n'))
            {
                if (line.StartsWith("+++", StringComparison.Ordinal) || line.StartsWith("---", StringComparison.Ordinal)) continue;
                if (line.StartsWith('+')) added++;
                else if (line.StartsWith('-')) removed++;
            }
            return (added, removed);
        }
    }
}
