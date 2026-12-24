using System.ComponentModel;
using System.Diagnostics;
using D1V.Core.Client;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Transport;
using D1V.Core.Workbench;

namespace D1V.Core.Store;

/// <summary>How often the store applies notifications, and its other delays. Tests shorten them.</summary>
public sealed record LocalAgentStoreTiming
{
    public static readonly LocalAgentStoreTiming Default = new();

    /// <summary>Shortest time between two flushes: one display refresh. Deltas arrive up to a few hundred times a second; views only need them once per frame.</summary>
    public TimeSpan FlushInterval { get; init; } = TimeSpan.FromMilliseconds(16);

    /// <summary>While no window of the app is visible, nothing is drawn; updates are applied less often.</summary>
    public TimeSpan HiddenFlushInterval { get; init; } = TimeSpan.FromMilliseconds(100);

    /// <summary>How long a message sent to an idle session may stay pending before it shows as such.</summary>
    public TimeSpan PendingRevealDelay { get; init; } = TimeSpan.FromMilliseconds(600);

    /// <summary>How long a transcript gap may last before <c>events.list</c> fills it.</summary>
    public TimeSpan BackfillDelay { get; init; } = TimeSpan.FromMilliseconds(300);
    /// <summary>Before a failed first read of a session is tried again.</summary>
    public TimeSpan OpenRetryDelay { get; init; } = TimeSpan.FromMilliseconds(150);
    /// <summary>After connecting, before the recent sessions are read ahead.</summary>
    public TimeSpan PreloadDelay { get; init; } = TimeSpan.FromMilliseconds(450);

    public TimeProvider Time { get; init; } = TimeProvider.System;
}

/// <summary>Starts the daemon when it is not running (the Windows twin of LocalDaemonLauncher). Implemented by the app.</summary>
public interface ILocalDaemonLauncher
{
    /// <summary>Starts <c>d1vd</c> unless it already serves <paramref name="endpoint"/>. Throws with a sentence for the user when it cannot.</summary>
    Task EnsureRunningAsync(DaemonEndpoint endpoint, CancellationToken cancellationToken);
}

/// <summary>What became of a pending message the user acted on.</summary>
public abstract record LocalPendingOutcome
{
    public sealed record Done(LocalInboxEntry Entry) : LocalPendingOutcome;

    /// <summary>The session took it first: it is already sent.</summary>
    public sealed record AlreadySent : LocalPendingOutcome;

    public static readonly LocalPendingOutcome Sent = new AlreadySent();
}

/// <summary>
/// State of the local workbench and background-tasks page, fed by a <see cref="LocalClient"/>
/// (port of LocalAgentStore.swift).
/// </summary>
/// <remarks>
/// <para>Holds the session list, one transcript per opened session and the global task board. The
/// reducers it calls (<see cref="LocalTranscript"/>, <see cref="LocalSessionDirectory"/>,
/// <see cref="LocalTaskBoard"/>) are pure; this type only routes notifications to them and wraps
/// the client's calls for the views.</para>
/// <para>Thread model: the store lives on its <see cref="IUiDispatcher"/>'s thread (the UI thread in
/// the app), like Swift's main actor. Read it and call its members there; it raises
/// <see cref="PropertyChanged"/> there. Notifications from the daemon are queued on any thread
/// and applied together at most once per <see cref="LocalAgentStoreTiming.FlushInterval"/>, so
/// observers see one change per batch.</para>
/// </remarks>
public sealed partial class LocalAgentStore : INotifyPropertyChanged
{
    private readonly LocalClient _client;
    private readonly IUiDispatcher _ui;
    private readonly LocalAgentStoreTiming _timing;
    private readonly LaunchPolicy? _launchPolicy;
    private readonly PermissionPresetMemory _presetMemory;
    private readonly ModelChoiceMemory _modelMemory;

    private LocalConnectionState _connection = LocalConnectionState.Idle;
    private readonly LocalSessionDirectory _directory = new();
    private readonly LocalTaskBoard _board = new();
    private readonly Dictionary<string, LocalTranscriptState> _states = new(StringComparer.Ordinal);
    private IReadOnlyList<LocalSessionInfo> _sessions = [];
    private int _activeTaskCount;
    private IReadOnlyDictionary<string, int> _activeTaskCountBySession = new Dictionary<string, int>();
    private string? _selectedSessionId;
    private string? _selectedTaskId;
    private string? _lastError;
    private string? _launchProblem;
    private readonly Dictionary<string, IReadOnlyList<LocalInboxEntry>> _pendingMessages = new(StringComparer.Ordinal);
    private bool _inboxSupported = true;

    private bool _started;
    private bool _subscribedGlobally;
    private readonly HashSet<string> _openedSessions = new(StringComparer.Ordinal);
    private readonly HashSet<string> _backfilling = new(StringComparer.Ordinal);
    private bool _sessionsDirty;
    private bool _boardDirty;

    /// <summary>Notifications received since the last flush; applied together at most once per frame.</summary>
    private readonly object _queueLock = new();
    private List<LocalNotification> _queue = [];
    private bool _flushScheduled;
    private volatile bool _isVisible = true;

    /// <summary>Per session, the fields changed here whose <c>sessions.update</c> has not finished yet.</summary>
    private readonly Dictionary<string, LocalPendingSessionEdit> _pendingEdits = new(StringComparer.Ordinal);
    private int _editGeneration;

    /// <summary>The user's pending messages per session as the daemon last listed them (<see cref="PendingMessages"/> shows the revealed ones).</summary>
    private readonly Dictionary<string, List<LocalInboxEntry>> _inbox = new(StringComparer.Ordinal);
    /// <summary>
    /// Pending items that may show. A message sent to an idle session is taken at once; it is only
    /// revealed while the session works, or when it is still pending a moment later, so it does not
    /// flash as pending before it shows as sent.
    /// </summary>
    private readonly HashSet<string> _revealedInbox = new(StringComparer.Ordinal);
    /// <summary>Bumped by every <c>inbox.changed</c> of a session, so an older <c>inbox.list</c> reply is dropped.</summary>
    private readonly Dictionary<string, int> _inboxGenerations = new(StringComparer.Ordinal);

    // Change batching: property names and transcript states changed during the current batch.
    private int _batchDepth;
    private readonly HashSet<string> _changedProperties = [];
    private readonly HashSet<LocalTranscriptState> _touchedStates = [];

    /// <summary>A store over any client. <paramref name="settings"/> keeps the remembered model and permission choices.</summary>
    public LocalAgentStore(LocalClient client, IUiDispatcher dispatcher, LocalAgentStoreTiming? timing = null, ISettingsStore? settings = null)
        : this(client, dispatcher, timing, settings, null) { }

