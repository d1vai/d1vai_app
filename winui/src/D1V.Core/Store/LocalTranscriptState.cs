using System.ComponentModel;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Store;

/// <summary>
/// One session's transcript, observed on its own: a delta or event in one session invalidates only
/// the views of that session. Approvals and the recap are copied out and only change when they do,
/// so the system integrations are not invalidated by streaming text.
/// </summary>
/// <remarks>
/// Lives on the store's dispatcher thread. Changes are announced once per store flush:
/// <see cref="EventsChanged"/> when rows changed (read <see cref="Items"/>, <see cref="Segments"/>,
/// <see cref="Changes"/>), <see cref="LiveChanged"/> when live text changed (read
/// <see cref="Transcript"/>.<c>Live</c>), and <see cref="PropertyChanged"/> for each property below.
/// </remarks>
public sealed class LocalTranscriptState : INotifyPropertyChanged
{
    private LocalTranscript _storage;
    private bool _eventsDirty;
    private bool _liveDirty;
    private readonly HashSet<string> _changed = [];

    internal LocalTranscriptState(string sessionId) => _storage = new LocalTranscript(sessionId);

    public string SessionId => _storage.SessionId;

    /// <summary>The first read of the session's log has finished (or failed): until then the rows are not the session's yet.</summary>
    public bool IsLoaded { get; private set; }

    /// <summary>Why the first read of the session failed (Retry is offered); null otherwise.</summary>
    public string? LoadError { get; private set; }

    internal void SetLoadError(string? message)
    {
        if (LoadError == message) return;
        LoadError = message;
        _changed.Add(nameof(LoadError));
        EventsChangedNow();
    }

    /// <summary>Why the last read of an earlier page failed; null otherwise.</summary>
    public string? EarlierError { get; private set; }

    internal void MarkLoaded()
    {
        if (IsLoaded) return;
        IsLoaded = true;
        EventsChangedNow();
    }

    /// <summary>Where a tail page began (see <see cref="LocalTranscript.Begin"/>).</summary>
    internal void Begin(long fromSeq, bool hasEarlier)
    {
        _storage.Begin(fromSeq, hasEarlier);
        EventsChangedNow();
    }

    internal void EndEarlier()
    {
        _storage.EndEarlier();
        EarlierError = null;
        EventsChangedNow();
    }

    internal void FailEarlier(string? message)
    {
        if (EarlierError == message) return;
        EarlierError = message;
        EventsChangedNow();
    }

    /// <summary>Puts an earlier page of the log (oldest first, ending just before what is loaded) in front.</summary>
    internal void Prepend(IReadOnlyList<LocalEvent> page, bool hasEarlier)
    {
        if (_storage.Prepending(page, hasEarlier) is not { } rebuilt) return;
        _storage = rebuilt;
        EarlierError = null;
        EventsChangedNow();
        RefreshDerived();
    }

    internal bool CloseApproval(string approvalId)
    {
        if (!_storage.CloseApproval(approvalId)) return false;
        EventsChangedNow();
        RefreshDerived();
        return true;
    }

    private void EventsChangedNow()
    {
        EventsVersion++;
        _eventsDirty = true;
        _changed.Add(nameof(EventsVersion));
    }

    /// <summary>Bumped when events change the transcript.</summary>
    public int EventsVersion { get; private set; }

    /// <summary>Bumped when live text changes (also by events, which can end live text).</summary>
    public int LiveVersion { get; private set; }

    /// <summary>The whole transcript, mutated in place; changes with every event and every delta.</summary>
    public LocalTranscript Transcript => _storage;

    /// <summary>The rows only.</summary>
    public IReadOnlyList<LocalTranscriptItem> Items => _storage.Items;

    /// <summary>The rows as shown, with quiet steps grouped.</summary>
    public IReadOnlyList<LocalTranscriptSegment> Segments => _storage.Segments;

