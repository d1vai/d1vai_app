using D1V.Core.Localization;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using D1V.Core.Composer;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Workbench;

namespace D1V.Workbench.Conversation;

/// <summary>
/// The conversation page of one session: its rows as slots for a virtualizing list, the follow
/// state of the scroller, and every action of the rows. Lives on the store's dispatcher (the UI
/// thread). Core batches notifications once per frame (LocalAgentStore's flush), so the rows are
/// rebuilt at most once per frame however many deltas arrive; live text only re-maps the tail.
/// </summary>
public sealed class ConversationViewModel : INotifyPropertyChanged, IDisposable
{
    private readonly LocalAgentStore _store;
    private readonly LocalTranscriptState _state;
    private readonly AnswerSpeaker? _speaker;
    private List<ConversationRow> _itemRows = [];
    private int _lastEventsVersion = -1;
    private long? _forkingSeq;
    private bool _busy;
    private bool _startingPlan;
    private bool _disposed;
    private bool _attached;
    private readonly HashSet<string> _pendingInFlight = new(StringComparer.Ordinal);
    private long _lastSeqSeen;
    private int _pendingCount;
    private LocalLivePhase _phase;
    private long? _firstSeq;
    private bool _browserSupported = true;

    public ConversationViewModel(LocalAgentStore store, string sessionId, ComposerCenter? center = null, AnswerSpeaker? speaker = null, bool compact = false)
    {
        IsCompact = compact;
        _store = store;
        SessionId = sessionId;
        Center = center ?? ComposerCenter.Shared;
        _speaker = speaker;
        _state = store.TranscriptState(sessionId);
        store.Open(sessionId);
        Attach();
        // The daemon's method list, so the first rows already leave out what it cannot do.
        Center.NoteConnection(store.Connection);
        Refresh();
        _lastSeqSeen = _state.Transcript.LastSeq;
        _pendingCount = _store.PendingMessagesFor(sessionId).Count;
    }

    /// <summary>
    /// Listens to the session's events, the store, the composer center and the speaker again (the
    /// view is back on screen) and catches up. A detached model is referenced by nothing long-lived,
    /// so a page that is never shown again is collected.
    /// </summary>
    public void Attach()
    {
        if (_disposed || _attached) return;
        _attached = true;
        _state.EventsChanged += OnEventsChanged;
        _state.LiveChanged += OnLiveChanged;
        _store.PropertyChanged += OnStoreChanged;
        _store.WorkingChanged += OnWorkingChanged;
        _store.Browser.PropertyChanged += OnBrowserChanged;
        Center.PropertyChanged += OnCenterChanged;
        if (_speaker is not null) _speaker.Changed += OnSpeakerChanged;
        if (MapCount > 0)
        {
            Refresh();
            _lastSeqSeen = _state.Transcript.LastSeq;
            _pendingCount = _store.PendingMessagesFor(SessionId).Count;
        }
    }

    /// <summary>Stops listening (the view left the screen); <see cref="Attach"/> resumes.</summary>
    public void Detach()
    {
        if (!_attached) return;
        _attached = false;
        _state.EventsChanged -= OnEventsChanged;
        _state.LiveChanged -= OnLiveChanged;
        _store.PropertyChanged -= OnStoreChanged;
        _store.WorkingChanged -= OnWorkingChanged;
        _store.Browser.PropertyChanged -= OnBrowserChanged;
        Center.PropertyChanged -= OnCenterChanged;
        if (_speaker is not null) _speaker.Changed -= OnSpeakerChanged;
    }

    /// <summary>Whether the model listens to the store (its view is on screen).</summary>
    public bool IsAttached => _attached;

    public string SessionId { get; }
    public ComposerCenter Center { get; }
    public LocalAgentStore Store => _store;
    public LocalTranscriptState State => _state;
    public AnswerSpeaker? Speaker => _speaker;

