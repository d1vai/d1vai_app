using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using D1V.Core.Workbench;
using D1V.Platform.Shell;
using D1V.Workbench.Inspector;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Sidebar;
using Microsoft.UI.Xaml;

namespace D1V.App.Hosting;

// The seam between the shell (windows, title bar, sidebar chrome, platform services) and the
// workbench views (transcript, composer, session list, side panel, pages, model settings).
// AppServices.ConfigureWorkbench registers the one IWorkbenchHost (WorkbenchHost), over the real
// daemon or, with --demo, over D1V.Core's demo daemon.

public enum ShellSessionState { Idle, Running, Waiting, Failed, Done, Interrupted }

/// <summary>
/// A session as the shell shows it: sidebar row, title bar, jump list, toasts. The workbench keeps
/// these up to date from D1V.Core's store (on the UI thread); the shell only reads them, except
/// <see cref="Title"/>/<see cref="Emoji"/> which it edits through <see cref="ISessionCatalog"/>.
/// </summary>
public sealed class ShellSession : INotifyPropertyChanged
{
    private string _title = "";
    private string? _emoji;
    private string _folder = "";
    private string? _branch;
    private bool _isWorktree;
    private ShellSessionState _state;
    private int _colorIndex;
    private DateTimeOffset _updatedAt = DateTimeOffset.Now;
    private string? _pendingApprovalId;
    private int _backgroundTasks;
    private bool _isUnread;

    public ShellSession(string id) => Id = id;

    public string Id { get; }
    public string Title { get => _title; set => Set(ref _title, value); }
    public string? Emoji { get => _emoji; set => Set(ref _emoji, value); }
    public string Folder { get => _folder; set { if (Set(ref _folder, value)) OnPropertyChanged(nameof(FolderName)); } }
    public string? Branch { get => _branch; set => Set(ref _branch, value); }
    public bool IsWorktree { get => _isWorktree; set => Set(ref _isWorktree, value); }
    public ShellSessionState State { get => _state; set { if (Set(ref _state, value)) OnPropertyChanged(nameof(IsActive)); } }
    /// <summary>Index into the twelve-colour session palette (WorkbenchTheme.sessionPalette).</summary>
    public int ColorIndex { get => _colorIndex; set => Set(ref _colorIndex, value); }
    public DateTimeOffset UpdatedAt { get => _updatedAt; set => Set(ref _updatedAt, value); }
    /// <summary>The id of the permission request waiting for the user, if any.</summary>
    public string? PendingApprovalId { get => _pendingApprovalId; set { if (Set(ref _pendingApprovalId, value)) OnPropertyChanged(nameof(NeedsYou)); } }
    public int BackgroundTasks { get => _backgroundTasks; set => Set(ref _backgroundTasks, value); }
    /// <summary>A turn finished while the session was not on screen.</summary>
    public bool IsUnread { get => _isUnread; set { if (Set(ref _isUnread, value)) OnPropertyChanged(nameof(NeedsYou)); } }

    public string FolderName => JumpListModel.FolderName(Folder);
    public bool IsActive => State is ShellSessionState.Running or ShellSessionState.Waiting;
    public bool NeedsYou => PendingApprovalId is not null || State == ShellSessionState.Waiting;

    public RecentSession ToRecent() => new(Id, Title, Emoji, Folder, UpdatedAt);

    public event PropertyChangedEventHandler? PropertyChanged;