    /// <summary>File edits, newest first.</summary>
    public IReadOnlyList<LocalFileChange> Changes => _storage.Changes;

    public IReadOnlyList<LocalApprovalEntry> PendingApprovals { get; private set; } = [];
    public LocalWrapUp? LatestWrapUp { get; private set; }

    /// <summary>The main agent's turn in progress, observed apart from the live text.</summary>
    public string? RunningTurnId { get; private set; }

    public event PropertyChangedEventHandler? PropertyChanged;
    public event EventHandler? EventsChanged;
    public event EventHandler? LiveChanged;

    /// <summary>Applies events in place (no copy of the rows) and refreshes the derived values.</summary>
    internal void Apply(IEnumerable<LocalEvent> events)
    {
        var before = _storage.LastSeq;
        foreach (var e in events) _storage.Apply(e);
        if (_storage.LastSeq == before) return;
        // An event can also end live text (the step it streamed is complete).
        EventsVersion++;
        LiveVersion++;
        _eventsDirty = _liveDirty = true;
        _changed.Add(nameof(EventsVersion));
        _changed.Add(nameof(LiveVersion));
        RefreshDerived();
    }

    /// <summary>For tests: makes the reducer throw for the events it matches (stands in for a reducer bug).</summary>
    internal Func<LocalEvent, bool>? FaultForTests { get; set; }

    /// <summary>
    /// Applies events, failing as a whole: when the reducer throws, the rows may be half-applied, so
    /// the caller resets the transcript (<see cref="Reset"/>) and reads it again from the daemon.
    /// </summary>
    internal void ApplyChecked(IReadOnlyList<LocalEvent> events)
    {
        if (FaultForTests is { } fault)
            foreach (var e in events)
                if (fault(e)) throw new InvalidOperationException($"reducer fault at seq {e.Seq}");
        Apply(events);
    }

    /// <summary>Empties the transcript (it is read again from the daemon) and announces the change.</summary>
    internal void Reset()
    {
        _storage.Reset();
        EventsVersion++;
        LiveVersion++;
        _eventsDirty = _liveDirty = true;
        _changed.Add(nameof(EventsVersion));
        _changed.Add(nameof(LiveVersion));
        RefreshDerived();
    }

    internal void Apply(LocalStreamDelta delta)
    {
        if (delta.SessionId != _storage.SessionId || delta.Text.Length == 0) return;
        _storage.Apply(delta);
        LiveVersion++;
        _liveDirty = true;
        _changed.Add(nameof(LiveVersion));
        // The first delta of a turn can start it before `turn_started` arrives.
        if (_storage.RunningTurnId != RunningTurnId) { RunningTurnId = _storage.RunningTurnId; _changed.Add(nameof(RunningTurnId)); }
    }

    /// <summary>
    /// Ends a turn the daemon no longer runs (it stopped mid-turn and never wrote the turn's end):
    /// the live text and the working indicator go, and the rows get the interrupted notice.
    /// </summary>
    internal bool EndOrphanedTurn(bool daemonStopped = false)
    {
        if (!_storage.EndOrphanedTurn(daemonStopped)) return false;
        EventsVersion++;
        LiveVersion++;
        _eventsDirty = _liveDirty = true;
        _changed.Add(nameof(EventsVersion));
        _changed.Add(nameof(LiveVersion));
        RefreshDerived();
        return true;
    }

    /// <summary>Handlers attached to this state's events (tests: a closed page leaves none behind).</summary>
    public int ObserverCount =>
        (PropertyChanged?.GetInvocationList().Length ?? 0) + (EventsChanged?.GetInvocationList().Length ?? 0) + (LiveChanged?.GetInvocationList().Length ?? 0);

    internal void SetLiveSnapshot(string text)
    {
        _storage.SetLiveSnapshot(text);
        LiveVersion++;
        _liveDirty = true;
        _changed.Add(nameof(LiveVersion));
        if (_storage.RunningTurnId != RunningTurnId) { RunningTurnId = _storage.RunningTurnId; _changed.Add(nameof(RunningTurnId)); }
    }