    /// <summary>The rows, for the list's ItemsSource. Changes are inserts, removes and in-place slot updates.</summary>
    public ObservableCollection<RowSlot> Rows { get; } = [];

    public TranscriptFollow Follow { get; } = new();

    public LocalSessionInfo? Session => _store.Session(SessionId);
    public bool IsWorking => _store.IsWorking(SessionId);
    public bool IsConnected => _store.Connection.IsConnected;
    /// <summary>Nothing to show, and that is known: before the first read of the log nothing is said.</summary>
    public bool IsEmpty => _state.IsLoaded && _state.Items.Count == 0 && _state.Transcript.Live.Count == 0;

    /// <summary>The first read of the session is still on its way.</summary>
    public bool IsLoading => !_state.IsLoaded;
    /// <summary>Why the first read failed, when it did (Retry reads it again).</summary>
    public string? LoadError => _state.IsLoaded ? null : _state.LoadError;
    public void RetryLoad() => _store.Open(SessionId);

    /// <summary>The side chat's form: no turn actions, no rewind or fork.</summary>
    public bool IsCompact { get; }

    public bool HasEarlier => _state.Transcript.HasEarlier;

    /// <summary>Reads the page before the rows held (the reader reached the top).</summary>
    public Task LoadEarlierAsync() => _store.LoadEarlierAsync(SessionId);

    /// <summary>Rows are about to be added above the first one, then were: the view keeps the reader's place.</summary>
    public event Action? RowsPrepending;
    public event Action? RowsPrepended;

    /// <summary>A fork, rewind or edit is in flight: those actions wait.</summary>
    public bool Busy
    {
        get => _busy;
        private set
        {
            if (_busy == value) return;
            _busy = value;
            Refresh();
        }
    }

    /// <summary>How long the last rebuild took (perf counters for the long transcript and streaming checks).</summary>
    public TimeSpan LastMapTime { get; private set; }
    public int MapCount { get; private set; }
    public int TailMapCount { get; private set; }
    /// <summary>Time spent mapping rows on the UI thread since the model was made.</summary>
    public TimeSpan TotalMapTime { get; private set; }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The view should scroll to the end (following, and something new arrived).</summary>
    public event Action? ScrollToEndRequested;

    /// <summary>A new answer of the main agent finished: its text, for Narrator.</summary>
    public event Action<string>? AnswerArrived;

    /// <summary>A new approval waits.</summary>
    public event Action<LocalApprovalEntry>? ApprovalArrived;

    /// <summary>An action failed: the message to show (the composer shows it).</summary>
    public event Action<string>? ActionFailed;

    // MARK: Rows

    public ConversationContext Context() => new(
        SessionId, Session, Center.Supports, IsWorking, IsConnected,
        id => _store.Session(id), text => Center.TypedCommand(text, SessionId),
        Busy, _speaker?.Speaking is { } key && key.SessionId == SessionId ? key.Seq : null, _forkingSeq,
        SpeechAvailable: _speaker is not null, Compact: IsCompact, BrowserSupported: _store.Browser.IsSupported,
        StartingPlan: _startingPlan);

    /// <summary>Re-maps every row (events arrived, or something the rows depend on changed).</summary>
    public void Refresh()
    {
        if (_disposed) return;
        var clock = Stopwatch.StartNew();
        var context = Context();
        _itemRows = ConversationRowMapper.MapItems(_state.Transcript, context);
        if (_state.Transcript.HasEarlier) _itemRows.Insert(0, new EarlierRow(ConversationRowMapper.EarlierKey, _state.EarlierError));
        _phase = _state.Transcript.LivePhase;
        _lastEventsVersion = _state.EventsVersion;
        var tail = ConversationRowMapper.MapTail(_state.Transcript, _store.PendingMessagesFor(SessionId), context);
        var all = new List<ConversationRow>(_itemRows.Count + tail.Count);
        all.AddRange(_itemRows);
        all.AddRange(tail);
        var first = _state.Items.Count > 0 ? _state.Items[0].Seq : (long?)null;
        var prepends = first is { } now && _firstSeq is { } before && now < before;
        _firstSeq = first;
        if (prepends) RowsPrepending?.Invoke();
        RowDiff.Apply(Rows, all);
        if (prepends) RowsPrepended?.Invoke();
        MapCount++;
        LastMapTime = clock.Elapsed;
        TotalMapTime += LastMapTime;
        OnPropertyChanged(nameof(IsEmpty));
        OnPropertyChanged(nameof(LoadError));
    }

