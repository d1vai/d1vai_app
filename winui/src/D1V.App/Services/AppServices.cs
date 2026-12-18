using D1V.App.Hosting;
using D1V.Platform.Activation;
using D1V.Platform.Daemon;
using D1V.Platform.Notifications;
using D1V.Platform.Security;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Storage;
using D1V.Platform.SystemServices;
using D1V.Platform.Terminal;
using D1V.Platform.Tray;
using Microsoft.Extensions.DependencyInjection;

namespace D1V.App.Services;

/// <summary>
/// The composition root. Every platform service is registered behind its interface, so tests can
/// swap any of them. The workbench views are registered by <see cref="ConfigureWorkbench"/>
/// (AppServices.Workbench.cs): over the real daemon, or over D1V.Core's demo daemon with <c>--demo</c>.
/// </summary>
public static partial class AppServices
{
    private static ServiceProvider? _provider;
    private static AppNotificationService? _notifications;

    public static IServiceProvider Provider => _provider ?? throw new InvalidOperationException("AppServices.Build has not run");

    public static T Get<T>() where T : notnull => Provider.GetRequiredService<T>();

    /// <summary>Created before the XAML app (Program.Main registers the toast activator with it).</summary>
    public static AppNotificationService Notifications =>
        _notifications ??= new AppNotificationService(() => new NotificationStrings(Loc.Get("Toast_Approve"), Loc.Get("Toast_Reject"), Loc.Get("Toast_Open")))
        {
            Log = message => Diagnostics.Log(message),
            // Unpackaged: the name and icon Windows shows for D1V's toasts (packaged: the manifest's).
            UnpackagedDisplayName = AppIdentity.DetectPackaged() ? null : "D1V",
            UnpackagedIconPath = AppIdentity.DetectPackaged() ? null : NotificationIconPath(),
        };

    /// <summary>A PNG for the toast icon when one is beside the exe, else the app's .ico.</summary>
    private static string NotificationIconPath()
    {
        var assets = Path.Combine(AppContext.BaseDirectory, "Assets");
        var png = Path.Combine(assets, "Square44x44Logo.targetsize-256_altform-unplated.png");
        return File.Exists(png) ? png : Path.Combine(assets, "D1V.ico");
    }

    static partial void ConfigureWorkbench(IServiceCollection services, LaunchOptions options);

