using D1V.App.Hosting;
using D1V.App.Services;
using D1V.App.Settings;
using D1V.App.Shell;
using D1V.Platform.Activation;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace D1V.App;

/// <summary>
/// The application: owns the windows, routes activations (first launch and redirected ones), and
/// decides when the process ends (last window closed, unless D1V keeps running in the tray).
/// </summary>
public partial class App : Application
{
    private readonly ActivationRequest _initialRequest;
    private readonly LaunchOptions _options;
    private readonly List<ShellWindow> _windows = [];
    private SettingsWindow? _settingsWindow;

    /// <summary>The Settings window's handle (Windows Hello prompts are parented to it), or zero.</summary>
    public IntPtr SettingsWindowHandle => _settingsWindow is { } w ? WinRT.Interop.WindowNative.GetWindowHandle(w) : IntPtr.Zero;
    private DispatcherQueue? _dispatcher;
    private bool _exiting;

    public App(ActivationRequest request, LaunchOptions options)
    {
        _initialRequest = request;
        _options = options;
        Current = this;
        AppServices.Build(options);
        var settings = AppServices.Get<IAppSettingsStore>().Current;
        var language = string.IsNullOrEmpty(options.Language) ? settings.Language : options.Language;
        Loc.OverrideLanguage(language);
        // The workbench's string tables (Core, Controls, Workbench) follow the same language.
        var effective = string.IsNullOrEmpty(language) ? System.Globalization.CultureInfo.CurrentUICulture.Name : language;
        D1V.Core.Localization.L.Language = effective;
        D1V.Controls.Strings.Language = D1V.Core.Localization.L.IsChinese ? "zh-Hans" : "en-US";
        // The app-wide theme decides what code-built views look up at start; it cannot change later, so
        // windows follow changes live through their content's RequestedTheme (WindowChrome.ApplyAppearance).
        // "System" is resolved now too, so the start-up lookups match what the windows draw.
        _systemDark = AppServices.Get<D1V.Platform.Settings.SystemTheme>().IsDark;
        RequestedTheme = Appearance.Resolve(settings.Theme, _systemDark) == AppTheme.Dark ? ApplicationTheme.Dark : ApplicationTheme.Light;
        InitializeComponent();
        // D1V_TRACE_EXCEPTIONS=1 logs every managed exception as it is thrown, for crashes that end in
        // native code (0xc000027b) before UnhandledException sees them.
        if (Environment.GetEnvironmentVariable("D1V_TRACE_EXCEPTIONS") == "1")
            AppDomain.CurrentDomain.FirstChanceException += (_, e) => Diagnostics.Log($"thrown: {e.Exception.GetType().Name}: {e.Exception.Message}\n{Environment.StackTrace}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Diagnostics.Log($"fatal: {e.ExceptionObject}");
        UnhandledException += (_, e) =>
        {
            System.Diagnostics.Debug.WriteLine($"Unhandled: {e.Exception}");
            Diagnostics.Log($"unhandled: {e.Exception}");
            AppServices.Crashes.Write(e.Exception, "XAML UnhandledException", fatal: false, dump: false);
            // A failing view should not take the sessions (and their terminals) down with it, but
            // what it showed may be half-applied: the windows say so and offer to reload.
            e.Handled = true;
            // From the store's or the reducer's code: the session's state may be half-applied, so it
            // is read again from the daemon (events.list), not only redrawn.
            ReportFailure(rebuildState: D1V.Core.Store.StoreFailure.IsFromStore(e.Exception));
        };
        // Async event handlers catch their own failures (AsyncHandler) and land here instead.
        D1V.Controls.AsyncHandler.Failed += (error, where) =>
        {
            Diagnostics.Log($"handler {where} failed: {error}");
            AppServices.Crashes.Write(error, "Handler " + where, fatal: false, dump: false);
            ReportFailure(rebuildState: D1V.Core.Store.StoreFailure.IsFromStore(error));
        };
    }

    private long _lastFailureBar;

    /// <summary>
    /// Shows the "something went wrong" bar in every window, at most every few seconds (a failing
    /// render loop must not flood). With <paramref name="rebuildState"/> the sessions the windows show
    /// are read again from the daemon first (the failure came from the store or the reducer).
    /// </summary>
    public void ReportFailure(bool rebuildState = false)
    {
        var now = Environment.TickCount64;
        if (now - _lastFailureBar < 5000 && !rebuildState) return;
        _lastFailureBar = now;
        void Show()
        {
            foreach (var window in _windows)
            {
                try { window.ShowFailure(rebuildState); } catch (Exception) { }
            }
        }
        if (_dispatcher is { HasThreadAccess: false } dispatcher) dispatcher.TryEnqueue(Show);
        else Show();
    }

    public static new App? Current { get; private set; }

    public LaunchOptions Options => _options;
    public IReadOnlyList<ShellWindow> Windows => _windows;
    public ShellWindow? MainWindow => _windows.FirstOrDefault(w => w.Kind == ShellWindowKind.Main);
    public DispatcherQueue Dispatcher => _dispatcher!;

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _dispatcher = DispatcherQueue.GetForCurrentThread();
        AppServices.StartRelease(_dispatcher, _options);
        var identity = AppServices.Get<IAppIdentity>();
        // Unpackaged: point d1v:// at this exe (the MSIX declares it in the manifest).
        if (!identity.IsPackaged && _options.TouchesSystem)
        {
            try { AppServices.Get<ProtocolRegistration>().Register(); } catch (Exception e) { Diagnostics.Log($"protocol: {e.Message}"); }
            // d1vai:// brings a web sign-in back from the browser.
            AppServices.RegisterSignInProtocol();
        }

        // Images are scaled and re-encoded before sending (ComposerImageEncoder on the Mac), and
        // encoded copies older than a week leave the outbox (WorkbenchComposer.swift).
        D1V.Core.Composer.ComposerCenter.Shared.ImagePreparer = new D1V.Platform.Storage.WicImagePreparer();
        D1V.Core.Composer.ComposerOutbox.PruneOnce();
        // Archiving a session whose worktree has changes keeps the worktree: say so (WorktreeKeptAlert).
        var store = AppServices.Get<D1V.Workbench.Common.WorkbenchServices>().Store;
        store.WorktreeKept += (path, reason) =>
            _dispatcher.TryEnqueue(() => (MainWindow ?? _windows.FirstOrDefault())?.ShowWorktreeKept(path, reason));
        // A session whose events could not be applied is being read again: say so (no reload needed).
        store.TranscriptFailed += (sessionId, error) =>
        {
            Diagnostics.Log($"transcript of {sessionId} failed, rebuilding: {error}");
            AppServices.Crashes.Write(error, "Transcript reducer", fatal: false, dump: false);
            ReportFailure();
        };

        WatchAppearance();
        var coordinator = AppServices.Get<ShellCoordinator>();
        coordinator.Start();

        var plan = StartupPlan.For(_initialRequest, coordinator.KeepsRunning);
        if (plan.AnswerNotificationInBackground && _initialRequest is ActivationRequest.Notification background)
        {
            // A toast button started the app: answer and leave, unless something keeps it running.
            _ = coordinator.HandleNotificationAsync(background.Action).ContinueWith(_ =>
                _dispatcher.TryEnqueue(() => { if (_windows.Count == 0 && !coordinator.KeepsRunning) Exit(); }));
            return;
        }
        // Started at sign-in with the tray on: stay out of sight.
        if (plan.Window == StartupWindow.None) return;

        ShellWindow main;
        if (plan.Window == StartupWindow.MinimizedWithoutActivation)
        {
            // Started at sign-in with the tray off: on the taskbar, minimised, never activated. The
            // request is not routed (its default branch would bring the window to the front).
            main = OpenMainWindow(activate: false, minimized: true);
        }
        else
        {
            main = OpenMainWindow();
            if (plan.RouteRequest) Route(_initialRequest);
        }

        ApplyDevelopmentArguments(main);

        if (_options.ScreenshotPath is { } path)
        {
            // `--settings <page> --screenshot` captures the Settings window instead of the main one.
            if (_initialRequest is ActivationRequest.OpenSettings && _settingsWindow is { } settingsWindow)
                _ = Screenshot.CaptureWhenReadyAsync(settingsWindow.RootElement, path, _options.ExitAfterScreenshot);
            else
                _ = Screenshot.CaptureWhenReadyAsync(main, path, _options.ExitAfterScreenshot);
        }
    }

