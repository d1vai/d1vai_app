using D1V.App.Hosting;
using D1V.Core.Account;
using D1V.Core.Demo;
using D1V.Core.Store;
using D1V.Core.Transport;
using D1V.Core.Workbench;
using D1V.Platform.Activation;
using D1V.Platform.Daemon;
using D1V.Platform.Fakes;
using D1V.Platform.Security;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Storage;
using D1V.Platform.SystemServices;
using D1V.Workbench.Common;
using D1V.Workbench.Onboarding;
using Microsoft.Extensions.DependencyInjection;

namespace D1V.App.Services;

public static partial class AppServices
{
    /// <summary>Where the demo projects live in demo mode (Windows paths; nothing is read from or written there).</summary>
    public const string DemoCodeRoot = @"C:\Users\avery\code";

    /// <summary>
    /// Registers the workbench: the store over the real daemon (started through the platform's
    /// <see cref="IDaemonService"/>), or with <c>--demo</c> over D1V.Core's scripted demo daemon,
    /// with in-memory demo folders. The store is created when the host is first resolved, which the
    /// shell does on the UI thread, so it posts to that thread.
    /// </summary>
    static partial void ConfigureWorkbench(IServiceCollection services, LaunchOptions options)
    {
        services.AddSingleton(sp =>
        {
            var ui = new SynchronizationContextDispatcher(SynchronizationContext.Current
                ?? throw new InvalidOperationException("The workbench must be created on the UI thread"));
            return options.Demo ? DemoWorkbench(sp, ui, options) : LiveWorkbench(sp, ui, options);
        });
        services.AddSingleton<IWorkbenchHost>(sp => new WorkbenchHost(sp.GetRequiredService<WorkbenchServices>(), sp.GetRequiredService<IUserConsentService>()));
    }

    private static string ClientVersion => typeof(AppServices).Assembly.GetName().Version?.ToString(3) ?? "0";

    private static WorkbenchServices LiveWorkbench(IServiceProvider sp, IUiDispatcher ui, LaunchOptions options)
    {
        // Bypass consent and the permission preset are sealed: a hand edit of the file falls back to Ask.
        ISettingsStore settings = options.ScreenshotPath is not null
            ? new InMemorySettingsStore()
            : new D1V.Workbench.NewSession.SealedPresetSettings(
                new JsonFileSettingsStore(Path.Combine(AppPaths.AppDataRoot(), "workbench-settings.json")),
                sp.GetRequiredService<D1V.Workbench.NewSession.SettingsSeal>(),
                m => Diagnostics.Log(m));
        var daemon = sp.GetRequiredService<IDaemonService>();
        var store = LocalAgentStore.Live(ui,
            resolver: sp.GetRequiredService<IDaemonEndpointResolver>(),
            launcher: new SupervisorLauncher(daemon),
            settings: settings,
            clientVersion: ClientVersion);
        var (account, openSignInPage) = LiveAccount(ui, settings, options);
        // "Can we reach D1V": the account's requests report what they got (any answer, or a network error),
        // and while the server is unreachable the monitor asks it the same way the Mac does.
        var connectivity = sp.GetRequiredService<ConnectivityMonitor>();
        connectivity.Probe = ServerProbe.For(account.Api.BaseUrl);
        account.Api.Reachability += reachable => ui.Post(() =>
        {
            if (reachable) connectivity.ReportServerAnswered(); else connectivity.ReportNetworkError();
        });
        var workbench = new WorkbenchServices
        {
            Store = store,
            Settings = settings,
            Online = new ConnectivityOnlineState(sp.GetRequiredService<ConnectivityMonitor>(), ui),
            Files = DiskFileSystem.Instance,
            Launcher = sp.GetRequiredService<IShellLauncher>(),
            Picker = sp.GetRequiredService<IFilePickerService>(),
            Drops = sp.GetRequiredService<IDropService>(),
            Account = account,
            OpenSignInPage = openSignInPage,
        };
        LinkAccount(workbench, acceptsDefaultEnvironment: true);
        if (workbench.Entry.Phase == EntryPhase.Workbench) store.Connect(launchDaemon: true);
        return workbench;
    }