    /// <summary>Re-maps only the rows after the items (live text, status line, pending messages).</summary>
    public void RefreshTail()
    {
        if (_disposed) return;
        // The running group's line follows what streams, thought or answer.
        if (_lastEventsVersion != _state.EventsVersion || _phase != _state.Transcript.LivePhase)
        {
            Refresh();
            return;
        }
        var clock = Stopwatch.StartNew();
        var tail = ConversationRowMapper.MapTail(_state.Transcript, _store.PendingMessagesFor(SessionId), Context());
        RowDiff.Apply(Rows, tail, _itemRows.Count);
        TailMapCount++;
        LastMapTime = clock.Elapsed;
        TotalMapTime += LastMapTime;
        OnPropertyChanged(nameof(IsEmpty));
    }

    private void OnEventsChanged(object? sender, EventArgs e)
    {
        var items = _state.Items;
        var before = _lastSeqSeen;
        Refresh();
        _lastSeqSeen = _state.Transcript.LastSeq;
        // The reader's own message brings the end back (a new one: not rows added above an old one).
        if (items.Count > 0 && items[^1].Seq > before && items[^1].Kind is LocalTranscriptKind.Message { Source.Kind: LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser })
            Follow.Resume();
        AnnounceNew(items, before);
        if (Follow.IsFollowing) ScrollToEndRequested?.Invoke();
    }

    private void AnnounceNew(IReadOnlyList<LocalTranscriptItem> items, long after)
    {
        if (after == 0) return; // the first load is history, not news
        for (var i = items.Count - 1; i >= 0 && items[i].Seq > after; i--)
        {
            var item = items[i];
            if (item.IsFromSubagent) continue;
            if (item.Kind is LocalTranscriptKind.TurnFinished)
            {
                var text = LocalTurnAnswer.Text(item.Seq, items);
                if (text.Length > 0) AnswerArrived?.Invoke(text);
            }
            else if (item.Kind is LocalTranscriptKind.Approval { Entry.IsPending: true } approval)
            {
                ApprovalArrived?.Invoke(approval.Entry);
            }
        }
    }

