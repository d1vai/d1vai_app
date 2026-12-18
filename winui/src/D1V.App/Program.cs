using System.Runtime.InteropServices;
using D1V.App.Services;
using D1V.Platform.Activation;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;
using Microsoft.Windows.AppNotifications;

namespace D1V.App;

/// <summary>
/// Entry point. Before any XAML: registers the toast activator, makes the app single-instance
/// (a second launch — jump list, d1v:// link, Explorer verb, toast button — is redirected to the
/// running instance and this process exits), then starts the WinUI application.
/// </summary>
public static class Program
{
    public const string InstanceKey = InstancePolicy.MainKey;

    [STAThread]
    private static int Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();

        // A link activation ("exe" --uri "<link>", or a d1v:/d1vai: argument) is only ever that link:
        // it is read from the raw command line, every other argument is dropped, and it can never
        // reach the headless commands or the test switches.
        var isLink = ActivationParser.LinkFromRawCommandLine(Environment.CommandLine, skipProgram: true) is not null;

        // --version, --self-check, --integrations: no window, no single-instance redirect.
        if (!isLink && HeadlessCommands.TryRun(args, out var headlessExit)) return headlessExit;

        // --screenshot, --keep-open and --data-root need D1V_TEST_MODE=1 in the environment.
        var (request, options) = ActivationParser.ParseProcessCommandLine(Environment.CommandLine, args, TestMode.IsOn());
        // One D1V per data root (InstancePolicy): a normal launch goes to the running app; an --isolated
        // one to the isolated instance of the same profile, never to the normal app; a screenshot run
        // is always its own process.
        var instanceKey = InstancePolicy.KeyFor(options);

        // Unpackaged builds set an explicit AppUserModelID so taskbar, jump list and toasts group under one app.
        if (!D1V.Platform.Shell.AppIdentity.DetectPackaged())
            SetCurrentProcessExplicitAppUserModelID(D1V.Platform.Shell.AppIdentity.UnpackagedAppUserModelId);

        if (instanceKey is not null)
        {
            // Toast registration must precede reading the activation arguments (Windows App SDK rule).
            // Isolated instances leave Windows integration alone, toasts included.
            if (options.TouchesSystem) AppServices.Notifications.Register();

            var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
            var main = AppInstance.FindOrRegisterForKey(instanceKey);
            if (!main.IsCurrent)
            {
                RedirectAndWait(main, activation);
                return 0;
            }
            main.Activated += (_, e) => App.Current?.OnRedirectedActivation(e);
            request = ActivationTranslator.Translate(activation, request);
        }

        Application.Start(_ =>
        {
            var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(context);
            new App(request, options);
        });
        AppServices.Shutdown();
        return 0;
    }

    /// <summary>
    /// RedirectActivationToAsync must not be awaited on this STA thread with a plain Wait (it would
    /// block the COM call); wait on an event while pumping COM, as the Windows App SDK sample does.
    /// </summary>
    private static void RedirectAndWait(AppInstance target, AppActivationArguments activation)
    {
        var done = CreateEventW(IntPtr.Zero, true, false, null);
        _ = Task.Run(async () =>
        {
            try { await target.RedirectActivationToAsync(activation); }
            finally { SetEvent(done); }
        });
        CoWaitForMultipleObjects(0 /* CWMO_DEFAULT */, 0xFFFFFFFF, 1, [done], out _);
        CloseHandle(done);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateEventW(IntPtr attributes, bool manualReset, bool initialState, string? name);
    [DllImport("kernel32.dll")]
    private static extern bool SetEvent(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
    [DllImport("ole32.dll")]
    private static extern uint CoWaitForMultipleObjects(uint flags, uint timeout, uint count, IntPtr[] handles, out uint index);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SetCurrentProcessExplicitAppUserModelID(string appId);
}

/// <summary>Turns a Windows App SDK activation into an <see cref="ActivationRequest"/>.</summary>
public static class ActivationTranslator
{
    public static ActivationRequest Translate(AppActivationArguments activation, ActivationRequest fromCommandLine)
    {
        switch (activation.Kind)
        {
            case ExtendedActivationKind.Protocol when activation.Data is Windows.ApplicationModel.Activation.IProtocolActivatedEventArgs protocol:
                return ActivationParser.ParseUri(protocol.Uri);
            case ExtendedActivationKind.AppNotification when activation.Data is AppNotificationActivatedEventArgs toast:
                return D1V.Platform.Notifications.AppNotificationService.ParseActivation(toast) is { } action
                    ? new ActivationRequest.Notification(action) : new ActivationRequest.Launch();
            case ExtendedActivationKind.StartupTask:
                return new ActivationRequest.Background();
            case ExtendedActivationKind.ShareTarget when activation.Data is Windows.ApplicationModel.Activation.IShareTargetActivatedEventArgs share:
                return new ShareActivation(share.ShareOperation);
            case ExtendedActivationKind.Launch when activation.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launch
                                                    && !string.IsNullOrWhiteSpace(launch.Arguments):
                // Another process's command line: the same link rule, never test mode.
                return ActivationParser.ParseRedirectedArguments(launch.Arguments, SplitCommandLine(launch.Arguments));
            default:
                return fromCommandLine;
        }
    }

    /// <summary>A share whose data is read later, on the UI thread.</summary>
    public sealed record ShareActivation(Windows.ApplicationModel.DataTransfer.ShareTarget.ShareOperation Operation) : ActivationRequest;

    public static string[] SplitCommandLine(string commandLine)
    {
        var argv = CommandLineToArgvW(commandLine, out var count);
        if (argv == IntPtr.Zero) return [];
        try
        {
            var result = new string[count];
            for (var i = 0; i < count; i++) result[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(argv, i * IntPtr.Size)) ?? "";
            // A redirected launch carries the exe path first; drop it.
            return result.Length > 0 && result[0].EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ? result[1..] : result;
        }
        finally
        {
            LocalFree(argv);
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CommandLineToArgvW(string commandLine, out int count);
    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr memory);
}