    private LocalAgentStore(LocalClient client, IUiDispatcher dispatcher, LocalAgentStoreTiming? timing, ISettingsStore? settings, LaunchPolicy? policy)
    {
        _client = client;
        _ui = dispatcher;
        _timing = timing ?? LocalAgentStoreTiming.Default;
        _launchPolicy = policy;
        settings ??= new InMemorySettingsStore();
        _presetMemory = new PermissionPresetMemory(settings);
        _modelMemory = new ModelChoiceMemory(settings);
    }

    /// <summary>
    /// The store for this user's daemon pipe. <paramref name="launcher"/> starts the daemon when
    /// <see cref="Connect"/> allows it; without one, the store only attaches to a running daemon.
    /// </summary>
    public static LocalAgentStore Live(IUiDispatcher dispatcher, IDaemonEndpointResolver? resolver = null, ILocalDaemonLauncher? launcher = null,
        ISettingsStore? settings = null, string clientVersion = "0")
    {
        resolver ??= new DefaultDaemonEndpointResolver();
        var policy = new LaunchPolicy();
        var client = new LocalClient(async token =>
        {
            var endpoint = await resolver.ResolveAsync(token).ConfigureAwait(false)
                ?? throw new LocalTransportException(LocalTransportError.ConnectFailed, "no daemon endpoint for this user");
            try
            {
                if (policy.MayLaunch && launcher is not null) await launcher.EnsureRunningAsync(endpoint, token).ConfigureAwait(false);
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                policy.Problem = e.Message;
                throw;
            }
            var transport = await NamedPipeTransport.ConnectAsync(endpoint, TimeSpan.FromSeconds(2), token).ConfigureAwait(false);
            policy.Problem = null;
            return transport;
        }, clientVersion: clientVersion);
        return new LocalAgentStore(client, dispatcher, null, settings, policy);
    }

    /// <summary>A store over a scripted transport (demo mode and tests).</summary>
    public static LocalAgentStore Scripted(Func<ILocalTransport> connector, IUiDispatcher dispatcher, LocalAgentStoreTiming? timing = null,
        ISettingsStore? settings = null) =>
        new(new LocalClient(_ => Task.FromResult(connector()), backoff: new LocalBackoff(TimeSpan.FromMilliseconds(50), TimeSpan.FromSeconds(1))),
            dispatcher, timing, settings);

    public LocalClient Client => _client;
    public IUiDispatcher Dispatcher => _ui;

    /// <summary>Called each time the daemon (re)connects, after the lists started reloading.</summary>
    public Action? OnConnected { get; set; }

    /// <summary>A session was archived but its worktree was kept because it has changes: (path, reason).</summary>
    public event Action<string?, string?>? WorktreeKept;

    /// <summary>
    /// <see cref="StartSessionAsync"/> created a session but its first message failed: (session id,
    /// text). The app puts the text into that session's composer so it is not lost.
    /// </summary>
    public event Action<string, string>? DraftReturned;

    /// <summary>Whether a window of the app is visible. While hidden, notifications are applied less often. Thread-safe.</summary>
    public bool IsVisible { get => _isVisible; set => _isVisible = value; }

    // MARK: Observable state

    public LocalConnectionState Connection { get => _connection; private set => Set(ref _connection, value, nameof(Connection)); }

    /// <summary>
    /// Whether the connected daemon offers <paramref name="method"/> (<see cref="LocalClient.Supports"/>): from
    /// its <c>hello</c> list when it sent one, else true until a call answered <c>method_not_found</c>.
    /// </summary>
    public bool Supports(string method) => _client.Supports(method);

    /// <summary>Every session seen, including archived and side sessions.</summary>
    public LocalSessionDirectory Directory => _directory;

    /// <summary>One state per session seen; only changes when a session is added.</summary>
    public IReadOnlyDictionary<string, LocalTranscriptState> TranscriptStates => _states;

    /// <summary>The global task board. Read-only for callers.</summary>
    public LocalTaskBoard Board => _board;

    /// <summary>Visible sessions, most recently updated first. Stored, so reading it does not sort.</summary>
    public IReadOnlyList<LocalSessionInfo> Sessions { get => _sessions; private set => Set(ref _sessions, value, nameof(Sessions)); }

    /// <summary>Queued, running and waiting tasks: the sidebar badge. Only changes when the count does.</summary>
    public int ActiveTaskCount { get => _activeTaskCount; private set => Set(ref _activeTaskCount, value, nameof(ActiveTaskCount)); }

    /// <summary>Active background tasks per session (the count on a sidebar row); changes only when a count does.</summary>
    public IReadOnlyDictionary<string, int> ActiveTaskCountBySession
    {
        get => _activeTaskCountBySession;
        private set => Set(ref _activeTaskCountBySession, value, nameof(ActiveTaskCountBySession));
    }

    /// <summary>Session shown in the workbench. Selecting one opens it.</summary>
    public string? SelectedSessionId
    {
        get => _selectedSessionId;
        set
        {
            var old = _selectedSessionId;
            if (!Set(ref _selectedSessionId, value, nameof(SelectedSessionId))) return;
            Raise(nameof(SelectedSession));
            if (value is not null && value != old) Open(value);
        }
    }

    /// <summary>Task selected on the background-tasks page.</summary>
    public string? SelectedTaskId { get => _selectedTaskId; set => Set(ref _selectedTaskId, value, nameof(SelectedTaskId)); }

    /// <summary>Last failed action, shown as a banner until dismissed (set it to null).</summary>
    public string? LastError { get => _lastError; set => Set(ref _lastError, value, nameof(LastError)); }

    /// <summary>Why the daemon could not be started on the last attempt, while not connected.</summary>
    public string? LaunchProblem { get => _launchProblem; private set => Set(ref _launchProblem, value, nameof(LaunchProblem)); }

    /// <summary>Per session, the user's messages the session has not taken yet, as shown under the transcript, oldest first. Empty sessions have no key.</summary>
    public IReadOnlyDictionary<string, IReadOnlyList<LocalInboxEntry>> PendingMessages => _pendingMessages;

    /// <summary>False when the daemon's <c>hello</c> list leaves out <c>inbox.list</c>, or (a daemon without a list) once it answered <c>inbox.list</c> with <c>method_not_found</c>: no pending rows, no errors. Set again on every connection.</summary>
    public bool InboxSupported { get => _inboxSupported; private set => Set(ref _inboxSupported, value, nameof(InboxSupported)); }

    public event PropertyChangedEventHandler? PropertyChanged;

    // MARK: Derived

    public IReadOnlyList<LocalTaskInfo> Tasks => _board.All;
    public LocalSessionInfo? SelectedSession => _selectedSessionId is { } id ? _directory[id] : null;

