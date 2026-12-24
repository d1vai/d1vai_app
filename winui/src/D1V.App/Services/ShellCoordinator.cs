using System.Collections.Specialized;
using System.ComponentModel;
using D1V.App.Hosting;
using D1V.App.Shell;
using D1V.Platform.Activation;
using D1V.Platform.Notifications;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.SystemServices;
using D1V.Platform.Tray;
using Microsoft.UI.Dispatching;

namespace D1V.App.Services;

/// <summary>
/// Turns session activity into Windows feedback and keeps the system integrations in step with
/// Settings: toasts (turn finished, needs approval with Approve/Reject), taskbar progress, overlay
/// badge and flashing, keep-awake while turns run, jump list, tray icon, global hotkey, startup
/// task and the Explorer verb.
/// </summary>
public sealed class ShellCoordinator
{
    private const int TrayOpen = 1, TrayNewSession = 2, TrayBackgroundTasks = 3, TraySettings = 4, TrayQuit = 9;

    private readonly IWorkbenchHost _host;
    private readonly IAppSettingsStore _settings;
    private readonly INotificationService _notifications;
    private readonly ITaskbarService _taskbar;
    private readonly IJumpListService _jumpList;
    private readonly IPowerService _power;
    private readonly ITrayIconService _tray;
    private readonly IGlobalHotkeyService _hotkey;
    private readonly IStartupService _startup;
    private readonly ExplorerContextMenu _explorerMenu;
    private readonly ConnectivityMonitor _connectivity;
    private readonly Dictionary<string, IDisposable> _awake = new();
    private DispatcherQueue? _dispatcher;
    private DispatcherQueueDebouncer? _jumpListUpdate;
    private bool _started;
    private string _integrationKey = "";

    public ShellCoordinator(IWorkbenchHost host, IAppSettingsStore settings, INotificationService notifications, ITaskbarService taskbar,
        IJumpListService jumpList, IPowerService power, ITrayIconService tray, IGlobalHotkeyService hotkey, IStartupService startup,
        ExplorerContextMenu explorerMenu, ConnectivityMonitor connectivity)
    {
        _host = host;
        _settings = settings;
        _notifications = notifications;
        _taskbar = taskbar;
        _jumpList = jumpList;
        _power = power;
        _tray = tray;
        _hotkey = hotkey;
        _startup = startup;
        _explorerMenu = explorerMenu;
        _connectivity = connectivity;
    }

    /// <summary>True when closing the last window leaves D1V running in the notification area.</summary>
    public bool KeepsRunning => _settings.Current.TrayIcon && _settings.Current.KeepRunningInBackground && App.Current?.Options.ScreenshotPath is null;

    public void Start()
    {
        if (_started) return;
        _started = true;
        _dispatcher = DispatcherQueue.GetForCurrentThread();
        _jumpListUpdate = new DispatcherQueueDebouncer(_dispatcher, TimeSpan.FromSeconds(1), UpdateJumpList);

        var catalog = _host.Catalog;
        catalog.SessionEvent += OnSessionEvent;
        catalog.Sessions.CollectionChanged += OnSessionsChanged;
        foreach (var session in catalog.Sessions) session.PropertyChanged += OnSessionChanged;
        _notifications.Invoked += action => _dispatcher.TryEnqueue(() => _ = HandleNotificationAsync(action));
        _tray.Activated += () => _dispatcher.TryEnqueue(() => App.Current?.OpenMainWindow());
        _tray.MenuItemInvoked += id => _dispatcher.TryEnqueue(() => OnTrayCommand(id));
        _hotkey.Pressed += () => _dispatcher.TryEnqueue(Summon);
        _settings.Changed += _ => _dispatcher.TryEnqueue(() => ApplyIntegrations());
        _connectivity.Start();

        ApplyIntegrations(initial: true);
        UpdateJumpList();
        UpdateAttention();
        _ = catalog.ConnectAsync();
    }

    public void Stop()
    {
        foreach (var hold in _awake.Values) hold.Dispose();
        _awake.Clear();
        _tray.Hide();
        _hotkey.Unregister();
    }

    // MARK: - Session activity