    /// <summary>
    /// Arguments for scripts and manual testing: <c>--pane changes|files|terminal|tasks|sidechat</c>
    /// opens a side panel tab of the session shown.
    /// </summary>
    private void ApplyDevelopmentArguments(ShellWindow main)
    {
        // A link activation carries nothing but the link.
        if (_options.FromLink) return;
        var args = Environment.GetCommandLineArgs();
        var paneIndex = Array.FindIndex(args, a => a.Equals("--pane", StringComparison.OrdinalIgnoreCase));
        if (paneIndex >= 0 && paneIndex + 1 < args.Length && ParsePane(args[paneIndex + 1]) is { } pane)
            main.OpenSidePane(pane);
    }

    public static D1V.Core.Workbench.InspectorPane? ParsePane(string text) => text.ToLowerInvariant() switch
    {
        "changes" => D1V.Core.Workbench.InspectorPane.Changes,
        "files" => D1V.Core.Workbench.InspectorPane.Files,
        "terminal" => D1V.Core.Workbench.InspectorPane.Terminal,
        "tasks" => D1V.Core.Workbench.InspectorPane.Tasks,
        "sidechat" or "side-chat" => D1V.Core.Workbench.InspectorPane.SideChat,
        _ => null,
    };

    /// <summary>Another launch was redirected here (jump list, link, Explorer verb, toast, second start).</summary>
    public void OnRedirectedActivation(AppActivationArguments args)
    {
        _dispatcher?.TryEnqueue(() =>
        {
            var request = ActivationTranslator.Translate(args, new ActivationRequest.Launch());
            if (request is ActivationRequest.Notification { Action.IsBackground: true } n)
            {
                _ = AppServices.Get<ShellCoordinator>().HandleNotificationAsync(n.Action);
                return;
            }
            Route(request);
        });
    }