    /// <summary>Folder a new session starts in without asking: the selected session's, else the most recently active one's. Null when there is no session yet.</summary>
    public string? DefaultFolder => (SelectedSession ?? _sessions.FirstOrDefault())?.Folder;

    public LocalSessionInfo? Session(string id) => _directory[id];

    /// <summary>A session's transcript; an empty one for a session not seen yet.</summary>
    public LocalTranscript TranscriptFor(string sessionId) =>
        _states.TryGetValue(sessionId, out var state) ? state.Transcript : new LocalTranscript(sessionId);

    /// <summary>A session's rows, observed apart from its live text.</summary>
    public IReadOnlyList<LocalTranscriptItem> TranscriptItems(string sessionId) =>
        _states.TryGetValue(sessionId, out var state) ? state.Items : [];

    /// <summary>A session's rows as shown (quiet steps grouped).</summary>
    public IReadOnlyList<LocalTranscriptSegment> TranscriptSegments(string sessionId) =>
        _states.TryGetValue(sessionId, out var state) ? state.Segments : [];

    /// <summary>A session's running turn, observed apart from its live text.</summary>
    public string? RunningTurnIdOf(string sessionId) => _states.GetValueOrDefault(sessionId)?.RunningTurnId;

    /// <summary>A session's file edits for the Changes pane.</summary>
    public IReadOnlyList<LocalFileChange> TranscriptChanges(string sessionId) =>
        _states.TryGetValue(sessionId, out var state) ? state.Changes : [];

    /// <summary>The observable state of a session's transcript, created on first use. Views subscribe to it.</summary>
    public LocalTranscriptState TranscriptState(string sessionId)
    {
        if (_states.TryGetValue(sessionId, out var state)) return state;
        state = new LocalTranscriptState(sessionId);
        _states[sessionId] = state;
        Raise(nameof(TranscriptStates));
        return state;
    }

    /// <summary>Recomputes the stored derived values after the directory or the board changed.</summary>
    internal void RefreshDerived()
    {
        if (_sessionsDirty)
        {
            _sessionsDirty = false;
            var sorted = _directory.Sorted;
            if (!sorted.SequenceEqual(_sessions)) Sessions = sorted;
            Raise(nameof(SelectedSession));
        }
        if (_boardDirty)
        {
            _boardDirty = false;
            Raise(nameof(Tasks));
            var bySession = _board.ActiveCountBySession;
            if (!SameCounts(bySession, _activeTaskCountBySession)) ActiveTaskCountBySession = bySession;
            var count = bySession.Values.Sum();
            if (count != _activeTaskCount) ActiveTaskCount = count;
        }
        if (_batchDepth == 0) PublishWorking();
    }

    private static bool SameCounts(IReadOnlyDictionary<string, int> a, IReadOnlyDictionary<string, int> b) =>
        a.Count == b.Count && a.All(pair => b.TryGetValue(pair.Key, out var value) && value == pair.Value);

    // MARK: Connection

    /// <summary>
    /// Connects (once). With <paramref name="launchDaemon"/>, a daemon that is not running is
    /// started; without it, the store only attaches to one that is already up (the sidebar badge).
    /// </summary>
    public void Connect(bool launchDaemon)
    {
        var newlyAllowed = launchDaemon && _launchPolicy is { MayLaunch: false };
        if (launchDaemon && _launchPolicy is not null) _launchPolicy.MayLaunch = true;
        if (!_started)
        {
            _started = true;
            _ = Task.Run(ConsumeAsync);
            _client.Start();
        }
        else if (newlyAllowed && !_connection.IsConnected)
        {
            // Retry now instead of after the backoff, this time starting the daemon.
            _client.Stop();
            _client.Start();
        }
    }

    /// <summary>Forgets the last launch failure and tries to connect (and start the daemon) right away.</summary>
    public void RetryLaunch()
    {
        if (_launchPolicy is not null) _launchPolicy.Problem = null;
        LaunchProblem = null;
        if (!_started) { Connect(launchDaemon: true); return; }
        if (_launchPolicy is not null) _launchPolicy.MayLaunch = true;
        _client.Stop();
        _client.Start();
    }

    /// <summary>Closes the connection (sign-out).</summary>
    public void Disconnect() => _client.Stop();

    private async Task ConsumeAsync()
    {
        var reader = _client.Notifications;
        while (await reader.WaitToReadAsync().ConfigureAwait(false))
            while (reader.TryRead(out var notification)) Enqueue(notification);
    }

    /// <summary>Queues a notification from the client (any thread) and schedules one flush for everything queued.</summary>
    private void Enqueue(LocalNotification notification)
    {
        lock (_queueLock)
        {
            _queue.Add(notification);
            if (_flushScheduled) return;
            _flushScheduled = true;
        }
        _ = FlushLaterAsync(_isVisible ? _timing.FlushInterval : _timing.HiddenFlushInterval);
    }

    private async Task FlushLaterAsync(TimeSpan interval)
    {
        await Task.Delay(interval, _timing.Time).ConfigureAwait(false);
        _ui.Post(FlushPending);
    }

    /// <summary>Applies every queued notification, in order, in one dispatcher turn, so observers see one change for the whole batch.</summary>
    internal void FlushPending()
    {
        List<LocalNotification> batch;
        lock (_queueLock)
        {
            _flushScheduled = false;
            if (_queue.Count == 0) return;
            batch = _queue;
            _queue = new List<LocalNotification>(batch.Count);
        }
        Apply(batch);
    }

    /// <summary>Routes one notification to the reducers. Internal so tests can drive it directly.</summary>
    internal void Apply(LocalNotification notification) => Apply([notification]);

