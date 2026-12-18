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
    public const string InstanceKey = "D1V.Main";

    [STAThread]
    private static int Main(string[] args)
    {
        WinRT.ComWrappersSupport.InitializeComWrappers();

        var (request, options) = ActivationParser.ParseCommandLine(args);
        // Screenshot runs and --isolated instances never redirect (scripts start them next to a running app).
        var isolated = !options.TouchesSystem;

        // Unpackaged builds set an explicit AppUserModelID so taskbar, jump list and toasts group under one app.
        if (!D1V.Platform.Shell.AppIdentity.DetectPackaged())
            SetCurrentProcessExplicitAppUserModelID(D1V.Platform.Shell.AppIdentity.UnpackagedAppUserModelId);

        if (!isolated)
        {
            // Toast registration must precede reading the activation arguments (Windows App SDK rule).
            AppServices.Notifications.Register();

            var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
            var main = AppInstance.FindOrRegisterForKey(InstanceKey);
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
                return ActivationParser.ParseCommandLine(SplitCommandLine(launch.Arguments)).Request;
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
