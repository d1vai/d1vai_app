using System.Collections.ObjectModel;
using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Platform.Security;
using D1V.Workbench.Common;
using D1V.Workbench.Composer;
using D1V.Workbench.Conversation;
using D1V.Workbench.Inspector;
using D1V.Workbench.NewSession;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Settings;
using D1V.Workbench.Sidebar;
using D1V.Workbench.Tasks;
using Microsoft.UI.Xaml;

namespace D1V.App.Hosting;

/// <summary>The shell's <see cref="IWorkbenchHost"/>: the workbench views over Core's store (real daemon or demo daemon).</summary>
public sealed class WorkbenchHost : IWorkbenchHost
{
    private readonly WorkbenchServices _services;
    private readonly StoreSessionCatalog _catalog;
    private readonly IUserConsentService? _consent;

    public WorkbenchHost(WorkbenchServices services, IUserConsentService? consent = null)
    {
        _services = services;
        _consent = consent;
        _catalog = new StoreSessionCatalog(services.Store);
        // A first message that could not be sent waits for the session's composer.
        services.Store.DraftReturned += NewSessionDrafts.Put;
        services.Entry.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(EntryModel.Phase) or null && services.Entry.Phase != _phase)
            {
                _phase = services.Entry.Phase;
        services.Store.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(LocalAgentStore.SelectedSessionId) && !_selecting && services.Store.SelectedSessionId is { } id) SessionSelected?.Invoke(id);
        };
                EntryChanged?.Invoke();
            }
        };
        _phase = services.Entry.Phase;
        services.Store.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(LocalAgentStore.SelectedSessionId) && !_selecting && services.Store.SelectedSessionId is { } id) SessionSelected?.Invoke(id);
        };
        ConversationViews.Initialize();
    }

    private EntryPhase _phase;

    public ISessionCatalog Catalog => _catalog;
    public WorkbenchServices Services => _services;
    public bool IsDemo => _services.IsDemo;

    public event Action? EntryChanged;
    public event Action<string>? SessionSelected;
    private bool _selecting;

    public ConversationParts CreateConversation(ShellSession session, IShellContext context)
    {
        var navigator = new Navigator(context, _services);
        var transcript = ConversationViews.CreateTranscript(_services.Store, session.Id, new ConversationHost
        {
            WindowHandle = () => context.WindowHandle,
            ShowSession = context.ShowSession,
            ShowTask = navigator.ShowTask,
            OpenSideChat = () => context.OpenSidePane(InspectorPane.SideChat),
        });
        var composer = ConversationViews.CreateComposer(_services.Store, session.Id, new ComposerServices
        {
            FilePicker = _services.Picker,
            Drop = _services.Drops,
            Consent = _consent,
            WindowHandle = () => context.WindowHandle,
        });
        transcript.ComposerFocusRequested += composer.FocusField;
        return new ConversationParts(transcript, composer);
    }

    public InspectorView CreateSidePanel(IShellContext context, Func<string, FrameworkElement?> terminalFactory) =>
        new(_services, new Navigator(context, _services)) { TerminalFactory = terminalFactory };

    public UIElement CreateNewSessionPage(NewSessionRequest request, IShellContext context)
    {
        var page = new NewSessionPage(_services, new Navigator(context, _services), request.Folder);
        var prompt = request.Prompt ?? "";
        // Shared files arrive as paths; they go into the first message as text the agent can open.
        if (request.Attachments is { Count: > 0 } files) prompt = string.Join("\n", new[] { prompt }.Concat(files).Where(s => s.Length > 0));
        if (prompt.Length > 0) page.Model.Text = prompt;
        return page;
    }

    public UIElement CreateBackgroundTasksPage(IShellContext context) => new BackgroundTasksPage(_services, new Navigator(context, _services));

    public UIElement CreateCloudPage(CloudPage page) => new CloudPlaceholderPage(page, _services.Entry);

    public SessionListView CreateSessionList(IShellContext context) => new(_services, new Navigator(context, _services));

    public UIElement? CreateSettingsPage(string pageKey) => pageKey is "providers" or "modelProviders" ? new WorkbenchSettingsPage(_services) : null;

    public UIElement? CreateEntryView() => _services.Entry.Phase == EntryPhase.SignIn ? new EntryView(_services.Entry) : null;

    public void ShowEntry() => _services.Entry.LeaveLocalOnly();

    public void SelectSession(string? sessionId)
    {
        if (_services.Store.SelectedSessionId == sessionId) return;
        _selecting = true;
        try { _services.Store.SelectedSessionId = sessionId; }
        finally { _selecting = false; }
    }

    /// <summary>The workbench views' navigation, through the window's context.</summary>
    private sealed class Navigator(IShellContext context, WorkbenchServices services) : IWorkbenchNavigator
    {
        public IntPtr WindowHandle => context.WindowHandle;
        public void ShowSession(string sessionId) => context.ShowSession(sessionId);
        public void ShowNewSession(string? folder) => context.ShowNewSession(new NewSessionRequest(folder));
        public void ShowBackgroundTasks() => context.ShowBackgroundTasks();
        public void OpenPane(InspectorPane pane) => context.OpenSidePane(pane);
        public void OpenSessionInNewWindow(string sessionId) => context.OpenSessionInNewWindow(sessionId);
        public void ShowCloudPage(CloudPage page) => context.ShowCloudPage(page);
        public void ShowSettings() => context.ShowSettings("providers");

        /// <summary>A task note's "Show Task": the Background Tasks page with that task selected.</summary>
        public void ShowTask(string taskId)
        {
            services.Store.SelectedTaskId = taskId;
            context.ShowBackgroundTasks();
        }
    }
}