    /// <summary>Routes notifications to the reducers, mutating in place. Consecutive events of one session are applied together.</summary>
    internal void Apply(IReadOnlyList<LocalNotification> notifications)
    {
        Debug.Assert(_ui.HasThreadAccess, "the store is used on its dispatcher's thread");
        BeginBatch();
        try
        {
            var gaps = new HashSet<string>(StringComparer.Ordinal);
            List<(string SessionId, Exception Error)>? failed = null;
            string? runSession = null;
            var run = new List<LocalEvent>();
            void EndRun()
            {
                if (runSession is not { } sessionId || run.Count == 0) return;
                ConsumePending(sessionId, run);
                var state = TranscriptState(sessionId);
                try
                {
                    state.ApplyChecked(run);
                    if (state.Transcript.HasGap) gaps.Add(sessionId);
                    else CheckOrphanedTurnAfterReplay(sessionId, state);
                }
                catch (Exception error)
                {
                    // The reducer failed part-way: the rows may be half-applied. Nothing else in the
                    // batch is lost; this session is emptied and read again from the daemon.
                    (failed ??= []).Add((sessionId, error));
                }
                Touched(state);
                run.Clear();
                runSession = null;
            }
            foreach (var notification in notifications)
            {
                if (notification is LocalNotification.Event { Value: var e })
                {
                    if (runSession != e.SessionId) EndRun();
                    runSession = e.SessionId;
                    run.Add(e);
                    continue;
                }
                EndRun();
                switch (notification)
                {
                    case LocalNotification.StreamDelta { Value: var delta }:
                        var live = TranscriptState(delta.SessionId);
                        live.Apply(delta);
                        Touched(live);
                        break;
                    case LocalNotification.SessionChanged { Value: var session }:
                        Receive(session);
                        break;
                    case LocalNotification.TaskChanged { Value: var task }:
                        _board.Upsert(task);
                        _boardDirty = true;
                        break;
                    case LocalNotification.InboxChanged { Value: var changed }:
                        _inboxGenerations[changed.SessionId] = _inboxGenerations.GetValueOrDefault(changed.SessionId) + 1;
                        ReceiveInbox(changed.Items, changed.SessionId);
                        break;
                    case LocalNotification.SchedulesChanged { Value: var schedules }:
                        Schedules.Apply(schedules);
                        break;
                    case LocalNotification.Connection { State: var state }:
                        Connection = state;
                        if (!state.IsConnected) _warmPages.Clear();
                        var problem = state.IsConnected ? null : _launchPolicy?.Problem;
                        if (problem != _launchProblem) LaunchProblem = problem;
                        if (state.IsConnected)
                        {
                            // The daemon may have been replaced by a newer one. Its hello list, when it
                            // sent one, answers now; otherwise inbox.list finds out.
                            InboxSupported = state.Lists(LocalMethod.InboxList) ?? true;
                            if (!_inboxSupported)
                                foreach (var id in _inbox.Keys.ToArray()) ReceiveInbox([], id);
                            _ = ReloadAsync();
                            // Sessions whose first read failed are read again.
                            foreach (var unread in _states.Where(s => s.Value.LoadError is not null).Select(s => s.Key).ToArray()) Open(unread);
                            // The first list is the baseline that later finished runs are compared with.
                            _ = Schedules.RefreshAsync();
                            OnConnected?.Invoke();
                        }
                        break;
                }
            }
            EndRun();
            RefreshDerived();
            foreach (var sessionId in gaps)
                if (_openedSessions.Contains(sessionId)) _ = BackfillAsync(sessionId);
            if (failed is not null)
                foreach (var (sessionId, error) in failed)
                {
                    TranscriptFailed?.Invoke(sessionId, error);
                    _ = RebuildTranscriptAsync(sessionId);
                }
        }
        finally
        {
            EndBatch();
        }
    }

    /// <summary>Reads the lists again and the live text of opened sessions (deltas are not replayed).</summary>
    internal async Task ReloadAsync()
    {
        try
        {
            if (!_subscribedGlobally)
            {
                _subscribedGlobally = true;
                await OnUi(_client.SubscribeAsync());
            }
            var listed = await OnUi(_client.ListSessionsAsync());
            _directory.ReplaceAll(listed);
            _sessionsDirty = true;
            foreach (var session in listed)
                if (_pendingEdits.ContainsKey(session.Id)) Receive(session);
            _board.ReplaceAll(await OnUi(_client.ListTasksAsync(new LocalTasksListParams(IncludeFinished: true))));
            _boardDirty = true;
            RefreshDerived();
            if (SelectedSessionId is null) SelectedSessionId = _sessions.FirstOrDefault()?.Id;
            _ = PreloadRecentAsync();
            foreach (var sessionId in _openedSessions.ToArray())
            {
                await RefreshLiveTextAsync(sessionId);
                await RefreshPendingAsync(sessionId);
            }
        }
        catch (Exception e)
        {
            Report(e);
        }
    }

    /// <summary>Subscribes to a session's events (replaying what this client has not seen) once. Used by windows that show a session other than the selected one.</summary>
    public void Open(string sessionId)
    {
        if (!_openedSessions.Add(sessionId)) return;
        _ = OpenAsync(sessionId);
    }

    private async Task OpenAsync(string sessionId)
    {
        var afterSeq = TranscriptFor(sessionId).LastSeq;
        var opening = TranscriptState(sessionId);
        opening.SetLoadError(null);
        Touched(opening);
        if (afterSeq == 0)
        {
            try
            {
                afterSeq = await ReadTailAsync(sessionId);
            }
            catch (Exception e)
            {
                // Not opened: Retry (or the next connection) reads it again.
                _openedSessions.Remove(sessionId);
                if (!opening.IsLoaded) opening.SetLoadError(Message(e));
                Touched(opening);
                return;
            }
        }
        try
        {
            await OnUi(_client.SubscribeAsync(sessionId, afterSeq));
            await RefreshLiveTextAsync(sessionId);
            await RefreshPendingAsync(sessionId);
        }
        catch (Exception)
        {
            // Remembered by the client and re-sent once the connection is back.
        }
        finally
        {
            var state = TranscriptState(sessionId);
            state.MarkLoaded();
            Touched(state);
            if (state.Transcript.HasGap) _ = BackfillAsync(sessionId);
        }
    }

    private async Task RefreshLiveTextAsync(string sessionId)
    {
        LocalSessionsGetResult result;
        try { result = await OnUi(_client.GetSessionAsync(sessionId)); }
        catch (Exception) { return; }
        Receive(result.Session);
        RefreshDerived();
        var state = TranscriptState(sessionId);
        // A daemon that restarted mid-turn has no live text for the turn running here: the text
        // streamed so far stays until the orphaned-turn check keeps it as a partial answer.
        var restartedMidTurn = result.LiveText.Length == 0 && state.Transcript.RunningTurnId is not null &&
                               result.Session.State is not (LocalSessionState.Running or LocalSessionState.Waiting);
        if (!restartedMidTurn) state.SetLiveSnapshot(result.LiveText);
        CheckOrphanedTurn(sessionId, state, result.Session);
        Touched(state);
    }

    /// <summary>Sessions whose orphaned-turn check waits for the replay to reach the daemon's seq.</summary>
    private readonly Dictionary<string, long> _orphanChecks = new(StringComparer.Ordinal);