    /// <summary>Does what an activation asks, in the right window.</summary>
    public void Route(ActivationRequest request)
    {
        switch (request)
        {
            case ActivationRequest.OpenSession open when open.NewWindow:
                OpenSessionWindow(open.SessionId);
                break;
            case ActivationRequest.OpenSession open:
                (MainWindow ?? OpenMainWindow()).ShowSession(open.SessionId, bringToFront: true);
                break;
            case ActivationRequest.NewSession newSession:
                // From a link, the Explorer verb, the jump list or the tray: the page starts in Ask and,
                // with a folder, waits for the user to confirm it (WorkbenchHost.MarkExternal).
                (MainWindow ?? OpenMainWindow()).ShowNewSession(WorkbenchHost.MarkExternal(new NewSessionRequest(newSession.Folder, newSession.Prompt)), bringToFront: true);
                break;
            case ActivationRequest.OpenSettings settings:
                ShowSettings(settings.Page);
                break;
            case ActivationRequest.BackgroundTasks:
                (MainWindow ?? OpenMainWindow()).ShowBackgroundTasks(bringToFront: true);
                break;
            case ActivationRequest.Notification notification:
                _ = AppServices.Get<ShellCoordinator>().HandleNotificationAsync(notification.Action);
                break;
            case ActivationTranslator.ShareActivation share:
                _ = ReceiveShareAsync(share);
                break;
            case ActivationRequest.SignInCallback callback:
                // The browser finished a web sign-in: the account checks it belongs to one started here.
                (MainWindow ?? OpenMainWindow()).BringToFront();
                _ = AppServices.Get<IWorkbenchHost>().HandleSignInCallbackAsync(callback.Url);
                break;
            case ActivationRequest.Invalid invalid:
                Diagnostics.Log($"ignored activation: {invalid.Reason}");
                (MainWindow ?? OpenMainWindow()).BringToFront();
                break;
            default:
                (MainWindow ?? OpenMainWindow()).BringToFront();
                break;
        }
    }

    private async Task ReceiveShareAsync(ActivationTranslator.ShareActivation share)
    {
        var operation = share.Operation;
        operation.ReportStarted();
        var payload = await AppServices.Get<D1V.Platform.Storage.IDropService>().ReadAsync(operation.Data);
        string? text = payload.Text;
        if (text is null && operation.Data.Contains(global::Windows.ApplicationModel.DataTransfer.StandardDataFormats.WebLink))
            text = (await operation.Data.GetWebLinkAsync()).ToString();
        operation.ReportCompleted();
        var attachments = payload.Files.Concat(payload.Images).ToList();
        // A shared folder gets the same check as a link's (local drive only, no UNC or device paths);
        // the page treats the share like a link: Ask, and the folder confirmed before it is read.
        var folder = payload.Folders.Select(ActivationParser.NormalizeFolder).FirstOrDefault(f => f is not null);
        if (payload.Folders.Count > 0 && folder is null) Diagnostics.Log("share: folder refused (not a local drive path)");
        (MainWindow ?? OpenMainWindow()).ShowNewSession(WorkbenchHost.MarkExternal(new NewSessionRequest(folder, text, attachments)), bringToFront: true);
    }

