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
        // The app-wide theme decides what code-built views look up; windows follow changes live via RequestedTheme.
        if (settings.Theme == AppTheme.Light) RequestedTheme = ApplicationTheme.Light;
        else if (settings.Theme == AppTheme.Dark) RequestedTheme = ApplicationTheme.Dark;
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
            // A failing view should not take the sessions (and their terminals) down with it.
            e.Handled = true;
        };
    }

    public static new App? Current { get; private set; }

    public LaunchOptions Options => _options;
    public IReadOnlyList<ShellWindow> Windows => _windows;
    public ShellWindow? MainWindow => _windows.FirstOrDefault(w => w.Kind == ShellWindowKind.Main);
    public DispatcherQueue Dispatcher => _dispatcher!;

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _dispatcher = DispatcherQueue.GetForCurrentThread();
        var identity = AppServices.Get<IAppIdentity>();
        // Unpackaged: point d1v:// at this exe (the MSIX declares it in the manifest).
        if (!identity.IsPackaged && _options.TouchesSystem)
        {
            try { AppServices.Get<ProtocolRegistration>().Register(); } catch (Exception e) { Diagnostics.Log($"protocol: {e.Message}"); }
        }

        var coordinator = AppServices.Get<ShellCoordinator>();
        coordinator.Start();

        if (_initialRequest is ActivationRequest.Notification { Action.IsBackground: true } background)
        {
            // A toast button started the app: answer and leave, unless something keeps it running.
            _ = coordinator.HandleNotificationAsync(background.Action).ContinueWith(_ =>
                _dispatcher.TryEnqueue(() => { if (_windows.Count == 0 && !coordinator.KeepsRunning) Exit(); }));
            return;
        }
        if (_initialRequest is ActivationRequest.Background && coordinator.KeepsRunning)
        {
            // Started at sign-in with the tray on: stay out of sight.
            return;
        }

        var main = OpenMainWindow(activate: _initialRequest is not ActivationRequest.Background);
        if (_initialRequest is ActivationRequest.Background) main.Minimize();
        Route(_initialRequest);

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
                (MainWindow ?? OpenMainWindow()).ShowNewSession(new NewSessionRequest(newSession.Folder, newSession.Prompt), bringToFront: true);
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
        (MainWindow ?? OpenMainWindow()).ShowNewSession(new NewSessionRequest(payload.Folders.FirstOrDefault(), text, attachments), bringToFront: true);
    }

    public ShellWindow OpenMainWindow(bool activate = true)
    {
        if (MainWindow is { } existing)
        {
            if (activate) existing.BringToFront();
            return existing;
        }
        var window = new ShellWindow(ShellWindowKind.Main, null);
        Track(window);
        if (activate) window.Activate();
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
        base.Exit();
    }

    /// <summary>Applies appearance settings to every open window.</summary>
    public void ApplyAppearance()
    {
        foreach (var window in _windows) window.ApplyAppearance();
        _settingsWindow?.ApplyAppearance();
    }
}

/// <summary>A small log in %LOCALAPPDATA%\D1V\logs\app.log, for what the user cannot see (activation, integration errors).</summary>
public static class Diagnostics
{
    private static readonly object Lock = new();

    public static void Log(string message)
    {
        try
        {
            var path = Path.Combine(AppPaths.AppDataRoot(), "logs", "app.log");
            lock (Lock)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                if (File.Exists(path) && new FileInfo(path).Length > 1_000_000) File.Move(path, path + ".1", overwrite: true);
                File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {message}{Environment.NewLine}");
            }
        }
        catch (Exception) { }
    }
}