    private void OnSessionsChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        if (e.NewItems is not null) foreach (ShellSession s in e.NewItems) s.PropertyChanged += OnSessionChanged;
        if (e.OldItems is not null)
            foreach (ShellSession s in e.OldItems)
            {
                s.PropertyChanged -= OnSessionChanged;
                _ = _notifications.ClearSessionAsync(s.Id);
                ReleaseAwake(s.Id);
            }
        _jumpListUpdate?.Trigger();
        UpdateAttention();
    }

    private void OnSessionChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ShellSession.Title) or nameof(ShellSession.UpdatedAt) or nameof(ShellSession.Emoji)) _jumpListUpdate?.Trigger();
        if (e.PropertyName is nameof(ShellSession.State) or nameof(ShellSession.PendingApprovalId) or nameof(ShellSession.IsUnread))
        {
            if (sender is ShellSession session)
            {
                if (session.IsActive) HoldAwake(session.Id); else ReleaseAwake(session.Id);
            }
            UpdateAttention();
        }
    }

    private void OnSessionEvent(SessionEvent e)
    {
        var session = _host.Catalog.Find(e.SessionId);
        if (session is null) return;
        var settings = _settings.Current;
        var onScreen = IsOnScreen(e.SessionId);
        switch (e.Kind)
        {
            case SessionEventKind.TurnStarted:
                HoldAwake(e.SessionId);
                break;
            case SessionEventKind.TurnFinished:
            case SessionEventKind.Failed:
                ReleaseAwake(e.SessionId);
                if (!onScreen) session.IsUnread = true;
                if (settings.NotifyTurnFinished && !(onScreen && settings.NotifyOnlyWhenInactive))
                    _notifications.Show(new SessionNotification(e.SessionId, e.Kind == SessionEventKind.Failed ? AttentionKind.Failed : AttentionKind.TurnFinished,
                        Title(session), e.Summary ?? Loc.Get(e.Kind == SessionEventKind.Failed ? "Toast_Failed" : "Toast_TurnFinished")));
                if (!onScreen && settings.FlashOnAttention) FlashMain();
                break;
            case SessionEventKind.ApprovalRequested:
                if (settings.NotifyNeedsApproval && !(onScreen && settings.NotifyOnlyWhenInactive))
                    ShowApprovalToast(e, session);
                if (!onScreen && settings.FlashOnAttention) FlashMain();
                break;
            case SessionEventKind.ApprovalResolved:
                _ = _notifications.ClearSessionAsync(e.SessionId);
                break;
        }
        UpdateAttention();
    }

    /// <summary>
    /// The toast says what is asked (tool and command or path); Approve is on it only for a low-risk
    /// file edit inside the session's folder, and its buttons carry a ticket bound to that request.
    /// Without the request's content (not loaded yet) it only opens the session.
    /// </summary>
    private void ShowApprovalToast(SessionEvent e, ShellSession session)
    {
        if (_notifications is IApprovalNotifications approvals && _host.Catalog is StoreSessionCatalog catalog
            && catalog.PendingApproval(e.SessionId, e.RequestId) is { } pending)
        {
            approvals.ShowApproval(ApprovalToastPolicy.Build(e.SessionId, Title(session), pending.Folder, pending.Approval));
            return;
        }
        _notifications.Show(new SessionNotification(e.SessionId, AttentionKind.NeedsApproval, Title(session), Loc.Get("Toast_NeedsApproval")));
    }

    private static string Title(ShellSession session) =>
        (string.IsNullOrEmpty(session.Emoji) ? "" : session.Emoji + " ") + (string.IsNullOrWhiteSpace(session.Title) ? session.FolderName : session.Title);

    /// <summary>A window in front shows the session.</summary>
    private static bool IsOnScreen(string sessionId) =>
        App.Current?.Windows.Any(w => w.IsForeground && w.CurrentSession?.Id == sessionId) == true;

    /// <summary>A window came to the front or switched session: what it shows has been seen.</summary>
    public void SessionViewed(ShellWindow window)
    {
        if (!window.IsForeground || window.CurrentSession is not { } session) return;
        session.IsUnread = false;
        if (session.PendingApprovalId is null) _ = _notifications.ClearSessionAsync(session.Id);
        _taskbar.StopFlashing(window.WindowHandle);
        UpdateAttention();
    }

    private void UpdateAttention()
    {
        if (App.Current is null) return;
        var sessions = _host.Catalog.Sessions;
        var needsYou = sessions.Count(s => s.NeedsYou || s.IsUnread);
        var running = sessions.Any(s => s.State == ShellSessionState.Running);
        var settings = _settings.Current;
        foreach (var window in App.Current.Windows)
        {
            var hwnd = window.WindowHandle;
            _taskbar.SetAttentionCount(hwnd, settings.TaskbarBadge && window.Kind == ShellWindowKind.Main ? needsYou : 0);
            var showsRunning = window.Kind == ShellWindowKind.Main ? running : window.CurrentSession?.State == ShellSessionState.Running;
            _taskbar.SetProgress(hwnd, settings.TaskbarProgress && showsRunning ? TaskbarProgress.Indeterminate : TaskbarProgress.None);
        }
        if (_tray.IsVisible)
            _tray.SetTooltip(running ? Loc.Format("Tray_Running", sessions.Count(s => s.State == ShellSessionState.Running)) : "D1V");
    }

    private void FlashMain()
    {
        if (App.Current?.MainWindow is { IsForeground: false } main) _taskbar.Flash(main.WindowHandle);
    }

    private void HoldAwake(string sessionId)
    {
        if (!_settings.Current.KeepAwakeWhileRunning || _awake.ContainsKey(sessionId)) return;
        _awake[sessionId] = _power.KeepAwake(Loc.Get("Power_Reason"));
    }

    private void ReleaseAwake(string sessionId)
    {
        if (_awake.Remove(sessionId, out var hold)) hold.Dispose();
    }

    // MARK: - Toast actions

    public async Task HandleNotificationAsync(NotificationAction action)
    {
        switch (action.Verb)
        {
            case NotificationVerb.Open:
                App.Current?.Route(new ActivationRequest.OpenSession(action.SessionId));
                break;
            case NotificationVerb.Approve:
            case NotificationVerb.Reject:
                try
                {
                    await _host.Catalog.ConnectAsync();
                    // The ticket must match the request still pending (a replaced or changed request, a
                    // toast from an earlier run or made-up arguments do not), and Approve needs a low-risk one.
                    var answered = _host.Catalog is StoreSessionCatalog catalog && action.RequestId is { } ticket
                        && catalog.RespondFromToast(action.SessionId, ticket, action.Verb == NotificationVerb.Approve);
                    if (answered) await _notifications.ClearSessionAsync(action.SessionId);
                    else
                    {
                        Diagnostics.Log("toast answer not used: the request changed, is gone, or needs the window");
                        App.Current?.Route(new ActivationRequest.OpenSession(action.SessionId));
                    }
                }
                catch (Exception e)
                {
                    Diagnostics.Log($"approval from toast failed: {e.Message}");
                    // Could not answer in the background: show the session so the user can.
                    App.Current?.Route(new ActivationRequest.OpenSession(action.SessionId));
                }
                break;
        }
    }

    // MARK: - Integrations

    /// <summary>Brings tray, hotkey, startup and Explorer verb in line with Settings.</summary>
    public void ApplyIntegrations(bool initial = false)
    {
        var settings = _settings.Current;
        if (App.Current?.Options.TouchesSystem != true) return;
        // Settings change often (window placement, panel widths); only act when an integration setting did.
        var key = $"{settings.TrayIcon}|{settings.KeepRunningInBackground}|{settings.GlobalHotkeyEnabled}|{settings.GlobalHotkey}|{settings.StartAtLogin}|{settings.ExplorerContextMenu}|{settings.TaskbarBadge}|{settings.TaskbarProgress}";
        if (key == _integrationKey) return;
        _integrationKey = key;

        if (settings.TrayIcon) _tray.Show("D1V", TrayMenu); else _tray.Hide();

        // The results are kept (and announced) so Settings can say what really happened.
        if (settings.GlobalHotkeyEnabled && HotkeyGesture.Parse(settings.GlobalHotkey) is { } gesture)
        {
            HotkeyRegistered = _hotkey.Register(gesture);
            if (HotkeyRegistered != true) Diagnostics.Log($"hotkey {gesture} is taken by another app");
        }
        else
        {
            _hotkey.Unregister();
            HotkeyRegistered = null;
        }

        _ = SyncStartupAsync(settings.StartAtLogin);

        try
        {
            // IsCurrent: an older command form (or another exe) is rewritten.
            if (settings.ExplorerContextMenu && !_explorerMenu.IsCurrent) _explorerMenu.Install(Loc.Get("Explorer_OpenInD1V"));
            else if (!settings.ExplorerContextMenu && _explorerMenu.IsInstalled) _explorerMenu.Uninstall();
            ExplorerError = null;
        }
        catch (Exception e)
        {
            Diagnostics.Log($"explorer menu: {e.Message}");
            ExplorerError = e.Message;
        }
        IntegrationsChanged?.Invoke();

        // Theme and backdrop are applied by App.WatchAppearance (for every run, not only those touching the system).
        UpdateAttention();
    }

    /// <summary>Whether the global hotkey got registered: false when another app has it; null when it is off.</summary>
    public bool? HotkeyRegistered { get; private set; }

    /// <summary>Why the Explorer menu could not be changed (null when it did, or nothing was asked).</summary>
    public string? ExplorerError { get; private set; }

    /// <summary>Last result of a startup change; the user or policy can refuse it (packaged startup tasks).</summary>
    public bool? StartupState { get; private set; }

    /// <summary>Raised when a result above changed, so an open Settings page can show it.</summary>
    public event Action? IntegrationsChanged;

    private async Task SyncStartupAsync(bool wanted)
    {
        try
        {
            var current = await _startup.IsEnabledAsync();
            StartupState = current == wanted ? current : await _startup.SetEnabledAsync(wanted);
        }
        catch (Exception e)
        {
            Diagnostics.Log($"startup task: {e.Message}");
            StartupState = null;
        }
        IntegrationsChanged?.Invoke();
    }

    private IReadOnlyList<TrayMenuItem> TrayMenu()
    {
        var running = _host.Catalog.Sessions.Count(s => s.State == ShellSessionState.Running);
        var items = new List<TrayMenuItem>
        {
            new(TrayOpen, Loc.Get("Tray_Open")),
            new(TrayNewSession, Loc.Get("Tray_NewSession")),
            new(TrayBackgroundTasks, Loc.Get("Tray_BackgroundTasks")),
            TrayMenuItem.Separator,
        };
        if (running > 0) items.Add(new TrayMenuItem(0, Loc.Format("Tray_Running", running), Enabled: false));
        items.Add(new TrayMenuItem(TraySettings, Loc.Get("Tray_Settings")));
        items.Add(TrayMenuItem.Separator);
        items.Add(new TrayMenuItem(TrayQuit, Loc.Get("Tray_Quit")));
        return items;
    }

    private void OnTrayCommand(int id)
    {
        switch (id)
        {
            case TrayOpen: App.Current?.OpenMainWindow(); break;
            case TrayNewSession: App.Current?.Route(new ActivationRequest.NewSession()); break;
            case TrayBackgroundTasks: App.Current?.Route(new ActivationRequest.BackgroundTasks()); break;
            case TraySettings: App.Current?.ShowSettings(); break;
            case TrayQuit: App.Current?.Exit(); break;
        }
    }

    /// <summary>The global hotkey: show D1V, or hide it when it is already in front.</summary>
    private void Summon()
    {
        if (App.Current is not { } app) return;
        if (app.MainWindow is { IsForeground: true } main && app.Windows.Count == 1) { main.Minimize(); return; }
        app.OpenMainWindow();
    }

    private void UpdateJumpList()
    {
        var content = JumpListModel.Build(_host.Catalog.Sessions.Select(s => s.ToRecent()), Loc.Get("JumpList_Recent"),
            Loc.Get("JumpList_NewSession"), Loc.Get("JumpList_BackgroundTasks"));
        if (App.Current?.Options.TouchesSystem == true) _ = Task.Run(() => _jumpList.Update(content));
    }
}