    private bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        OnPropertyChanged(name);
        return true;
    }

    private void OnPropertyChanged(string? name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

public enum SessionEventKind { TurnStarted, TurnFinished, ApprovalRequested, ApprovalResolved, Failed }

/// <summary>Something happened in a session that the shell reacts to (toast, badge, progress, keep-awake).</summary>
public sealed record SessionEvent(SessionEventKind Kind, string SessionId, string? Summary = null, string? RequestId = null);

public enum ConnectionStatus { Connecting, Connected, Disconnected, NotInstalled }

/// <summary>The sessions and the actions the shell needs on them. Implemented by the workbench over D1V.Core.</summary>
public interface ISessionCatalog
{
    /// <summary>All sessions, changed only on the UI thread.</summary>
    ObservableCollection<ShellSession> Sessions { get; }

    ConnectionStatus Connection { get; }
    event Action<ConnectionStatus>? ConnectionChanged;

    /// <summary>Raised on the UI thread.</summary>
    event Action<SessionEvent>? SessionEvent;

    ShellSession? Find(string id);
    Task RenameAsync(string sessionId, string title);
    Task SetEmojiAsync(string sessionId, string? emoji);
    Task InterruptAsync(string sessionId);
    Task DeleteAsync(string sessionId);

    /// <summary>Answers a permission request (toast buttons call this, possibly with no window open).</summary>
    Task RespondToApprovalAsync(string sessionId, string requestId, bool approve);

    /// <summary>Connects (starting the daemon when needed). Idempotent.</summary>
    Task ConnectAsync(CancellationToken cancellationToken = default);
}

/// <summary>What the New Session page starts with (from the sidebar, a d1v:// link, the Explorer verb or a share).</summary>
public sealed record NewSessionRequest(string? Folder = null, string? Prompt = null, IReadOnlyList<string>? Attachments = null);

/// <summary>What a window offers the workbench views: where they can send the user (implemented by <c>ShellWindow</c>).</summary>
public interface IShellContext
{
    /// <summary>Shows a session in the window this view lives in.</summary>
    void ShowSession(string sessionId);
    void ShowNewSession(NewSessionRequest request);
    void ShowBackgroundTasks();
    /// <summary>A cloud page (projects, community): a placeholder in this build.</summary>
    void ShowCloudPage(CloudPage page);
    /// <summary>Opens (or selects) a side panel tab of the current session (slash commands like /tasks, /btw).</summary>
    void OpenSidePane(InspectorPane pane);
    /// <summary>Opens the Settings window at a page (<c>providers</c>, <c>general</c> …).</summary>
    void ShowSettings(string? page);
    void OpenSessionInNewWindow(string sessionId);
    /// <summary>The HWND of the window, for pickers and Windows Hello.</summary>
    IntPtr WindowHandle { get; }
    XamlRoot? XamlRoot { get; }
}

/// <summary>A session's transcript and the composer under it, made together so that they talk to each other.</summary>
public sealed record ConversationParts(UIElement Transcript, UIElement Composer);

/// <summary>
/// The workbench views (D1V.Workbench) over a store: the real daemon, or Core's demo daemon in
/// <c>--demo</c>. The shell asks for them as it needs them; each call returns a new element.
/// </summary>
public interface IWorkbenchHost
{
    ISessionCatalog Catalog { get; }

    /// <summary>True in demo mode (scripted daemon, in-memory files).</summary>
    bool IsDemo { get; }

    /// <summary>The transcript (scrolling; it keeps its text in the reading column) and the composer.</summary>
    ConversationParts CreateConversation(ShellSession session, IShellContext context);

    /// <summary>The side panel of a window: its tabs follow the session shown with <see cref="InspectorView.ShowSession"/>.</summary>
    InspectorView CreateSidePanel(IShellContext context, Func<string, FrameworkElement?> terminalFactory);

    UIElement CreateNewSessionPage(NewSessionRequest request, IShellContext context);

    UIElement CreateBackgroundTasksPage(IShellContext context);

    /// <summary>The dialog that imports other coding agents' conversations.</summary>
    Task ShowSessionImportAsync(IShellContext context);

    UIElement CreateCloudPage(CloudPage page);

    /// <summary>The sidebar's session list (folder groups, forks, rename, context menus).</summary>
    SessionListView CreateSessionList(IShellContext context);
    UIElement CreateUsageFooter();

    /// <summary>A Settings page the workbench owns (<c>providers</c>), or null for the shell's own pages.</summary>
    UIElement? CreateSettingsPage(string pageKey);

    /// <summary>The entry screen (sign in, or use the local workbench without an account) while it is due, else null.</summary>
    UIElement? CreateEntryView();

    /// <summary>The entry screen was dismissed or asked for again (on the UI thread).</summary>
    event Action? EntryChanged;

    /// <summary>"Sign In" in the account menu: back to the entry screen.</summary>
    void ShowEntry();

    /// <summary>The sidebar's account row: name and plan, or "Not signed in".</summary>
    D1V.Workbench.Onboarding.AccountSummary Account { get; }

    /// <summary>The account changed (signed in or out, user or plan loaded), on the UI thread.</summary>
    event Action? AccountChanged;

    /// <summary>Ends the D1V session (the caller asked first). The local workbench keeps its sessions.</summary>
    void SignOut();

    /// <summary>A <c>d1vai://login</c> callback reached the app: finishes the web sign-in waiting for it.</summary>
    Task HandleSignInCallbackAsync(Uri url);

    /// <summary>Marks the session the main window shows (the sidebar highlights it); null for a page.</summary>
    void SelectSession(string? sessionId);

    /// <summary>The workbench selected a session by itself (a fork it just made): the main window shows it.</summary>
    event Action<string>? SessionSelected;
}