    /// <param name="activate">Show and activate it (bring an existing one to the front).</param>
    /// <param name="minimized">With <paramref name="activate"/> false: show a new window minimised, without activating it.</param>
    public ShellWindow OpenMainWindow(bool activate = true, bool minimized = false)
    {
        if (MainWindow is { } existing)
        {
            if (activate) existing.BringToFront();
            return existing;
        }
        var window = new ShellWindow(ShellWindowKind.Main, null);
        Track(window);
        if (activate) window.Activate();
        else if (minimized) window.ShowMinimizedWithoutActivating();
        else window.AppWindow.Show(false);
        return window;
    }

    /// <summary>A session in its own window (WorkbenchSessionWindow on the Mac); one per session.</summary>
    public ShellWindow OpenSessionWindow(string sessionId)
    {
        var existing = _windows.FirstOrDefault(w => w.Kind == ShellWindowKind.Session && w.SessionId == sessionId);
        if (existing is not null)
        {
            existing.BringToFront();
            return existing;
        }
        var window = new ShellWindow(ShellWindowKind.Session, sessionId);
        Track(window);
        window.Activate();
        return window;
    }

    private void Track(ShellWindow window)
    {
        _windows.Add(window);
        var coordinator = AppServices.Get<ShellCoordinator>();
        window.ForegroundChanged += coordinator.SessionViewed;
        window.SessionShown += coordinator.SessionViewed;
        window.Closed += (_, _) =>
        {
            _windows.Remove(window);
            if (_windows.Count == 0 && !AppServices.Get<ShellCoordinator>().KeepsRunning) Exit();
        };
    }

    public void ShowSettings(string? page = null)
    {
        if (_settingsWindow is null)
        {
            _settingsWindow = new SettingsWindow();
            _settingsWindow.Closed += (_, _) => _settingsWindow = null;
        }
        _settingsWindow.Navigate(page);
        _settingsWindow.Activate();
    }

    /// <summary>Quits for real (tray menu "Quit", or the last window closed without background mode).</summary>
    public new void Exit()
    {
        if (_exiting) return;
        _exiting = true;
        foreach (var window in _windows.ToList()) window.CloseForExit();
        _settingsWindow?.Close();
        AppServices.Get<ShellCoordinator>().Stop();
        AppServices.StopRelease();
        base.Exit();
    }

    private bool _systemDark;
    private (AppTheme, BackdropKind) _appearance;

    /// <summary>
    /// Theme and backdrop follow Settings at once, in every window (isolated and test runs too), and
    /// with "System" they follow the system's light/dark mode as it changes.
    /// </summary>
    private void WatchAppearance()
    {
        var settings = AppServices.Get<IAppSettingsStore>();
        _appearance = (settings.Current.Theme, settings.Current.Backdrop);
        settings.Changed += _ => _dispatcher?.TryEnqueue(() =>
        {
            var appearance = (settings.Current.Theme, settings.Current.Backdrop);
            if (appearance == _appearance) return;
            _appearance = appearance;
            ApplyAppearance();
        });
        var system = AppServices.Get<D1V.Platform.Settings.SystemTheme>();
        system.Changed += () => _dispatcher?.TryEnqueue(() =>
        {
            var dark = system.IsDark;
            if (dark == _systemDark) return;
            _systemDark = dark;
            if (settings.Current.Theme == AppTheme.System) ApplyAppearance();
        });
    }

    /// <summary>Applies appearance settings to every open window. One window failing does not stop the others.</summary>
    public void ApplyAppearance()
    {
        foreach (var window in _windows.ToList())
        {
            try { window.ApplyAppearance(); }
            catch (Exception e) { Diagnostics.Log($"appearance: {e}"); }
        }
        try { _settingsWindow?.ApplyAppearance(); }
        catch (Exception e) { Diagnostics.Log($"appearance (settings): {e}"); }
    }
}

/// <summary>
/// The app's log in %LOCALAPPDATA%\D1V\logs\app.log, for what the user cannot see (activation,
/// integration errors): size-capped and redacted (D1V.Platform.Diagnostics.AppLog).
/// </summary>
public static class Diagnostics
{
    public static void Log(string message) => D1V.Platform.Diagnostics.AppLog.Write(message);
}
