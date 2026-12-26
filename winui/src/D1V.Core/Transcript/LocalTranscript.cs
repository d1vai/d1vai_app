using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Transcript;

/// <summary>
/// A session's transcript, reduced from its event log and live deltas (port of LocalTranscript.swift).
///
/// Events are applied in seq order exactly once: duplicates are dropped, and an event that arrives
/// ahead of a gap waits until the gap is filled. Unknown event types advance <see cref="LastSeq"/>
/// without adding a row.
///
/// A <c>rewound</c> event takes the transcript back to how it was right after its <c>throughSeq</c>:
/// the rows after it go (a tail cut) and every change later events made to earlier rows, and to the
/// running turn, step list and turn starts, is undone from a log of those changes. So applying the
/// log live and replaying it from the start give the same transcript. Appends and rewinds cost the
/// size of what changes, not of the transcript.
/// </summary>
public sealed class LocalTranscript
{
    /// <summary>Largest number of out-of-order events kept while waiting for a gap to fill.</summary>
    public const int MaxBuffered = 2000;

    private readonly List<LocalTranscriptItem> _items = [];
    private readonly List<LocalTranscriptSegment> _segments = [];
    private readonly List<LocalLiveStream> _live = [];
    private Dictionary<long, LocalEvent> _buffered = [];
    private readonly Dictionary<string, int> _toolRows = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> _approvalRows = new(StringComparer.Ordinal);
    private readonly SortedSet<int> _pendingApprovalRows = [];
    private readonly SortedSet<int> _diffRows = [];
    private readonly Dictionary<string, int> _planRows = new(StringComparer.Ordinal);
    private readonly Dictionary<string, long> _turnStarts = new(StringComparer.Ordinal);
    private readonly List<Undo> _undoLog = [];

    /// <summary>A change an event made to state that existed before it. <c>Seq</c> is the event's.</summary>
    private abstract record Undo(long Seq)
    {
        public sealed record Row(long Seq, int Index, LocalTranscriptKind Kind) : Undo(Seq);
        public sealed record TurnStart(long Seq, string TurnId) : Undo(Seq);
        public sealed record Running(long Seq, string? TurnId, long? StartedAt) : Undo(Seq);
        public sealed record Todo(long Seq, LocalTodoList? List) : Undo(Seq);
    }

    public LocalTranscript(string sessionId) => SessionId = sessionId;

    public string SessionId { get; }

    /// <summary>Highest seq applied; every seq up to it has been applied.</summary>
    public long LastSeq { get; private set; }

    public IReadOnlyList<LocalTranscriptItem> Items => _items;

    /// <summary>Items as shown: single rows, and runs of quiet steps collapsed into groups. Kept up to date as rows are appended.</summary>
    public IReadOnlyList<LocalTranscriptSegment> Segments => _segments;

    /// <summary>The latest step list, of any turn.</summary>
    public LocalTodoList? Todo { get; private set; }

    /// <summary>The main agent's turn in progress.</summary>
    public string? RunningTurnId { get; private set; }

    /// <summary>When the running turn started, null when unknown (a turn first seen through a delta).</summary>
    public long? RunningTurnStartedAt { get; private set; }

    /// <summary>Text still streaming, in the order the streams started.</summary>
    public IReadOnlyList<LocalLiveStream> Live => _live;

    /// <summary>Events of types this client does not know.</summary>
    public int UnknownEventCount { get; private set; }

    /// <summary>
    /// A main-agent turn that was still running here when the daemon said the session had stopped
    /// without ever finishing it (the local service was killed or restarted mid-turn). Set by
    /// <see cref="EndOrphanedTurn"/>; the page shows a notice with Retry instead of a spinner that
    /// never ends. Cleared when a new turn starts, the user writes again, or the turn's own
    /// <c>turn_finished</c> turns up after all.
    /// </summary>
    public LocalInterruptedTurn? InterruptedTurn { get; private set; }

    /// <summary>
    /// Forgets everything: the store rebuilds a transcript from <c>events.list</c> after its reducer
    /// failed part-way through a batch (the rows may be half-applied).
    /// </summary>
    public void Reset()
    {
        _items.Clear();
        _segments.Clear();
        _live.Clear();
        _buffered = [];
        _toolRows.Clear();
        _approvalRows.Clear();
        _pendingApprovalRows.Clear();
        _diffRows.Clear();
        _planRows.Clear();
        _turnStarts.Clear();
        _undoLog.Clear();
        LastSeq = 0;
        Todo = null;
        RunningTurnId = null;
        RunningTurnStartedAt = null;
        UnknownEventCount = 0;
        InterruptedTurn = null;
        HasEarlier = false;
        FirstHeldSeq = null;
        _heldLog.Clear();
    }