    /// <summary>
    /// Reconciles a turn in progress here with the daemon's own state (after a reconnect, on open,
    /// after a rebuild). A daemon that was killed mid-turn comes back with the session stopped and
    /// no <c>turn_finished</c> for that turn: without this, the page kept showing "Thinking" until
    /// Esc. The turn is ended only when the daemon's answer matches exactly what was applied here
    /// (same last seq): an older answer says nothing about events applied since, and when the
    /// replay has not arrived yet the check waits for it.
    /// </summary>
    private void CheckOrphanedTurn(string sessionId, LocalTranscriptState state, LocalSessionInfo daemon)
    {
        if (daemon.State is LocalSessionState.Running or LocalSessionState.Waiting)
        {
            _orphanChecks.Remove(sessionId);
            return;
        }
        var applied = state.Transcript.LastSeq;
        if (applied < daemon.LastSeq)
        {
            _orphanChecks[sessionId] = daemon.LastSeq;
            return;
        }
        _orphanChecks.Remove(sessionId);
        if (applied == daemon.LastSeq && state.EndOrphanedTurn(daemon.State == LocalSessionState.Interrupted)) Touched(state);
    }

    /// <summary>The replay a waiting check needed has been applied: check again with the session as the directory has it now.</summary>
    private void CheckOrphanedTurnAfterReplay(string sessionId, LocalTranscriptState state)
    {
        if (!_orphanChecks.TryGetValue(sessionId, out var through) || state.Transcript.LastSeq < through) return;
        _orphanChecks.Remove(sessionId);
        if (_directory[sessionId] is not { } session || session.State is LocalSessionState.Running or LocalSessionState.Waiting) return;
        // A directory copy that already knows of later events is about those, not this replay.
        if (session.LastSeq > state.Transcript.LastSeq) return;
        if (state.EndOrphanedTurn(session.State == LocalSessionState.Interrupted)) Touched(state);
    }

    /// <summary>The page size <c>events.list</c> is asked for (the daemon caps it at 500).</summary>
    internal const int BackfillPageLimit = 500;

    /// <summary>Sessions whose pages came back larger than the transport's frame limit: the smaller page size that is used for them since.</summary>
    private readonly Dictionary<string, int> _backfillLimits = new(StringComparer.Ordinal);

    /// <summary>Sessions where even a one-event page is over the frame limit, with the seq it stopped at: not asked again until the transcript moves on.</summary>
    private readonly Dictionary<string, long> _backfillStuckAt = new(StringComparer.Ordinal);

    /// <summary>The page size a session's backfill asks for now (tests).</summary>
    internal int BackfillLimit(string sessionId) => _backfillLimits.GetValueOrDefault(sessionId, BackfillPageLimit);

