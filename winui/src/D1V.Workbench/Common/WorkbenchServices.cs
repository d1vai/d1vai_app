using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Platform.Shell;
using D1V.Platform.Storage;
using D1V.Platform.SystemServices;
using D1V.Workbench.Inspector;
using D1V.Workbench.Onboarding;

namespace D1V.Workbench.Common;

/// <summary>Where the workbench views send the user (implemented by the shell's window, or the demo host).</summary>
public interface IWorkbenchNavigator
{
    void ShowSession(string sessionId);
    void ShowNewSession(string? folder);
    void ShowBackgroundTasks();
    /// <summary>Opens the Background Tasks page with this task selected (the session's task list).</summary>
    void ShowBackgroundTask(string taskId);
    /// <summary>Opens (or selects) a side panel tab of the current session.</summary>
    void OpenPane(InspectorPane pane);
    void OpenSessionInNewWindow(string sessionId);
    /// <summary>A cloud page (projects, community, a project's chat): a placeholder in this build.</summary>
    void ShowCloudPage(CloudPage page);
    /// <summary>The workbench settings (model providers, defaults, permissions).</summary>
    void ShowSettings();
    /// <summary>The window's HWND, for pickers.</summary>
    IntPtr WindowHandle { get; }
}

/// <summary>Everything the sidebar, New Session page, side panel panes, task page, settings and entry screens need, created once per app.</summary>
public sealed class WorkbenchServices
{
    public required LocalAgentStore Store { get; init; }
    /// <summary>Core's settings (collapse state, tabs, model and permission memory, recents, local-only).</summary>
    public required ISettingsStore Settings { get; init; }
    public required IOnlineState Online { get; init; }
    public required IWorkbenchFileSystem Files { get; init; }
    public required IShellLauncher Launcher { get; init; }
    public required IFilePickerService Picker { get; init; }
    public IDropService? Drops { get; init; }
    public bool IsDemo { get; init; }
    /// <summary>The D1V account (sign-in, plan); null in builds or tests without one.</summary>
    public D1V.Core.Account.AccountStore? Account { get; init; }
    /// <summary>Opens a web sign-in page in the system browser (D1V.Platform.Auth); false when nothing opened.</summary>
    public Func<Uri, bool>? OpenSignInPage { get; init; }

    private EntryModel? _entry;
    private InspectorModel? _inspector;
    private FilesBrowserCache? _filesCache;

    public EntryModel Entry => _entry ??= new EntryModel(Settings, Online, Store, Account, OpenSignInPage);
    public InspectorModel Inspector => _inspector ??= new InspectorModel(Store, Settings);
    public FilesBrowserCache FilesCache => _filesCache ??= new FilesBrowserCache(Files, Store.Dispatcher);
}

/// <summary>Platform's ConnectivityMonitor as an <see cref="IOnlineState"/>, raising on the UI thread.</summary>
public sealed class ConnectivityOnlineState : IOnlineState
{
    private readonly ConnectivityMonitor _monitor;

    public ConnectivityOnlineState(ConnectivityMonitor monitor, IUiDispatcher ui)
    {
        _monitor = monitor;
        monitor.Changed += online => ui.Post(() => Changed?.Invoke(online));
    }

    public bool IsOnline => _monitor.IsOnline;
    public event Action<bool>? Changed;
}