    private void RefreshDerived()
    {
        var approvals = _storage.PendingApprovals;
        if (!approvals.SequenceEqual(PendingApprovals)) { PendingApprovals = approvals; _changed.Add(nameof(PendingApprovals)); }
        var wrapUp = _storage.LatestWrapUp;
        if (wrapUp != LatestWrapUp) { LatestWrapUp = wrapUp; _changed.Add(nameof(LatestWrapUp)); }
        if (_storage.RunningTurnId != RunningTurnId) { RunningTurnId = _storage.RunningTurnId; _changed.Add(nameof(RunningTurnId)); }
    }

    /// <summary>True when something changed since the last <see cref="Publish"/>.</summary>
    internal bool IsDirty => _changed.Count > 0;

    /// <summary>Announces what changed since the last call.</summary>
    internal void Publish()
    {
        if (_changed.Count == 0) return;
        var names = _changed.ToArray();
        _changed.Clear();
        var events = _eventsDirty;
        var live = _liveDirty;
        _eventsDirty = _liveDirty = false;
        foreach (var name in names) PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
        if (events) EventsChanged?.Invoke(this, EventArgs.Empty);
        if (live) LiveChanged?.Invoke(this, EventArgs.Empty);
    }
}

/// <summary>The fields of a session changed locally and not yet settled by their <c>sessions.update</c>.</summary>
internal sealed class LocalPendingSessionEdit(LocalSessionInfo daemon, LocalSessionInfo local)
{
    internal enum Field { Title, Emoji, Preset, Provider, Model, Effort }

    /// <summary>The latest copy from the daemon: what a failed field goes back to.</summary>
    public LocalSessionInfo Daemon { get; set; } = daemon;

    /// <summary>The session as last changed here.</summary>
    public LocalSessionInfo Local { get; set; } = local;

    /// <summary>Each pending field and the update that last set it.</summary>
    public Dictionary<Field, int> Generations { get; } = [];

    public bool IsEmpty => Generations.Count == 0;

    public static IEnumerable<Field> Sent(LocalSessionsUpdateParams p)
    {
        if (p.Title is not null) yield return Field.Title;
        if (p.Emoji is not null) yield return Field.Emoji;
        if (p.Preset is not null) yield return Field.Preset;
        if (p.Provider is not null) yield return Field.Provider;
        if (p.Model is not null) yield return Field.Model;
        if (p.Effort is not null) yield return Field.Effort;
    }

    public static bool Matches(Field field, LocalSessionInfo a, LocalSessionInfo b) => field switch
    {
        Field.Title => a.Title == b.Title && a.TitleSource == b.TitleSource,
        Field.Emoji => a.Emoji == b.Emoji,
        Field.Preset => a.Preset == b.Preset,
        Field.Provider => a.Provider == b.Provider,
        Field.Model => a.Model == b.Model,
        _ => a.Effort == b.Effort,
    };

    public static LocalSessionInfo Copy(Field field, LocalSessionInfo source, LocalSessionInfo target) => field switch
    {
        Field.Title => target with { Title = source.Title, TitleSource = source.TitleSource },
        Field.Emoji => target with { Emoji = source.Emoji },
        Field.Preset => target with { Preset = source.Preset },
        Field.Provider => target with { Provider = source.Provider },
        Field.Model => target with { Model = source.Model },
        _ => target with { Effort = source.Effort },
    };

    /// <summary><paramref name="session"/> with the pending fields' local values. A field the daemon's copy already has stops being pending.</summary>
    public LocalSessionInfo Overlay(LocalSessionInfo session)
    {
        var shown = session;
        foreach (var field in Generations.Keys.ToArray())
        {
            if (Matches(field, session, Local)) Generations.Remove(field);
            else shown = Copy(field, Local, shown);
        }
        return shown;
    }
}