    // MARK: Partial logs (a session opens at its latest turns)

    /// <summary>Older events exist than those held; they are loaded when asked for.</summary>
    public bool HasEarlier { get; private set; }

    /// <summary>Seq of the first event held, when the log does not start at 1.</summary>
    public long? FirstHeldSeq { get; private set; }

    /// <summary>The events applied since <see cref="Begin"/>, so an earlier page can be put in front (only while some are not loaded).</summary>
    private readonly List<LocalEvent> _heldLog = [];

    /// <summary>Starts an empty transcript at <paramref name="fromSeq"/> (the first event of a tail page) instead of at 1.</summary>
    public void Begin(long fromSeq, bool hasEarlier)
    {
        if (_items.Count > 0 || LastSeq != 0 || fromSeq <= 1) return;
        LastSeq = fromSeq - 1;
        FirstHeldSeq = fromSeq;
        HasEarlier = hasEarlier;
        // Events that arrived before the page and now follow on from it.
        _buffered = _buffered.Where(kv => kv.Key > LastSeq).ToDictionary(kv => kv.Key, kv => kv.Value);
        DrainBuffered();
    }

    /// <summary>Nothing older is left to load.</summary>
    public void EndEarlier()
    {
        HasEarlier = false;
        _heldLog.Clear();
    }

    /// <summary>
    /// This transcript with <paramref name="page"/> (oldest first, ending right before the first
    /// event held) in front, rebuilt from the page and the events held; null when the page does
    /// not join up. Text still streaming carries over.
    /// </summary>
    public LocalTranscript? Prepending(IReadOnlyList<LocalEvent> page, bool hasEarlier)
    {
        if (!HasEarlier || page.Count == 0 || FirstHeldSeq is not { } held || page[^1].Seq + 1 != held) return null;
        var rebuilt = new LocalTranscript(SessionId);
        rebuilt.Begin(page[0].Seq, hasEarlier);
        rebuilt.Apply(page);
        rebuilt.Apply(_heldLog);
        if (rebuilt.LastSeq != LastSeq) return null;
        rebuilt._live.AddRange(_live);
        rebuilt.InterruptedTurn = InterruptedTurn;
        foreach (var kv in _buffered) rebuilt._buffered[kv.Key] = kv.Value;
        return rebuilt;
    }

    private void DrainBuffered()
    {
        while (_buffered.Remove(LastSeq + 1, out var next))
        {
            if (HasEarlier) _heldLog.Add(next);
            Reduce(next);
            LastSeq = next.Seq;
        }
    }

    /// <summary>What the main agent streams right now.</summary>
    public LocalLivePhase LivePhase
    {
        get
        {
            var phase = LocalLivePhase.Waiting;
            foreach (var stream in _live)
            {
                if (stream.Key.AgentPath.Count > 1) continue;
                if (stream.Key.Channel == LocalStreamChannel.Text) return LocalLivePhase.Writing;
                if (stream.Key.Channel == LocalStreamChannel.Reasoning) phase = LocalLivePhase.Thinking;
            }
            return phase;
        }
    }

    /// <summary>
    /// Closes an approval card the daemon says is no longer waiting (answered elsewhere, or the
    /// daemon restarted while it waited). The card stays as a record, answered as unavailable.
    /// </summary>
    public bool CloseApproval(string approvalId)
    {
        if (!_approvalRows.TryGetValue(approvalId, out var row) ||
            _items[row].Kind is not LocalTranscriptKind.Approval { Entry.IsPending: true } approval) return false;
        Update(row, new LocalTranscriptKind.Approval(approval.Entry with { Decision = LocalDecision.Unavailable }), _items[row].Seq);
        _pendingApprovalRows.Remove(row);
        return true;
    }

    /// <summary>True when something here says the main agent is still working: a running turn or live text.</summary>
    public bool LooksBusy => RunningTurnId is not null || _live.Count > 0;