    /// <summary>
    /// Fills a gap in a transcript with <c>events.list</c>. A page larger than the transport's frame limit
    /// resets the connection (<see cref="LocalClientErrorKind.FrameTooLarge"/>): the same page is then asked
    /// for again in halves, down to one event; a single event over the limit ends the backfill for that seq
    /// instead of reconnecting forever.
    /// </summary>
    private async Task BackfillAsync(string sessionId)
    {
        // The first read of a session starts at its latest turns: a gap before that page is not one to fill.
        if (_openingTails.Contains(sessionId)) return;
        if (_backfillStuckAt.TryGetValue(sessionId, out var stuck) && TranscriptFor(sessionId).LastSeq == stuck) return;
        if (!_backfilling.Add(sessionId)) return;
        try
        {
            await DelayOnUi(_timing.BackfillDelay);
            var more = true;
            var reconnectWaits = 0;
            while (more && TranscriptFor(sessionId).HasGap)
            {
                var limit = BackfillLimit(sessionId);
                LocalEventsListResult page;
                try
                {
                    page = await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, TranscriptFor(sessionId).LastSeq, limit)));
                }
                catch (LocalClientException e) when (e.Kind == LocalClientErrorKind.FrameTooLarge)
                {
                    if (limit <= 1)
                    {
                        _backfillStuckAt[sessionId] = TranscriptFor(sessionId).LastSeq;
                        LastError = L.T("An event of this session is too large to load.");
                        return;
                    }
                    _backfillLimits[sessionId] = Math.Max(1, limit / 2);
                    reconnectWaits = 0;
                    continue;
                }
                catch (LocalClientException e) when (e.Kind is LocalClientErrorKind.NotConnected or LocalClientErrorKind.Disconnected
                    && _backfillLimits.ContainsKey(sessionId) && reconnectWaits < MaxBackfillReconnectWaits)
                {
                    // Reconnecting after the oversized frame: try again once the connection is back.
                    reconnectWaits++;
                    await DelayOnUi(_timing.BackfillDelay);
                    continue;
                }
                catch (Exception) { return; }
                _backfillStuckAt.Remove(sessionId);
                var state = TranscriptState(sessionId);
                var before = state.Transcript.LastSeq;
                state.Apply(page.Events);
                Touched(state);
                // A page that moved nothing forward (its first event was left out as unreadable) would
                // come back the same: stop instead of asking for it again.
                more = page.HasMore && page.Events.Count > 0 && state.Transcript.LastSeq > before;
            }
        }
        finally
        {
            _backfilling.Remove(sessionId);
        }
    }

    private const int MaxBackfillReconnectWaits = 50;

    /// <summary>
    /// A session's events could not be applied (a reducer failure): its transcript is being rebuilt
    /// from <c>events.list</c>. The app says so ("Something went wrong").
    /// </summary>
    public event Action<string, Exception>? TranscriptFailed;

    /// <summary>
    /// Empties a session's transcript and reads all of it again with <c>events.list</c>, then its live
    /// text. Used after its reducer failed, and by the app when an unexpected error came from the
    /// store's or the reducer's code (what the session shows may be half-applied). Approval cards come
    /// back in the state the daemon has: none stays clickable for a request already answered.
    /// </summary>
    public async Task RebuildTranscriptAsync(string sessionId)
    {
        if (!_rebuilding.Add(sessionId)) return;
        // Backfills of this session wait: the rebuild reads everything.
        var ownsBackfill = _backfilling.Add(sessionId);
        try
        {
            var state = TranscriptState(sessionId);
            state.Reset();
            Touched(state);
            var more = true;
            while (more)
            {
                var limit = BackfillLimit(sessionId);
                LocalEventsListResult page;
                try
                {
                    page = await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, state.Transcript.LastSeq, limit)));
                }
                catch (LocalClientException e) when (e.Kind == LocalClientErrorKind.FrameTooLarge && limit > 1)
                {
                    _backfillLimits[sessionId] = Math.Max(1, limit / 2);
                    continue;
                }
                var before = state.Transcript.LastSeq;
                BeginBatch();
                try
                {
                    state.ApplyChecked(page.Events);
                    Touched(state);
                }
                finally { EndBatch(); }
                more = page.HasMore && page.Events.Count > 0 && state.Transcript.LastSeq > before;
            }
            await RefreshLiveTextAsync(sessionId);
        }
        catch (Exception e)
        {
            Report(e);
        }
        finally
        {
            if (ownsBackfill) _backfilling.Remove(sessionId);
            _rebuilding.Remove(sessionId);
        }
        // Events that came in meanwhile and waited for earlier ones.
        if (TranscriptFor(sessionId).HasGap && _openedSessions.Contains(sessionId)) _ = BackfillAsync(sessionId);
    }

    private readonly HashSet<string> _rebuilding = new(StringComparer.Ordinal);

    internal void Report(Exception error)
    {
        if (error is LocalClientException { Kind: LocalClientErrorKind.NotConnected or LocalClientErrorKind.Disconnected }) return;
        LastError = Message(error);
    }

    /// <summary>A sentence for a failed call.</summary>
    public static string Message(Exception error) => error switch
    {
        LocalClientException { Kind: LocalClientErrorKind.Rpc, Rpc: { } rpc } => rpc.Message,
        LocalRpcException rpc => rpc.Error.Message,
        LocalClientException { Kind: LocalClientErrorKind.TimedOut } => L.T("The local agent did not answer in time."),
        LocalClientException { Kind: LocalClientErrorKind.NotConnected or LocalClientErrorKind.Disconnected } => L.T("The local agent is not connected."),
        _ => error.Message,
    };

    /// <summary>Runs a call and reports its failure; the store's state is not touched.</summary>
    private void Perform(Func<LocalClient, Task> action) => _ = PerformAsync(action);

    private async Task PerformAsync(Func<LocalClient, Task> action)
    {
        try { await OnUi(action(_client)); }
        catch (Exception e) { Report(e); }
    }

    // MARK: Session actions

    /// <summary>Starts a session in <paramref name="folder"/> and selects it. No title is sent, so the daemon names the session (a placeholder, then a generated title) and keeps it up to date.</summary>
    public async Task CreateSessionAsync(string folder)
    {
        try
        {
            var session = await OnUi(_client.CreateSessionAsync(new LocalSessionsCreateParams { Cwd = folder }));
            if (_directory.Upsert(session)) _sessionsDirty = true;
            RefreshDerived();
            SelectedSessionId = session.Id;
        }
        catch (Exception e)
        {
            Report(e);
        }
    }

    /// <summary>Starts a session without selecting it (voice control runs it behind the scenes) and follows its transcript. Returns null when the daemon refused.</summary>
    public async Task<string?> CreateQuietSessionAsync(string folder, string? title)
    {
        try
        {
            var session = await OnUi(_client.CreateSessionAsync(new LocalSessionsCreateParams { Cwd = folder, Title = title }));
            if (_directory.Upsert(session)) _sessionsDirty = true;
            RefreshDerived();
            Open(session.Id);
            return session.Id;
        }
        catch (Exception e)
        {
            Report(e);
            return null;
        }
    }

    /// <summary>Sends a message; while a turn runs, <paramref name="delivery"/> decides whether it steers it or waits.</summary>
    public void Send(string text, string sessionId, LocalDelivery delivery = LocalDelivery.Queue)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return;
        Perform(client => client.SendAsync(new LocalSessionsSendParams(sessionId, trimmed, delivery)));
    }

    public void Interrupt(string sessionId) => Perform(client => client.InterruptAsync(sessionId));

    /// <summary>Archives a session. When the daemon kept the session's worktree because it has changes, raises <see cref="WorktreeKept"/>.</summary>
    public void Archive(string sessionId) => _ = ArchiveAsync(sessionId);

    private async Task ArchiveAsync(string sessionId)
    {
        try
        {
            var result = await OnUi(_client.ArchiveSessionAsync(sessionId));
            if (result.WorktreeKept) WorktreeKept?.Invoke(result.Path, result.Reason);
        }
        catch (Exception e)
        {
            Report(e);
        }
    }

    /// <summary>Renames a session. The new title shows at once and becomes the user's, so the daemon stops regenerating it. An empty title is ignored.</summary>
    public void Rename(string sessionId, string title)
    {
        var trimmed = title.Trim();
        if (trimmed.Length == 0 || _directory[sessionId]?.Title == trimmed) return;
        Update(sessionId, new LocalSessionsUpdateParams(sessionId, Title: trimmed),
            s => s with { Title = trimmed, TitleSource = LocalTitleSource.User });
    }

    /// <summary>Changes the emoji shown before a session's title.</summary>
    public void SetEmoji(string sessionId, string emoji)
    {
        var trimmed = emoji.Trim();
        if (trimmed.Length == 0 || _directory[sessionId]?.Emoji == trimmed) return;
        Update(sessionId, new LocalSessionsUpdateParams(sessionId, Emoji: trimmed), s => s with { Emoji = trimmed });
    }

    /// <summary>
    /// Applies <paramref name="change"/> locally, then sends <paramref name="parameters"/>. Until the
    /// request finishes, the fields it sends keep their local value over copies from the daemon: a
    /// <c>session.changed</c> for an earlier update can arrive after this change and must not put the
    /// earlier values back. On failure those fields go back to the daemon's values.
    /// </summary>
    internal void Update(string sessionId, LocalSessionsUpdateParams parameters, Func<LocalSessionInfo, LocalSessionInfo> change)
    {
        if (_directory.Patch(sessionId, change) is not { } before || _directory[sessionId] is not { } local) return;
        _sessionsDirty = true;
        RefreshDerived();
        var generation = ++_editGeneration;
        if (!_pendingEdits.TryGetValue(sessionId, out var edit))
        {
            edit = new LocalPendingSessionEdit(before, local);
            _pendingEdits[sessionId] = edit;
        }
        edit.Local = local;
        foreach (var field in LocalPendingSessionEdit.Sent(parameters)) edit.Generations[field] = generation;
        _ = UpdateAsync(sessionId, parameters, generation);
    }

    private async Task UpdateAsync(string sessionId, LocalSessionsUpdateParams parameters, int generation)
    {
        try
        {
            await OnUi(_client.UpdateSessionAsync(parameters));
            Settle(sessionId, generation, failed: false);
        }
        catch (Exception e)
        {
            Settle(sessionId, generation, failed: true);
            Report(e);
        }
    }

    /// <summary>Takes a copy of a session from the daemon, keeping the fields of unfinished updates.</summary>
    private void Receive(LocalSessionInfo session)
    {
        try
        {
            if (!_pendingEdits.TryGetValue(session.Id, out var edit))
            {
                if (_directory.Upsert(session)) _sessionsDirty = true;
                return;
            }
            if (_directory[session.Id] is { } current && current.UpdatedAt > session.UpdatedAt) return;
            edit.Daemon = session;
            var shown = edit.Overlay(session);
            if (edit.IsEmpty) _pendingEdits.Remove(session.Id);
            if (_directory.Upsert(shown)) _sessionsDirty = true;
        }
        finally
        {
            RevealPendingIfWorking(session.Id);
        }
    }

    /// <summary><c>sessions.update</c> replies handled so far (tests wait for them instead of sleeping).</summary>
    internal int SettledUpdates { get; private set; }

    /// <summary>Ends the fields an update request was the last to set. After a success the daemon's copies decide them again; after a failure they show the daemon's value at once.</summary>
    private void Settle(string sessionId, int generation, bool failed)
    {
        SettledUpdates++;
        if (!_pendingEdits.TryGetValue(sessionId, out var edit)) return;
        var fields = edit.Generations.Where(pair => pair.Value == generation).Select(pair => pair.Key).ToList();
        if (fields.Count == 0) return;
        foreach (var field in fields) edit.Generations.Remove(field);
        if (edit.IsEmpty) _pendingEdits.Remove(sessionId);
        if (!failed || _directory[sessionId] is not { } shown) return;
        foreach (var field in fields) shown = LocalPendingSessionEdit.Copy(field, edit.Daemon, shown);
        _directory.Patch(sessionId, _ => shown);
        _sessionsDirty = true;
        RefreshDerived();
    }

    /// <summary>Answers an approval. <paramref name="feedback"/> only goes with a rejection: the agent continues with it.</summary>
    public void Respond(LocalApproval approval, string sessionId, LocalDecision decision, string? feedback = null) =>
        _ = RespondAsync(approval, sessionId, decision, feedback);

    /// <summary>Answers an approval; false (and the error reported) when the daemon did not take it.</summary>
    public async Task<bool> RespondAsync(LocalApproval approval, string sessionId, LocalDecision decision, string? feedback = null)
    {
        var parameters = new LocalApprovalsRespondParams(sessionId, approval.Id, decision, decision == LocalDecision.Reject ? feedback : null);
        try
        {
            if (await OnUi(_client.RespondAsync(parameters)) != LocalApprovalReply.Answered) await StaleApprovalAsync(approval.Id, sessionId);
            return true;
        }
        catch (LocalClientException e) when (e.IsRpc(LocalErrorCode.NotFound))
        {
            // The daemon never heard of it (it restarted and lost the log of this approval).
            await StaleApprovalAsync(approval.Id, sessionId);
            return true;
        }
        catch (Exception e)
        {
            Report(e);
            return false;
        }
    }

    // MARK: Task actions

    public void StopTask(string taskId) => Perform(client => client.StopTaskAsync(taskId));
    public void RestartTask(string taskId) => Perform(client => client.RestartTaskAsync(taskId));

    /// <summary>Pins a task so it outlives its session, or unpins it.</summary>
    public void SetPinned(bool pinned, string taskId) => Perform(client => client.PinTaskAsync(taskId, pinned));

    public void StopAllTasks(string sessionId) => Perform(client => client.StopSessionTasksAsync(sessionId));

    /// <summary>Reads a task's output from <paramref name="offset"/> (null: the last <c>max_bytes</c>).</summary>
    public async Task<LocalTasksTailResult?> TailAsync(string taskId, long? offset)
    {
        try { return await OnUi(_client.TailAsync(new LocalTasksTailParams(taskId, offset))); }
        catch (Exception) { return null; }
    }

    // MARK: Pending messages

    /// <summary>The user's messages a session has not taken yet, oldest first.</summary>
    public IReadOnlyList<LocalInboxEntry> PendingMessagesFor(string sessionId) => _pendingMessages.GetValueOrDefault(sessionId) ?? [];

    /// <summary>
    /// Whether the session is in the middle of a turn (or waiting for an answer in one): the one
    /// answer for the composer, the rows, queueing and steering. A turn the transcript still holds
    /// does not count once the daemon, knowing at least as much, says the session is stopped.
    /// </summary>
    public bool IsWorking(string sessionId)
    {
        var session = _directory[sessionId];
        if (session?.State is LocalSessionState.Running or LocalSessionState.Waiting) return true;
        if (_states.GetValueOrDefault(sessionId)?.Transcript is not { RunningTurnId: not null } transcript) return false;
        return session is not { State: LocalSessionState.Interrupted or LocalSessionState.Archived } || session.LastSeq < transcript.LastSeq;
    }

    /// <summary>
    /// <see cref="IsWorking"/> changed for a session. Raised for every cause, a turn ended here
    /// after a daemon restart included, which changes neither the session list nor the connection.
    /// </summary>
    public event Action<string>? WorkingChanged;

    private readonly HashSet<string> _working = new(StringComparer.Ordinal);

    private void PublishWorking()
    {
        List<string>? changed = null;
        foreach (var id in _states.Keys)
            if (IsWorking(id) ? _working.Add(id) : _working.Remove(id)) (changed ??= []).Add(id);
        if (changed is null) return;
        foreach (var id in changed) WorkingChanged?.Invoke(id);
    }

    /// <summary>Reads a session's pending messages with <c>inbox.list</c>. Silent on a daemon without it.</summary>
    internal async Task RefreshPendingAsync(string sessionId)
    {
        if (!_inboxSupported) return;
        var generation = _inboxGenerations.GetValueOrDefault(sessionId);
        try
        {
            var items = await OnUi(_client.ListInboxAsync(sessionId));
            // An `inbox.changed` that arrived meanwhile is newer than this reply.
            if (_inboxGenerations.GetValueOrDefault(sessionId) != generation) return;
            ReceiveInbox(items, sessionId);
        }
        catch (Exception e) when (e.IsMethodNotFound())
        {
            InboxSupported = false;
            foreach (var id in _inbox.Keys.ToArray()) ReceiveInbox([], id);
        }
        catch (Exception)
        {
            // Not connected or a transient failure: the next connection lists again.
        }
    }

    /// <summary>Takes a session's whole pending list from the daemon.</summary>
    internal void ReceiveInbox(IReadOnlyList<LocalInboxEntry> items, string sessionId)
    {
        var mine = items.Where(item => item.IsFromUser).ToList();
        if (_inbox.TryGetValue(sessionId, out var held))
            foreach (var item in held)
                if (!mine.Any(m => m.Id == item.Id)) _revealedInbox.Remove(item.Id);
        if (mine.Count == 0) _inbox.Remove(sessionId); else _inbox[sessionId] = mine;
        if (IsWorking(sessionId))
        {
            foreach (var item in mine) _revealedInbox.Add(item.Id);
        }
        else if (mine.Any(item => !_revealedInbox.Contains(item.Id)))
        {
            // Still pending a moment from now: the session is not going to take it by itself
            // (stopped, or held back), so show it.
            _ = RevealLaterAsync(sessionId, mine.Select(item => item.Id).ToHashSet(StringComparer.Ordinal));
        }
        ShowPending(sessionId);
    }

    /// <summary>Delayed pending-row checks that have run (tests).</summary>
    internal int RevealChecks { get; private set; }

    private async Task RevealLaterAsync(string sessionId, HashSet<string> ids)
    {
        await DelayOnUi(_timing.PendingRevealDelay);
        RevealChecks++;
        var still = (_inbox.GetValueOrDefault(sessionId) ?? []).Select(item => item.Id).Where(ids.Contains).ToList();
        if (still.Count == 0) return;
        foreach (var id in still) _revealedInbox.Add(id);
        ShowPending(sessionId);
    }

    private void RevealPendingIfWorking(string sessionId)
    {
        if (!_inbox.TryGetValue(sessionId, out var items) || !IsWorking(sessionId) || items.All(item => _revealedInbox.Contains(item.Id))) return;
        foreach (var item in items) _revealedInbox.Add(item.Id);
        ShowPending(sessionId);
    }

    private void ShowPending(string sessionId)
    {
        var shown = (_inbox.GetValueOrDefault(sessionId) ?? []).Where(item => _revealedInbox.Contains(item.Id)).ToList();
        var current = PendingMessagesFor(sessionId);
        if (shown.SequenceEqual(current)) return;
        if (shown.Count == 0) _pendingMessages.Remove(sessionId); else _pendingMessages[sessionId] = shown;
        Raise(nameof(PendingMessages));
    }

    /// <summary>
    /// A turn took pending messages: the <c>message</c> events come before the <c>inbox.changed</c>
    /// that removes them, so each one drops its pending row at once and the two never show together.
    /// </summary>
    private void ConsumePending(string sessionId, List<LocalEvent> events)
    {
        if (!_inbox.TryGetValue(sessionId, out var items)) return;
        var changed = false;
        foreach (var e in events)
        {
            if (e.Body is not LocalEventBody.Message { Source: var source, Text: var text }
                || source.Kind is not (LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser) || e.IsFromSubagent) continue;
            // Replayed older messages with the same text are not this one.
            var index = items.FindIndex(item => item.Text == text && item.Source == source && e.At >= item.CreatedAt);
            if (index < 0) continue;
            _revealedInbox.Remove(items[index].Id);
            items.RemoveAt(index);
            changed = true;
        }
        if (!changed) return;
        if (items.Count == 0) _inbox.Remove(sessionId);
        ShowPending(sessionId);
    }

    /// <summary>Cancels a pending message and returns it, so its text can go back to the composer.</summary>
    public async Task<LocalPendingOutcome> CancelPendingAsync(string id, string sessionId)
    {
        try
        {
            var item = await OnUi(_client.CancelInboxAsync(new LocalInboxItemRef(sessionId, id)));
            DropPending(id, sessionId);
            return new LocalPendingOutcome.Done(item);
        }
        catch (LocalClientException e) when (e.IsRpc(LocalErrorCode.NotFound))
        {
            DropPending(id, sessionId);
            return LocalPendingOutcome.Sent;
        }
    }

    /// <summary>"Send now": the running turn takes the message before its next step.</summary>
    public async Task<LocalPendingOutcome> PromotePendingAsync(string id, string sessionId)
    {
        try
        {
            var item = await OnUi(_client.PromoteInboxAsync(new LocalInboxItemRef(sessionId, id)));
            if (_inbox.TryGetValue(sessionId, out var items) && items.FindIndex(i => i.Id == id) is var index and >= 0)
            {
                items[index] = items[index] with { Delivery = item.Delivery };
                ShowPending(sessionId);
            }
            return new LocalPendingOutcome.Done(item);
        }
        catch (LocalClientException e) when (e.IsRpc(LocalErrorCode.NotFound))
        {
            DropPending(id, sessionId);
            return LocalPendingOutcome.Sent;
        }
    }

    private void DropPending(string id, string sessionId)
    {
        if (!_inbox.TryGetValue(sessionId, out var items)) return;
        var index = items.FindIndex(item => item.Id == id);
        if (index < 0) return;
        items.RemoveAt(index);
        _revealedInbox.Remove(id);
        if (items.Count == 0) _inbox.Remove(sessionId);
        ShowPending(sessionId);
    }

    // MARK: Threading and change notification

    /// <summary>Awaits <paramref name="task"/> and continues on the dispatcher's thread, whether it succeeded or failed.</summary>
    private async Task<T> OnUi<T>(Task<T> task)
    {
        try { return await task.ConfigureAwait(false); }
        finally { await _ui.SwitchTo(); }
    }

    private async Task OnUi(Task task)
    {
        try { await task.ConfigureAwait(false); }
        finally { await _ui.SwitchTo(); }
    }

    private async Task DelayOnUi(TimeSpan delay)
    {
        await Task.Delay(delay, _timing.Time).ConfigureAwait(false);
        await _ui.SwitchTo();
    }

    private void BeginBatch() => _batchDepth++;

    private void EndBatch()
    {
        if (--_batchDepth > 0) return;
        if (_changedProperties.Count > 0)
        {
            var names = _changedProperties.ToArray();
            _changedProperties.Clear();
            foreach (var name in names) PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
        }
        if (_touchedStates.Count > 0)
        {
            var states = _touchedStates.ToArray();
            _touchedStates.Clear();
            foreach (var state in states) state.Publish();
        }
        PublishWorking();
    }

    /// <summary>A transcript state changed: announced at the end of the batch, or now outside one.</summary>
    private void Touched(LocalTranscriptState state)
    {
        if (_batchDepth > 0) _touchedStates.Add(state);
        else
        {
            state.Publish();
            PublishWorking();
        }
    }

    private void Raise(string name)
    {
        if (_batchDepth > 0) _changedProperties.Add(name);
        else PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }

    private bool Set<T>(ref T field, T value, string name)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }

    /// <summary>Whether the connector may start the daemon. Shared with the connector closure.</summary>
    private sealed class LaunchPolicy
    {
        private readonly object _lock = new();
        private bool _mayLaunch;
        private string? _problem;

        public bool MayLaunch
        {
            get { lock (_lock) return _mayLaunch; }
            set { lock (_lock) _mayLaunch = value; }
        }

        /// <summary>The launch error of the last connection attempt; null after one that connected.</summary>
        public string? Problem
        {
            get { lock (_lock) return _problem; }
            set { lock (_lock) _problem = value; }
        }
    }
}