    private void OnLiveChanged(object? sender, EventArgs e)
    {
        RefreshTail();
        if (Follow.IsFollowing) ScrollToEndRequested?.Invoke();
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(LocalAgentStore.PendingMessages):
                var count = _store.PendingMessagesFor(SessionId).Count;
                // A message queued just now: the reader wants to see it.
                if (count > _pendingCount) Follow.Resume();
                _pendingCount = count;
                RefreshTail();
                if (Follow.IsFollowing) ScrollToEndRequested?.Invoke();
                break;
            case nameof(LocalAgentStore.Connection):
                Center.NoteConnection(_store.Connection);
                Refresh();
                OnPropertyChanged(nameof(IsConnected));
                OnPropertyChanged(nameof(IsWorking));
                break;
            case nameof(LocalAgentStore.Sessions):
            case nameof(LocalAgentStore.InboxSupported):
                Refresh();
                OnPropertyChanged(nameof(IsWorking));
                break;
        }
    }

    // A turn that died with the daemon changes neither the session list nor the connection.
    private void OnWorkingChanged(string sessionId)
    {
        if (sessionId != SessionId) return;
        Refresh();
        OnPropertyChanged(nameof(IsWorking));
    }

    private void OnCenterChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ComposerCenter.Unsupported)) Refresh();
    }

    private void OnSpeakerChanged() => Refresh();

    private void OnBrowserChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (_browserSupported == _store.Browser.IsSupported) return;
        _browserSupported = _store.Browser.IsSupported;
        Refresh();
    }

    /// <summary>The reader asked for the latest row.</summary>
    public void JumpToLatest()
    {
        Follow.Resume();
        ScrollToEndRequested?.Invoke();
    }

    // MARK: Answer actions

    /// <summary>What the main agent wrote in the turn ending at <paramref name="endSeq"/> (Copy, Read aloud).</summary>
    public string AnswerText(long endSeq) => LocalTurnAnswer.Text(endSeq, _state.Items);

    public void ToggleReadAloud(long endSeq)
    {
        if (_speaker is null) return;
        _speaker.Toggle(new AnswerSpeaker.Key(SessionId, endSeq), AnswerText(endSeq));
    }

    public void AskInSideChat() => Center.StartSideChat(SessionId);

    /// <summary>Forks the session through <paramref name="throughSeq"/> and selects the fork.</summary>
    public async Task ForkAsync(long throughSeq, bool fromAnswer)
    {
        if (Busy || !IsConnected) return;
        if (fromAnswer) _forkingSeq = throughSeq;
        Busy = true;
        try
        {
            await _store.ForkSessionAsync(SessionId, throughSeq);
        }
        catch (Exception error)
        {
            Center.NoteFailure(error, LocalMethod.SessionsFork);
            Fail(LocalAgentStore.Message(error));
        }
        finally
        {
            _forkingSeq = null;
            Busy = false;
        }
    }

    /// <summary>
    /// Retry on the interrupted-turn notice: sends the user's last message again (the turn it
    /// started died with the local service). Nothing while disconnected or while a turn runs.
    /// </summary>
    public bool Retry(InterruptedRow row) => row.CanRetry && Retry(row.RetryText);

    /// <summary>Retry on a failed turn's end: sends the message that started it again.</summary>
    public bool Retry(TurnEndRow row) => row.CanRetry && Retry(row.RetryText);

    private bool Retry(string? text)
    {
        if (string.IsNullOrWhiteSpace(text) || !IsConnected || IsWorking) return false;
        Follow.Resume();
        _store.Send(text, SessionId);
        return true;
    }

    /// <summary>Sends a wrap-up's suggested reply.</summary>
    public void SendQuickReply(string text) => _store.Send(text, SessionId);

    private readonly HashSet<string> _responded = [];

    /// <summary>
    /// Answers an approval, only while the store still has it pending: a card drawn from an older
    /// state (already decided elsewhere, from a toast, after a rebuild, or a second click) sends
    /// nothing. False when nothing was sent.
    /// </summary>
    public bool Respond(LocalApprovalEntry entry, LocalDecision decision, string? note)
    {
        var id = entry.Approval.Id;
        if (!IsConnected || _responded.Contains(id)) return false;
        if (!_store.TranscriptState(SessionId).PendingApprovals.Any(a => a.Approval.Id == id)) return false;
        _responded.Add(id);
        _ = SendResponseAsync(entry, decision, note);
        return true;
    }

    private async Task SendResponseAsync(LocalApprovalEntry entry, LocalDecision decision, string? note)
    {
        // Not taken (connection lost, an error): the card may be answered again.
        if (!await _store.RespondAsync(entry.Approval, SessionId, decision, note)) _responded.Remove(entry.Approval.Id);
    }

    // MARK: Plan actions

    /// <summary>Start Working: ends planning and tells the agent to carry out the plan, once however often it is pressed.</summary>
    public async Task StartPlanAsync()
    {
        if (_startingPlan || !IsConnected || IsWorking || Session is not { Plan: true }) return;
        _startingPlan = true;
        Follow.Resume();
        Refresh();
        try
        {
            await _store.CarryOutPlanAsync(SessionId);
        }
        catch (Exception error)
        {
            Center.State(SessionId, _store).Error = LocalAgentStore.Message(error);
        }
        finally
        {
            _startingPlan = false;
            Refresh();
        }
    }

    /// <summary>Change the Plan: the message field takes the focus; nothing is sent.</summary>
    public void ChangePlan() => Center.State(SessionId, _store).RequestFocus();

    // MARK: User message actions

    /// <summary>Whether this daemon may restore files; false once it said it does not know the preview.</summary>
    public bool RestoresFiles => Center.Supports(LocalMethod.SessionsRewindPreview);

    /// <summary>Asks the daemon what going back to before this message would do to files.</summary>
    public async Task<RewindFiles> CheckRewindFilesAsync(UserMessageRow row)
    {
        if (!RestoresFiles) return new RewindFiles.Unsupported();
        try
        {
            return new RewindFiles.Known((await _store.PreviewRewindAsync(SessionId, row.Item.Seq - 1)).Files);
        }
        catch (Exception error)
        {
            if (Center.NoteFailure(error, LocalMethod.SessionsRewindPreview)) return new RewindFiles.Unsupported();
            return new RewindFiles.Failed(LocalAgentStore.Message(error));
        }
    }

    /// <summary>A daemon that ignored the request for files rewound the conversation only: say so.</summary>
    private void NoteIgnoredFiles(LocalRewindScope scope, LocalFileRestoreReport? report)
    {
        if (scope.IncludesFiles() && report is null)
            Center.State(SessionId, _store).Error = L.T("Only the conversation went back. This version of the local agent cannot restore files.");
    }

    /// <summary>Puts the files back as they were just before the restore at <paramref name="seq"/>; the conversation stays.</summary>
    public async Task<bool> UndoFileRestoreAsync(long seq)
    {
        if (Busy || seq <= 0 || IsWorking || !IsConnected) return false;
        Busy = true;
        try
        {
            await _store.RewindSessionAsync(SessionId, seq - 1, LocalRewindScope.Files);
            return true;
        }
        catch (Exception error)
        {
            Center.State(SessionId, _store).Error = LocalAgentStore.Message(error);
            return false;
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>
    /// Rewinds to just before the message (after the view's confirmation): the conversation, the files
    /// the agent changed, or both. A rewound conversation puts the message back in the composer, before any draft.
    /// </summary>
    public async Task<bool> RewindAsync(UserMessageRow row, LocalRewindScope scope = LocalRewindScope.Conversation)
    {
        if (Busy || !row.Actions.ShowsRewind || !row.Actions.RewindEnabled || !IsConnected) return false;
        var composer = Center.State(SessionId, _store);
        Busy = true;
        try
        {
            var model = new UserMessageActionsModel(row.Item, Session, Center.Supports, _state.Items, IsWorking, IsConnected);
            var report = await _store.RewindSessionAsync(SessionId, model.RewindThroughSeq, scope);
            if (scope.IncludesConversation()) composer.RestoreCancelled(model.RestoredDraft(row.Text));
            NoteIgnoredFiles(scope, report);
            return true;
        }
        catch (Exception error)
        {
            Center.NoteFailure(error, LocalMethod.SessionsRewind);
            composer.Error = LocalAgentStore.Message(error);
            Fail(composer.Error);
            return false;
        }
        finally
        {
            Busy = false;
        }
    }

    /// <summary>Whether Save is enabled for an in-place edit of <paramref name="row"/> with <paramref name="draft"/>.</summary>
    public bool CanSaveEdit(UserMessageRow row, string draft) =>
        row.Actions.EditEnabled && MessageEdit.CanSave(draft, row.Item.Extras, Busy, IsWorking, IsConnected);

    /// <summary>
    /// Saves an in-place edit: rewinds to before the message, then sends the edited text as the
    /// newest message. Returns the error to show in the editor (null on success, the editor closes).
    /// If the send fails after the rewind, the text goes to the composer so nothing is lost.
    /// </summary>
    public async Task<string?> SaveEditAsync(UserMessageRow row, string draft, LocalRewindScope scope = LocalRewindScope.Conversation)
    {
        if (!CanSaveEdit(row, draft) || MessageEdit.Plan(row.Item, draft) is not { } plan) return null;
        Busy = true;
        try
        {
            try
            {
                NoteIgnoredFiles(scope, await _store.RewindSessionAsync(SessionId, plan.RewindThroughSeq, scope));
            }
            catch (Exception error)
            {
                // A daemon without sessions.rewind: the editor closes (Edit is gone from the row
                // now) and the composer says why, as the Mac app does.
                if (Center.NoteFailure(error, LocalMethod.SessionsRewind))
                {
                    var composer = Center.State(SessionId, _store);
                    composer.Error = LocalAgentStore.Message(error);
                    Fail(composer.Error);
                    return null;
                }
                return LocalAgentStore.Message(error);
            }
            Follow.Resume();
            try
            {
                await _store.SendMessageAsync(new LocalSessionsSendParams(SessionId, plan.Text, LocalDelivery.Queue, plan.Attachments, plan.Mentions));
            }
            catch (Exception error)
            {
                var composer = Center.State(SessionId, _store);
                composer.RestoreCancelled(plan.Fallback);
                composer.Error = LocalAgentStore.Message(error);
            }
            return null;
        }
        finally
        {
            Busy = false;
        }
    }

    // MARK: Pending messages

    /// <summary>"Send now": the running turn reads it before its next step.</summary>
    public async Task SendNowAsync(PendingRow row)
    {
        if (!row.SendNowEnabled) return;
        // A double click sends one request.
        if (!_pendingInFlight.Add(row.Entry.Id)) return;
        try
        {
            // Taken already: it is on its way anyway, nothing to say.
            _ = await _store.PromotePendingAsync(row.Entry.Id, SessionId);
        }
        catch (Exception error)
        {
            Center.NoteFailure(error, LocalMethod.InboxPromote);
            var composer = Center.State(SessionId, _store);
            composer.Error = LocalAgentStore.Message(error);
        }
        finally
        {
            _pendingInFlight.Remove(row.Entry.Id);
        }
    }

    /// <summary>"Cancel and edit": takes the message back into the composer (before a draft), or says it is too late.</summary>
    public async Task CancelAndEditAsync(PendingRow row)
    {
        if (!row.CancelEnabled) return;
        // A double click takes the message back once (the second would say "too late").
        if (!_pendingInFlight.Add(row.Entry.Id)) return;
        var composer = Center.State(SessionId, _store);
        try
        {
            switch (await _store.CancelPendingAsync(row.Entry.Id, SessionId))
            {
                case LocalPendingOutcome.Done(var cancelled):
                    composer.RestoreCancelled(cancelled);
                    break;
                default:
                    composer.Show(new ComposerNotice(PendingMessageRowModel.TooLateToEdit, SessionId, "info.circle"));
                    break;
            }
        }
        catch (Exception error)
        {
            Center.NoteFailure(error, LocalMethod.InboxCancel);
            composer.Error = LocalAgentStore.Message(error);
        }
        finally
        {
            _pendingInFlight.Remove(row.Entry.Id);
        }
    }

    private void Fail(string? message)
    {
        if (!string.IsNullOrEmpty(message)) ActionFailed?.Invoke(message);
    }

    private void OnPropertyChanged(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// <summary>Raised once when the page is closed for good (its view lets go of its rows).</summary>
    public event Action? Disposed;

    public void Dispose()
    {
        if (_disposed) return;
        Detach();
        _disposed = true;
        Disposed?.Invoke();
        Disposed = null;
    }
}