    public static void Build(LaunchOptions options)
    {
        var services = new ServiceCollection();
        var identity = new AppIdentity();
        services.AddSingleton<IAppIdentity>(identity);
        services.AddSingleton(options);

        // Screenshot runs use throwaway settings so they never move the user's windows.
        services.AddSingleton<IAppSettingsStore>(options.ScreenshotPath is not null
            ? new InMemoryAppSettingsStore(ScreenshotSettings(options))
            : new JsonAppSettingsStore(JsonAppSettingsStore.DefaultPath()));

        // Shell integration
        services.AddSingleton<IUserRegistry, CurrentUserRegistry>();
        services.AddSingleton<INotificationService>(_ => Notifications);
        services.AddSingleton<ITaskbarService>(_ => new TaskbarService(n => Loc.Format("Taskbar_NeedsYou", n)));
        services.AddSingleton<IJumpListService>(_ => new ShellJumpListService(identity.LaunchExecutable, identity.IsPackaged ? null : identity.AppUserModelId));
        services.AddSingleton(sp => new ExplorerContextMenu(sp.GetRequiredService<IUserRegistry>(), identity.LaunchExecutable));
        services.AddSingleton(sp => new ProtocolRegistration(sp.GetRequiredService<IUserRegistry>(), identity.LaunchExecutable));
        services.AddSingleton<IStartupService>(sp => identity.IsPackaged
            ? new PackagedStartupService()
            : new RunKeyStartupService(sp.GetRequiredService<IUserRegistry>(), identity.LaunchExecutable));
        services.AddSingleton(_ => new ShellMessageWindow(Path.Combine(AppContext.BaseDirectory, "Assets", "D1V.ico")));
        services.AddSingleton<ITrayIconService>(sp => sp.GetRequiredService<ShellMessageWindow>());
        services.AddSingleton<IGlobalHotkeyService>(sp => sp.GetRequiredService<ShellMessageWindow>());
        services.AddSingleton<IShellLauncher, ShellLauncher>();

        // Security, power, network, updates
        services.AddSingleton<IUserConsentService, WindowsHelloConsentService>();
        services.AddSingleton<ISecretStore>(_ => new DpapiSecretStore(Path.Combine(AppPaths.AppDataRoot(), "secrets")));
        services.AddSingleton<IPowerService, PowerRequestService>();
        services.AddSingleton(_ => new ConnectivityMonitor(new SystemNetworkPath()));
        services.AddSingleton(_ => new SystemTheme());
        services.AddSingleton<IUpdateService>(_ => identity.IsPackaged ? new AppInstallerUpdateService() : Updates);

        // Files
        services.AddSingleton<IFolderAdvisor, FolderAdvisor>();
        services.AddSingleton<IDropService>(_ => new DropService(Path.Combine(AppPaths.AppDataRoot(), "attachments")));
        services.AddSingleton<IFilePickerService, FilePickerService>();

        // Daemon
        var daemonOptions = DaemonOptions.Default() with { };
        // --data-root: test mode only, a local drive path only (the parser already enforces both; checked again here).
        if (options.TestMode && !options.FromLink && options.DataRoot is { Length: > 0 } root && ActivationParser.IsLocalDrivePath(root))
            daemonOptions = daemonOptions with { DataRoot = root };
        services.AddSingleton(daemonOptions);
        services.AddSingleton<IDaemonService>(_ => DaemonSupervisor.CreateDefault(daemonOptions));
        services.AddSingleton<D1V.Core.Transport.IDaemonEndpointResolver>(_ => new DaemonEndpointResolver(daemonOptions, new DaemonLocator()));
        services.AddSingleton<IDaemonStreamFactory>(sp => sp.GetRequiredService<IDaemonService>());

        // Terminal: one ConPTY shell per session, kept while the app runs.
        services.AddSingleton<IPtyFactory, PseudoConsoleFactory>();
        services.AddSingleton<IShellLocator, DefaultShellLocator>();
        services.AddSingleton(sp =>
        {
            var factory = sp.GetRequiredService<IPtyFactory>();
            var shells = sp.GetRequiredService<IShellLocator>();
            var settings = sp.GetRequiredService<IAppSettingsStore>();
            var secrets = sp.GetRequiredService<ISecretStore>();
            var seal = sp.GetRequiredService<D1V.Workbench.NewSession.SettingsSeal>();
            // A shell set by hand in the settings file (not one Windows has, not approved in Settings) is not started.
            string? Shell() => D1V.Workbench.NewSession.TerminalShellPolicy.Accept(settings.Current.TerminalShell,
                D1V.Workbench.NewSession.TerminalShellPolicy.DetectedShells(Environment.GetEnvironmentVariable, File.Exists),
                secrets.Get("terminal-shell-approval"), seal);
            return new TerminalPool((id, cwd) => new TerminalSession(id, cwd, factory, shells, Shell));
        });
        // Seals the settings that must not change behind the app's back (bypass consent, preset, terminal shell).
        services.AddSingleton(sp =>
        {
            var secrets = sp.GetRequiredService<ISecretStore>();
            return D1V.Workbench.NewSession.SettingsSeal.FromSecretStore(() => secrets.Get("settings-seal-key"), v => secrets.Set("settings-seal-key", v));
        });

        // Workbench views
        ConfigureWorkbench(services, options);

        services.AddSingleton<ShellCoordinator>();
        _provider = services.BuildServiceProvider();
    }

    private static AppSettings ScreenshotSettings(LaunchOptions options)
    {
        var settings = new AppSettings();
        settings.Theme = options.Theme?.ToLowerInvariant() switch { "dark" => AppTheme.Dark, "light" => AppTheme.Light, _ => AppTheme.System };
        return settings;
    }

    public static void Shutdown()
    {
        try { _provider?.GetService<IAppSettingsStore>()?.Flush(); } catch (Exception) { }
        try { _provider?.Dispose(); } catch (Exception) { }
        _provider = null;
    }
}