/// <summary>The shell's session list over Core's store: one ShellSession per local session, kept in step on the UI thread.</summary>
public sealed class StoreSessionCatalog : ISessionCatalog
{
    private readonly LocalAgentStore _store;
    private readonly Dictionary<string, LocalSessionState> _states = new(StringComparer.Ordinal);
    private ConnectionStatus _connection = ConnectionStatus.Connecting;

    public StoreSessionCatalog(LocalAgentStore store)
    {
        _store = store;
        store.PropertyChanged += OnStoreChanged;
        Sync();
    }

    public ObservableCollection<ShellSession> Sessions { get; } = [];
    public ConnectionStatus Connection => _connection;
    public event Action<ConnectionStatus>? ConnectionChanged;
    public event Action<SessionEvent>? SessionEvent;

    public ShellSession? Find(string id) => Sessions.FirstOrDefault(s => s.Id == id);

    public Task RenameAsync(string sessionId, string title) { _store.Rename(sessionId, title); return Task.CompletedTask; }

    public Task SetEmojiAsync(string sessionId, string? emoji)
    {
        if (emoji is { Length: > 0 }) _store.SetEmoji(sessionId, emoji);
        return Task.CompletedTask;
    }

    public Task InterruptAsync(string sessionId) { _store.Interrupt(sessionId); return Task.CompletedTask; }

    /// <summary>Local sessions are archived, not deleted.</summary>
    public Task DeleteAsync(string sessionId) { _store.Archive(sessionId); return Task.CompletedTask; }

    public Task RespondToApprovalAsync(string sessionId, string requestId, bool approve)
    {
        var entry = _store.TranscriptState(sessionId).PendingApprovals.FirstOrDefault(a => a.Approval.Id == requestId);
        if (entry is not null) _store.Respond(entry.Approval, sessionId, approve ? LocalDecision.AllowOnce : LocalDecision.Reject);
        return Task.CompletedTask;
    }

    public Task ConnectAsync(CancellationToken cancellationToken = default)
    {
        if (!_store.Connection.IsConnected) _store.Connect(launchDaemon: true);
        return Task.CompletedTask;
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.ActiveTaskCountBySession) or null:
                Sync();
                break;
            case nameof(LocalAgentStore.Connection) or nameof(LocalAgentStore.LaunchProblem):
                var status = _store.Connection.Kind switch
                {
                    LocalConnectionKind.Connected => ConnectionStatus.Connected,
                    _ when _store.LaunchProblem is not null => ConnectionStatus.NotInstalled,
                    LocalConnectionKind.Incompatible or LocalConnectionKind.Stopped => ConnectionStatus.Disconnected,
                    _ => ConnectionStatus.Connecting,
                };
                if (status != _connection)
                {
                    _connection = status;
                    ConnectionChanged?.Invoke(status);
                }
                break;
        }
    }

    private void Sync()
    {
        var live = _store.Sessions.Where(s => !s.IsSide && s.State != LocalSessionState.Archived).ToList();
        var ids = live.Select(s => s.Id).ToHashSet(StringComparer.Ordinal);
        for (var i = Sessions.Count - 1; i >= 0; i--)
            if (!ids.Contains(Sessions[i].Id)) Sessions.RemoveAt(i);
        foreach (var info in live)
        {
            var shell = Find(info.Id);
            if (shell is null)
            {
                shell = new ShellSession(info.Id);
                Sessions.Add(shell);
            }
            shell.Title = info.Title;
            shell.Emoji = info.Emoji;
            shell.Folder = info.Folder;
            shell.Branch = info.Branch;
            shell.IsWorktree = info.Worktree;
            shell.ColorIndex = info.Color;
            shell.UpdatedAt = info.UpdatedAt > 0 ? DateTimeOffset.FromUnixTimeMilliseconds(info.UpdatedAt) : shell.UpdatedAt;
            shell.State = info.State switch
            {
                LocalSessionState.Running => ShellSessionState.Running,
                LocalSessionState.Waiting => ShellSessionState.Waiting,
                LocalSessionState.Interrupted => ShellSessionState.Interrupted,
                _ => ShellSessionState.Idle,
            };
            shell.BackgroundTasks = _store.ActiveTaskCountBySession.GetValueOrDefault(info.Id);
            var pending = _store.TranscriptStates.GetValueOrDefault(info.Id)?.PendingApprovals.FirstOrDefault();
            shell.PendingApprovalId = info.State == LocalSessionState.Waiting ? pending?.Approval.Id : null;

            var previous = _states.GetValueOrDefault(info.Id, info.State);
            _states[info.Id] = info.State;
            if (previous == info.State) continue;
            if (info.State == LocalSessionState.Running && previous != LocalSessionState.Waiting)
                SessionEvent?.Invoke(new SessionEvent(SessionEventKind.TurnStarted, info.Id));
            else if (info.State == LocalSessionState.Waiting)
                SessionEvent?.Invoke(new SessionEvent(SessionEventKind.ApprovalRequested, info.Id, info.Title, pending?.Approval.Id));
            else if (previous == LocalSessionState.Waiting && info.State == LocalSessionState.Running)
                SessionEvent?.Invoke(new SessionEvent(SessionEventKind.ApprovalResolved, info.Id));
            else if (previous == LocalSessionState.Running && info.State == LocalSessionState.Idle)
                SessionEvent?.Invoke(new SessionEvent(SessionEventKind.TurnFinished, info.Id, info.Title));
            else if (info.State == LocalSessionState.Interrupted)
                SessionEvent?.Invoke(new SessionEvent(SessionEventKind.Failed, info.Id, info.Title));
        }
    }
}