    /// <summary>
    /// The daemon says the session is not working and every event it has was applied, yet this
    /// transcript still has a running turn or live text: the turn died with the daemon and its
    /// <c>turn_finished</c> will never come. Ends it here (live text, running turn) and remembers it
    /// as interrupted. Approvals and questions that waited in the dead turn are closed as
    /// unavailable; with <paramref name="daemonStopped"/> (the session is <c>interrupted</c>) also
    /// when no turn is left running here. Returns false when there was nothing to end.
    /// </summary>
    public bool EndOrphanedTurn(bool daemonStopped = false)
    {
        var closed = false;
        if (daemonStopped || LooksBusy)
            foreach (var approval in PendingApprovals.ToArray()) closed |= CloseApproval(approval.Approval.Id);
        if (!LooksBusy) return closed;
        var turnId = RunningTurnId ?? _live.Select(l => l.Key.TurnId).FirstOrDefault(t => t.Length > 0) ?? "";
        // What had streamed stays, marked as interrupted, before the notice.
        KeepPartialAnswer(turnId, LastSeq, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), LocalTurnOutcome.Interrupted);
        // Not logged for rewinds: a rewind is refused while a turn runs, and nothing after this
        // point is the turn's.
        _live.Clear();
        RunningTurnId = null;
        RunningTurnStartedAt = null;
        InterruptedTurn = new LocalInterruptedTurn(turnId, LastSeq, LastUserMessage());
        return true;
    }

    /// <summary>The text of the main agent's last user message (what Retry sends again), null when there is none.</summary>
    private string? LastUserMessage() => RetryMessage(_items, _items.Count);

    /// <summary>
    /// The user's message that started the turn ending before <paramref name="end"/>: the main
    /// agent's last user message, unless a main-agent turn finished after it. That message was
    /// answered already; the turn that died was started by something else (a background task's
    /// notification), or its message never reached the daemon's history (a message queued behind
    /// another turn when d1vd was killed). Sending the older one again would repeat the wrong
    /// message, so there is nothing to retry.
    /// </summary>
    public static string? RetryMessage(IReadOnlyList<LocalTranscriptItem> items, int end)
    {
        // Asked for a turn's end that newer turns follow (also one that never got its own end):
        // that turn is history, and sending its message again would repeat an old request.
        if (end >= 0 && end < items.Count && items[end].Kind is LocalTranscriptKind.TurnFinished)
            for (var i = end + 1; i < items.Count; i++)
                if (!items[i].IsFromSubagent && items[i].Kind is LocalTranscriptKind.Message or LocalTranscriptKind.Assistant
                        or LocalTranscriptKind.Tool or LocalTranscriptKind.Approval or LocalTranscriptKind.PartialAnswer
                        or LocalTranscriptKind.TurnFinished)
                    return null;
        for (var i = Math.Min(end, items.Count) - 1; i >= 0; i--)
        {
            if (items[i].IsFromSubagent) continue;
            switch (items[i].Kind)
            {
                case LocalTranscriptKind.Message { Source.Kind: LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser } m:
                    return string.IsNullOrWhiteSpace(m.Text) ? null : m.Text;
                case LocalTranscriptKind.TurnFinished:
                    return null;
            }
        }
        return null;
    }

    /// <summary>A deep copy (the Swift type is a value type; tests and the store copy it).</summary>
    public LocalTranscript Clone()
    {
        var copy = new LocalTranscript(SessionId)
        {
            LastSeq = LastSeq,
            Todo = Todo,
            RunningTurnId = RunningTurnId,
            RunningTurnStartedAt = RunningTurnStartedAt,
            UnknownEventCount = UnknownEventCount,
            InterruptedTurn = InterruptedTurn,
            _buffered = new Dictionary<long, LocalEvent>(_buffered),
        };
        copy._items.AddRange(_items);
        copy._segments.AddRange(_segments);
        copy._live.AddRange(_live.Select(l => l.Clone()));
        foreach (var kv in _toolRows) copy._toolRows[kv.Key] = kv.Value;
        foreach (var kv in _approvalRows) copy._approvalRows[kv.Key] = kv.Value;
        copy._pendingApprovalRows.UnionWith(_pendingApprovalRows);
        copy._diffRows.UnionWith(_diffRows);
        foreach (var kv in _planRows) copy._planRows[kv.Key] = kv.Value;
        foreach (var kv in _turnStarts) copy._turnStarts[kv.Key] = kv.Value;
        copy._undoLog.AddRange(_undoLog);
        copy._heldLog.AddRange(_heldLog);
        copy.HasEarlier = HasEarlier;
        copy.FirstHeldSeq = FirstHeldSeq;
        return copy;
    }

    /// <summary>
    /// Same state as <paramref name="other"/>: rows, segments, step list, running turn, live text,
    /// buffered events. (The Swift type's == ; the private indexes follow from the rows.)
    /// </summary>
    public bool SameAs(LocalTranscript other) =>
        SessionId == other.SessionId && LastSeq == other.LastSeq && UnknownEventCount == other.UnknownEventCount &&
        RunningTurnId == other.RunningTurnId && RunningTurnStartedAt == other.RunningTurnStartedAt && Equals(Todo, other.Todo) &&
        Equals(InterruptedTurn, other.InterruptedTurn) &&
        _items.SequenceEqual(other._items) && _segments.SequenceEqual(other._segments) &&
        _buffered.Keys.Order().SequenceEqual(other._buffered.Keys.Order()) &&
        _live.Count == other._live.Count &&
        _live.Zip(other._live).All(p => p.First.Key == p.Second.Key && p.First.Text == p.Second.Text && p.First.SettledLength == p.Second.SettledLength);

    /// <summary>True when the rows end with a step group of the running turn: that group shows the turn's progress itself.</summary>
    public bool EndsWithLiveStepGroup
    {
        get
        {
            if (RunningTurnId is null || _segments.Count == 0) return false;
            var last = _segments[^1];
            if (!last.IsStepGroup || last.End != _items.Count) return false;
            // A group that opens with another session's message belongs to the turn that answers it.
            if (_items[last.Start].StepKind == LocalStepKind.Message) return true;
            // A background task's note has no turn: look at the last row that has one.
            for (var i = last.End - 1; i >= last.Start; i--)
                if (_items[i].StepTurnId is { } turn) return turn == RunningTurnId;
            return false;
        }
    }

    /// <summary>True while events are waiting for earlier ones; the store backfills with events.list.</summary>
    public bool HasGap => _buffered.Count > 0;

    /// <summary>Approvals not answered yet. Read from the rows that hold one, not from every row.</summary>
    public IReadOnlyList<LocalApprovalEntry> PendingApprovals =>
        _pendingApprovalRows.Select(row => _items[row].Kind is LocalTranscriptKind.Approval { Entry.IsPending: true } a ? a.Entry : null)
            .Where(e => e is not null).Select(e => e!).ToList();

    /// <summary>Diffs of file edits, newest first; a later edit of the same path comes first.</summary>
    public IReadOnlyList<LocalFileChange> Changes
    {
        get
        {
            var result = new List<LocalFileChange>();
            foreach (var row in _diffRows.Reverse())
            {
                var item = _items[row];
                if (item.Kind is LocalTranscriptKind.Tool { Call: var call } && call.Diff is { Length: > 0 } diff)
                    result.Add(new LocalFileChange(call.CallId, call.Path ?? call.Name ?? "", diff, item.Seq));
            }
            return result;
        }
    }

    /// <summary>The recap of the last finished turn, if it wrote one and no turn has started since.</summary>
    public LocalWrapUp? LatestWrapUp
    {
        get
        {
            if (RunningTurnId is not null) return null;
            for (var i = _items.Count - 1; i >= 0; i--)
            {
                switch (_items[i].Kind)
                {
                    case LocalTranscriptKind.TurnFinished finished: return finished.WrapUp;
                    case LocalTranscriptKind.Message: return null;
                }
            }
            return null;
        }
    }

    /// <summary>Notes the session received about one task.</summary>
    public IReadOnlyList<LocalTranscriptItem> Notes(string taskId) =>
        _items.Where(i => i.Kind is LocalTranscriptKind.TaskNote note && note.TaskId == taskId).ToList();

    // MARK: Events

    /// <summary>Applies one event. Returns false when it was a duplicate or had to wait for a gap.</summary>
    public bool Apply(LocalEvent e)
    {
        if (e.SessionId != SessionId || e.Seq <= LastSeq) return false;
        if (e.Seq != LastSeq + 1)
        {
            if (_buffered.Count < MaxBuffered) _buffered[e.Seq] = e;
            return false;
        }
        if (HasEarlier) _heldLog.Add(e);
        Reduce(e);
        LastSeq = e.Seq;
        if (_buffered.Count > 0)
        {
            DrainBuffered();
            if (_buffered.Keys.Any(k => k <= LastSeq))
                _buffered = _buffered.Where(kv => kv.Key > LastSeq).ToDictionary(kv => kv.Key, kv => kv.Value);
        }
        return true;
    }

    public void Apply(IEnumerable<LocalEvent> events)
    {
        foreach (var e in events) Apply(e);
    }

    private void Append(LocalEvent e, LocalTranscriptKind kind, LocalMessageExtras? extras = null)
    {
        _items.Add(new LocalTranscriptItem(e.Seq, e.At, e.AgentPath, kind, extras));
        LocalTranscriptSegment.Append(_items.Count - 1, _items, _segments);
    }

    /// <summary>
    /// Replaces a tool row's call in place. A call that changes its step kind (its name arrived
    /// late, or its result carries a diff) moves in or out of a group: the segments are rebuilt.
    /// </summary>
    private void ReplaceCall(int row, LocalToolCallEntry old, LocalToolCallEntry call, long seq)
    {
        _undoLog.Add(new Undo.Row(seq, row, _items[row].Kind));
        _items[row] = _items[row] with { Kind = new LocalTranscriptKind.Tool(call) };
        if (old.Name == call.Name && old.Diff == call.Diff) return;
        if ((old.StepKind is null) != (call.StepKind is null) || old.IsEdit != call.IsEdit) RebuildSegments();
    }

    private void RebuildSegments()
    {
        _segments.Clear();
        _segments.AddRange(LocalTranscriptSegment.Build(_items));
    }

    private static string PlanKey(string turnId, ValueList<string> agentPath) => turnId + "\u001F" + string.Join('/', agentPath);

    /// <summary>Notes the first time a turn is seen.</summary>
    private void NoteTurn(string turnId, long at, long seq)
    {
        if (_turnStarts.TryAdd(turnId, at)) _undoLog.Add(new Undo.TurnStart(seq, turnId));
    }

    /// <summary>Changes a row in place, remembering what it was.</summary>
    private void Update(int row, LocalTranscriptKind kind, long seq)
    {
        _undoLog.Add(new Undo.Row(seq, row, _items[row].Kind));
        _items[row] = _items[row] with { Kind = kind };
    }

    private void SetRunning(string? turnId, long? startedAt, long seq)
    {
        _undoLog.Add(new Undo.Running(seq, RunningTurnId, RunningTurnStartedAt));
        RunningTurnId = turnId;
        RunningTurnStartedAt = startedAt;
    }

    private void SetTodo(LocalTodoList? list, long seq)
    {
        _undoLog.Add(new Undo.Todo(seq, Todo));
        Todo = list;
    }

    /// <summary>
    /// Takes the transcript back to how it was right after event <paramref name="throughSeq"/>. Rows
    /// after it are cut, and the changes later events made to what is kept are undone newest first.
    /// </summary>
    private void Rewind(long throughSeq)
    {
        // Rows are in seq order: the first row after the point, by binary search.
        int low = 0, high = _items.Count;
        while (low < high)
        {
            var middle = (low + high) / 2;
            if (_items[middle].Seq <= throughSeq) low = middle + 1; else high = middle;
        }
        var kept = low;
        var restoredRows = new HashSet<int>();
        var regroup = false;
        while (_undoLog.Count > 0 && _undoLog[^1].Seq > throughSeq)
        {
            var last = _undoLog[^1];
            _undoLog.RemoveAt(_undoLog.Count - 1);
            switch (last)
            {
                case Undo.Row r:
                    if (r.Index >= kept) continue;
                    var before = LocalTranscriptSegment.KindOf(_items[r.Index]);
                    _items[r.Index] = _items[r.Index] with { Kind = r.Kind };
                    if (LocalTranscriptSegment.KindOf(_items[r.Index]) != before) regroup = true;
                    restoredRows.Add(r.Index);
                    break;
                case Undo.TurnStart t:
                    _turnStarts.Remove(t.TurnId);
                    break;
                case Undo.Running running:
                    RunningTurnId = running.TurnId;
                    RunningTurnStartedAt = running.StartedAt;
                    break;
                case Undo.Todo todo:
                    Todo = todo.List;
                    break;
            }
        }
        // Forget the indexes of the rows that go.
        for (var row = kept; row < _items.Count; row++)
        {
            _pendingApprovalRows.Remove(row);
            _diffRows.Remove(row);
            switch (_items[row].Kind)
            {
                case LocalTranscriptKind.Tool { Call: var call }:
                    if (_toolRows.TryGetValue(call.CallId, out var toolRow) && toolRow == row) _toolRows.Remove(call.CallId);
                    break;
                case LocalTranscriptKind.Approval { Entry: var entry }:
                    if (_approvalRows.TryGetValue(entry.Approval.Id, out var approvalRow) && approvalRow == row) _approvalRows.Remove(entry.Approval.Id);
                    break;
                case LocalTranscriptKind.Plan { List: var list }:
                    var key = PlanKey(list.TurnId, list.AgentPath);
                    if (_planRows.TryGetValue(key, out var planRow) && planRow == row) _planRows.Remove(key);
                    break;
            }
        }
        _items.RemoveRange(kept, _items.Count - kept);
        // The indexes of restored rows follow what they hold again.
        foreach (var row in restoredRows)
        {
            switch (_items[row].Kind)
            {
                case LocalTranscriptKind.Approval { Entry: var entry }:
                    if (entry.IsPending) _pendingApprovalRows.Add(row); else _pendingApprovalRows.Remove(row);
                    break;
                case LocalTranscriptKind.Tool { Call: var call }:
                    if (!string.IsNullOrEmpty(call.Diff)) _diffRows.Add(row); else _diffRows.Remove(row);
                    break;
            }
        }
        if (regroup)
        {
            RebuildSegments();
        }
        else
        {
            // Drop segments that start after the cut and shorten a group that runs across it.
            while (_segments.Count > 0 && _segments[^1].Start >= kept) _segments.RemoveAt(_segments.Count - 1);
            if (_segments.Count > 0 && _segments[^1].End > kept) _segments[^1] = _segments[^1] with { End = kept };
        }
        // Nothing streams after a rewind: the daemon refuses one while a turn runs.
        _live.Clear();
    }

    private void Reduce(LocalEvent e)
    {
        var isMain = !e.IsFromSubagent;
        if (InterruptedTurn is { } interrupted && isMain && EndsInterruption(e.Body, interrupted)) InterruptedTurn = null;
        switch (e.Body)
        {
            case LocalEventBody.TurnStarted or LocalEventBody.AssistantText or LocalEventBody.Reasoning or LocalEventBody.ToolCall
                or LocalEventBody.ToolResult or LocalEventBody.ApprovalRequested or LocalEventBody.Todo:
                NoteTurn(e.Body.TurnId!, e.At, e.Seq);
                break;
        }
        switch (e.Body)
        {
            // The note of a background task also wakes the session as a message: one row.
            case LocalEventBody.Message { Source.Kind: LocalMessageSourceKind.System } m
                when LocalBackgroundResult.Parse(m.Text) is null && m.Text.StartsWith("Background task \"", StringComparison.Ordinal)
                    && LocalTaskNote.Parse(m.Text) is { Title: not null }:
                AppendTaskNote(e, TaskIdIn(m.Text), m.Text);
                break;
            case LocalEventBody.Message m:
                Append(e, new LocalTranscriptKind.Message(m.Source, m.Text), m.Extras.IsEmpty ? null : m.Extras);
                break;
            case LocalEventBody.TurnStarted t:
                if (isMain) SetRunning(t.Turn, _turnStarts.TryGetValue(t.Turn, out var started) ? started : e.At, e.Seq);
                break;
            case LocalEventBody.AssistantText a:
                EndLive(a.Turn, e.AgentPath, LocalStreamChannel.Text);
                Append(e, new LocalTranscriptKind.Assistant(a.Turn, a.Text));
                break;
            case LocalEventBody.Reasoning r:
                EndLive(r.Turn, e.AgentPath, LocalStreamChannel.Reasoning);
                Append(e, new LocalTranscriptKind.Reasoning(r.Turn, r.Text));
                break;
            // Claude Code's heartbeats of long calls: logs written before the daemon left them out still hold them.
            case LocalEventBody.ToolCall beat when LocalToolCallEntry.IsHeartbeat(beat.CallId):
            case LocalEventBody.ToolResult ended when LocalToolCallEntry.IsHeartbeat(ended.CallId):
                break;
            case LocalEventBody.ToolCall call:
                if (_toolRows.TryGetValue(call.CallId, out var callRow) && _items[callRow].Kind is LocalTranscriptKind.Tool { Call: var oldCall })
                {
                    ReplaceCall(callRow, oldCall, oldCall with { Name = call.Name, Arguments = call.Arguments }, e.Seq);
                }
                else
                {
                    _toolRows[call.CallId] = _items.Count;
                    Append(e, new LocalTranscriptKind.Tool(new LocalToolCallEntry(call.CallId, call.Turn, call.Name, call.Arguments)));
                }
                break;
            case LocalEventBody.ToolStarted:
                // The call's row already shows it as running; the marker matters to the daemon's replay.
                break;
            case LocalEventBody.ToolResult result:
            {
                var outcome = new LocalToolCallEntry.Outcome(result.Status, result.Output, result.Detail);
                int row;
                if (_toolRows.TryGetValue(result.CallId, out var existing) && _items[existing].Kind is LocalTranscriptKind.Tool { Call: var old })
                {
                    row = existing;
                    ReplaceCall(row, old, old with { Result = outcome, FinishedAt = e.At }, e.Seq);
                }
                else
                {
                    row = _items.Count;
                    _toolRows[result.CallId] = row;
                    Append(e, new LocalTranscriptKind.Tool(new LocalToolCallEntry(result.CallId, result.Turn, null, JsonValue.Null, outcome, e.At)));
                }
                if (result.Detail?["diff"]?.StringValue is { Length: > 0 }) _diffRows.Add(row); else _diffRows.Remove(row);
                break;
            }
            case LocalEventBody.ApprovalRequested request:
                if (_approvalRows.TryGetValue(request.Approval.Id, out var approvalRow) &&
                    _items[approvalRow].Kind is LocalTranscriptKind.Approval { Entry: var entry })
                {
                    Update(approvalRow, new LocalTranscriptKind.Approval(entry with { Approval = request.Approval }), e.Seq);
                }
                else
                {
                    _approvalRows[request.Approval.Id] = _items.Count;
                    _pendingApprovalRows.Add(_items.Count);
                    Append(e, new LocalTranscriptKind.Approval(new LocalApprovalEntry(request.Turn, request.Approval)));
                }
                break;
            case LocalEventBody.ApprovalResolved resolved:
                if (_approvalRows.TryGetValue(resolved.ApprovalId, out var resolvedRow) &&
                    _items[resolvedRow].Kind is LocalTranscriptKind.Approval { Entry: var pending })
                {
                    Update(resolvedRow, new LocalTranscriptKind.Approval(pending with { Decision = resolved.Decision, DecidedBy = resolved.By, Feedback = resolved.Feedback }), e.Seq);
                    _pendingApprovalRows.Remove(resolvedRow);
                }
                break;
            case LocalEventBody.Todo todo:
            {
                var list = LocalTodoList.Next(Todo, todo.Turn, e.AgentPath, todo.Items, e.At);
                SetTodo(list, e.Seq);
                // One card per turn: the first list adds it, later ones update it in place.
                var key = PlanKey(todo.Turn, e.AgentPath);
                if (_planRows.TryGetValue(key, out var planRow) && _items[planRow].Kind is LocalTranscriptKind.Plan)
                {
                    Update(planRow, new LocalTranscriptKind.Plan(list), e.Seq);
                }
                else
                {
                    _planRows[key] = _items.Count;
                    Append(e, new LocalTranscriptKind.Plan(list));
                }
                break;
            }
            case LocalEventBody.Compacted compacted:
                Append(e, new LocalTranscriptKind.Compacted(compacted.ThroughSeq, compacted.Summary));
                break;
            case LocalEventBody.Rewound rewound:
                // No row: the undone part simply goes.
                Rewind(rewound.ThroughSeq);
                break;
            case LocalEventBody.FilesRestored restored:
                Append(e, new LocalTranscriptKind.FilesRestored(restored.Restored));
                break;
            case LocalEventBody.TaskNote note:
                // A subagent's report arrives twice: as this note and as the message that wakes the
                // parent. The message is the one shown (as a background-result row).
                if (LocalBackgroundResult.Parse(note.Text) is not null) break;
                AppendTaskNote(e, note.TaskId, note.Text);
                break;
            case LocalEventBody.TurnFinished finished:
            {
                // A turn that stopped mid-answer: the streamed part stays, marked, above the turn's end.
                if (isMain && finished.Outcome != LocalTurnOutcome.Completed)
                    KeepPartialAnswer(finished.Turn, e.Seq, e.At, finished.Outcome);
                _live.RemoveAll(l => l.Key.TurnId == finished.Turn && l.Key.AgentPath == e.AgentPath);
                if (isMain && (RunningTurnId == finished.Turn || RunningTurnId is null) && (RunningTurnId is not null || RunningTurnStartedAt is not null))
                    SetRunning(null, null, e.Seq);
                // The turn's step list stops counting.
                if (_planRows.TryGetValue(PlanKey(finished.Turn, e.AgentPath), out var planRow) &&
                    _items[planRow].Kind is LocalTranscriptKind.Plan { List: { EndedAt: null } list })
                {
                    var ended = list with { EndedAt = e.At };
                    Update(planRow, new LocalTranscriptKind.Plan(ended), e.Seq);
                    if (Todo?.TurnId == finished.Turn && Todo.AgentPath == e.AgentPath) SetTodo(ended, e.Seq);
                }
                Append(e, new LocalTranscriptKind.TurnFinished(finished.Turn, finished.Outcome, finished.WrapUp, finished.Usage));
                _items[^1] = _items[^1] with { TurnStartedAt = _turnStarts.TryGetValue(finished.Turn, out var start) ? start : null };
                break;
            }
            case LocalEventBody.Error error:
                // The error ends the turn: what had streamed stays above it.
                if (isMain && RunningTurnId is { } failing) KeepPartialAnswer(failing, e.Seq, e.At, LocalTurnOutcome.Failed);
                Append(e, new LocalTranscriptKind.Error(error.MessageText));
                break;
            case LocalEventBody.Unknown:
                UnknownEventCount++;
                break;
        }
    }

    /// <summary>Whether an event makes the interrupted-turn notice stale: a new turn, a new message from the user, a rewind, or the turn's own end.</summary>
    private static bool EndsInterruption(LocalEventBody body, LocalInterruptedTurn interrupted) => body switch
    {
        LocalEventBody.TurnStarted => true,
        LocalEventBody.Message { Source.Kind: LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser } => true,
        LocalEventBody.Rewound => true,
        LocalEventBody.TurnFinished finished => finished.Turn == interrupted.TurnId,
        _ => false,
    };

    private static string TaskIdIn(string text)
    {
        var head = text.Split('\n')[0];
        var at = head.IndexOf("\" (task_", StringComparison.Ordinal);
        var end = at < 0 ? -1 : head.IndexOf(')', at);
        return end < 0 ? "" : head[(at + 3)..end];
    }

    private void AppendTaskNote(LocalEvent e, string taskId, string text)
    {
        var shown = _items.TakeLast(400).Any(i => i.Kind is LocalTranscriptKind.TaskNote note && note.Text == text);
        if (!shown) Append(e, new LocalTranscriptKind.TaskNote(taskId, text));
    }

    /// <summary>
    /// Turns the main agent's live answer text of <paramref name="turnId"/> (or the turn-less snapshot
    /// read after a reconnect) into a <see cref="LocalTranscriptKind.PartialAnswer"/> row at
    /// <paramref name="seq"/>, and ends that stream. Nothing when no text streamed.
    /// </summary>
    private void KeepPartialAnswer(string turnId, long seq, long at, LocalTurnOutcome outcome)
    {
        var index = _live.FindIndex(l => l.Key.Channel == LocalStreamChannel.Text && l.Key.AgentPath.Count <= 1 &&
                                         (l.Key.TurnId == turnId || l.Key.TurnId.Length == 0));
        if (index < 0) return;
        var stream = _live[index];
        _live.RemoveAt(index);
        if (string.IsNullOrWhiteSpace(stream.Text)) return;
        var path = stream.Key.AgentPath.Count > 0 ? stream.Key.AgentPath : LocalEvent.MainPath;
        _items.Add(new LocalTranscriptItem(seq, at, path, new LocalTranscriptKind.PartialAnswer(turnId, stream.Text, outcome)));
        LocalTranscriptSegment.Append(_items.Count - 1, _items, _segments);
    }

    private void EndLive(string turnId, ValueList<string> agentPath, LocalStreamChannel channel)
    {
        var key = new LocalLiveStreamKey(turnId, agentPath, channel);
        _live.RemoveAll(l => l.Key == key);
        // A snapshot from sessions.get has no turn id; the step it belonged to is now complete.
        if (channel == LocalStreamChannel.Text && agentPath.Count <= 1)
            _live.RemoveAll(l => l.Key.TurnId.Length == 0 && l.Key.Channel == LocalStreamChannel.Text);
    }

    // MARK: Live text

    /// <summary>Appends a delta to the stream of its step.</summary>
    public void Apply(LocalStreamDelta delta)
    {
        if (delta.SessionId != SessionId || delta.Text.Length == 0) return;
        var key = new LocalLiveStreamKey(delta.TurnId, delta.AgentPath, delta.Channel);
        var index = _live.FindIndex(l => l.Key == key);
        if (index >= 0)
        {
            _live[index].Append(delta.Text);
        }
        else if (delta.Channel == LocalStreamChannel.Text && delta.AgentPath.Count <= 1 &&
                 (index = _live.FindIndex(l => l.Key.TurnId.Length == 0 && l.Key.Channel == LocalStreamChannel.Text)) >= 0)
        {
            // The snapshot read after a reconnect continues with this turn's deltas.
            _live[index].Key = key;
            _live[index].Append(delta.Text);
        }
        else
        {
            _live.Add(new LocalLiveStream(key, delta.Text));
        }
        if (delta.AgentPath.Count <= 1 && RunningTurnId is null)
        {
            // Text of a new turn: the daemon is working again.
            if (InterruptedTurn is { } interrupted && interrupted.TurnId != delta.TurnId) InterruptedTurn = null;
            RunningTurnId = delta.TurnId;
            RunningTurnStartedAt = _turnStarts.TryGetValue(delta.TurnId, out var start) ? start : null;
        }
    }

    /// <summary>
    /// Replaces the main agent's live text with sessions.get's <c>live_text</c> (after a reconnect,
    /// deltas sent while disconnected are lost).
    /// </summary>
    public void SetLiveSnapshot(string text)
    {
        var turnId = RunningTurnId ?? "";
        _live.RemoveAll(l => l.Key.Channel == LocalStreamChannel.Text && l.Key.AgentPath.Count <= 1);
        if (text.Length == 0) return;
        _live.Add(new LocalLiveStream(new LocalLiveStreamKey(turnId, LocalEvent.MainPath, LocalStreamChannel.Text), text));
    }
}

/// <summary>A turn that ended without a <c>turn_finished</c> because the daemon stopped mid-turn.</summary>
/// <param name="AfterSeq">The last seq applied when it was noticed (the notice sits after the rows up to it).</param>
/// <param name="RetryText">The user's last message, which Retry sends again; null when there is none.</param>
public sealed record LocalInterruptedTurn(string TurnId, long AfterSeq, string? RetryText);