    /// <summary>
    /// Demo mode: the real views over Core's demo daemon (the macOS demo scenario), plus the provider
    /// profiles and grants the demo daemon does not play (DemoWorkbenchTransport). Starts in the
    /// workbench unless <c>--entry</c> asks for the entry screen.
    /// </summary>
    private static WorkbenchServices DemoWorkbench(IServiceProvider sp, IUiDispatcher ui, LaunchOptions options)
    {
        var automated = options.ScreenshotPath is not null;
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(automated ? 0.15 : 0.6), tickInterval: TimeSpan.FromSeconds(2),
            titleDelay: TimeSpan.FromSeconds(automated ? 0.3 : 1.5), codeRoot: DemoCodeRoot);
        // For screenshots: a plan waiting in one session.
        if (Environment.GetCommandLineArgs().Contains("--plan", StringComparer.OrdinalIgnoreCase)) daemon.ShowPlan(DemoLocalDaemon.DocsSession);
        var state = new DemoWorkbenchState(DemoCodeRoot).WithOllama();
        var settings = new InMemorySettingsStore();
        if (!Environment.GetCommandLineArgs().Contains("--entry", StringComparer.OrdinalIgnoreCase)) settings.SetBool(EntryModel.LocalOnlyKey, true);
        var store = LocalAgentStore.Scripted(() => new DemoWorkbenchTransport(daemon.Connect(), state), ui, settings: settings);
        var (demoAccount, openDemoSignIn) = DemoAccount(ui, settings);
        var workbench = new WorkbenchServices
        {
            Store = store,
            Settings = settings,
            Online = new ConnectivityOnlineState(sp.GetRequiredService<ConnectivityMonitor>(), ui),
            Files = DemoFiles.Create(DemoCodeRoot),
            Launcher = new FakeShellLauncher(),
            Picker = new FakeFilePickerService(DemoCodeRoot + @"\bloom-cli"),
            Drops = sp.GetRequiredService<IDropService>(),
            IsDemo = true,
            Account = demoAccount,
            OpenSignInPage = openDemoSignIn,
        };
        LinkAccount(workbench, acceptsDefaultEnvironment: true);
        if (workbench.Entry.Phase == EntryPhase.Workbench) store.Connect(launchDaemon: true);
        return workbench;
    }

    /// <summary>
    /// Restores the stored session (synchronously decides signed in or not, then refreshes in the
    /// background) and links the account to the workbench: the default D1V project goes to the
    /// daemon when signed in, and is cleared on sign-out.
    /// </summary>
    private static void LinkAccount(WorkbenchServices workbench, bool acceptsDefaultEnvironment)
    {
        if (workbench.Account is not { } account) return;
        _ = account.RestoreAsync();
        var link = new AccountWorkbenchLink(account, workbench.Store, workbench.IsDemo ? new FixedDeviceIdentity("d3m0d3m0", "Demo PC") : DeviceIdentity(),
            workbench.Settings, () => workbench.Online.IsOnline, acceptsDefaultEnvironment, AccountLog);
        workbench.Online.Changed += link.OnlineChanged;
        _accountLink = link;
    }

    /// <summary>Kept for the app's lifetime.</summary>
    private static AccountWorkbenchLink? _accountLink;

    /// <summary>Starts the daemon for the store through the platform's supervisor (locate, start detached, wait for the pipe).</summary>
    private sealed class SupervisorLauncher(IDaemonService daemon) : ILocalDaemonLauncher
    {
        public async Task EnsureRunningAsync(DaemonEndpoint endpoint, CancellationToken cancellationToken)
        {
            try
            {
                await daemon.EnsureRunningAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (DaemonLaunchException e) when (e.Error == DaemonLaunchError.Elevated)
            {
                throw new InvalidOperationException(Loc.Get("Daemon_Elevated"), e);
            }
            catch (DaemonLaunchException e) when (e.Error == DaemonLaunchError.NotInstalled)
            {
                throw new InvalidOperationException(Loc.Get("Daemon_NotFoundDetail"), e);
            }
            catch (DaemonLaunchException e)
            {
                throw new InvalidOperationException(Loc.Format("Daemon_StartFailed", e.Message), e);
            }
        }
    }
}
