using D1V.App.Hosting;
using D1V.Platform.Activation;
using D1V.Platform.Daemon;
using D1V.Platform.Diagnostics;
using D1V.Platform.Settings;
using D1V.Platform.Update;
using Microsoft.UI.Dispatching;

namespace D1V.App.Services;

/// <summary>
/// Release plumbing: crash reports, the daemon log's size cap, the installer's quit request and
/// the in-app updates (docs/RELEASE.md). Kept apart from the composition root so it stays small.
/// </summary>
public static partial class AppServices
{
    private static InstallerUpdateService? _updates;
    private static CrashReporter? _crashes;
    private static IDisposable? _installerListener;

    public static CrashReporter Crashes => _crashes ??= new CrashReporter(context: () =>
    {
        try
        {
            var status = _provider?.GetService(typeof(IDaemonService)) is IDaemonService d ? d.State.Status.ToString() : "-";
            return [$"Daemon: {status}"];
        }
        catch (Exception) { return []; }
    });

    /// <summary>The updater for the per-user installer; disabled (no feed) in developer builds.</summary>
    public static InstallerUpdateService Updates => _updates ??= new InstallerUpdateService(
        InstallerUpdateService.ConfiguredFeed(BuildInfo.Current),
        SemanticVersion.TryParse(BuildInfo.Current.Version) ?? new SemanticVersion(0, 0, 0),
        AppPaths.AppDataRoot());

    /// <summary>What an update would stop: running sessions and background tasks.</summary>
    public static BusyState CurrentWork()
    {
        try
        {
            var sessions = Get<IWorkbenchHost>().Catalog.Sessions;
            return new BusyState(sessions.Count(s => s.IsActive), sessions.Sum(s => s.BackgroundTasks));
        }
        catch (Exception) { return BusyState.Idle; }
    }

    /// <summary>Called once from App.OnLaunched.</summary>
    public static void StartRelease(DispatcherQueue dispatcher, LaunchOptions options)
    {
        Crashes.Install();
        AppLog.Write($"D1V {BuildInfo.Current.InformationalVersion} ({BuildInfo.Current.Architecture}) started");
        // The daemon appends to d1vd.log through an inherited handle and never rolls it itself.
        RollingFileLog.RollIfLarger(Get<DaemonOptions>().LogPath, 5_000_000, keep: 2);
        if (!options.TouchesSystem) return;

        _installerListener = InstallerIntegration.Listen(() => dispatcher.TryEnqueue(() => App.Current?.Exit()));

        if (Updates.IsBackgroundCheckDue)
        {
            _ = Task.Run(async () =>
            {
                await Task.Delay(TimeSpan.FromSeconds(30));
                if (await Updates.CheckForUpdateAsync(userInitiated: false) is { } offer) ShowUpdateToast(offer);
            });
        }
    }

    public static void StopRelease()
    {
        _installerListener?.Dispose();
        _installerListener = null;
    }

    /// <summary>A toast whose button opens Settings → About (d1v://settings/about), where the user installs it.</summary>
    private static void ShowUpdateToast(UpdateOffer offer)
    {
        try
        {
            var toast = new Microsoft.Windows.AppNotifications.Builder.AppNotificationBuilder()
                .AddText(Loc.Format("Update_ToastTitle", offer.Version))
                .AddText(Loc.Get("Update_ToastBody"))
                .AddButton(new Microsoft.Windows.AppNotifications.Builder.AppNotificationButton(Loc.Get("Common_Open"))
                    .SetInvokeUri(new Uri("d1v://settings/about")))
                .BuildNotification();
            Microsoft.Windows.AppNotifications.AppNotificationManager.Default.Show(toast);
        }
        catch (Exception e) { AppLog.Write($"update toast: {e.Message}"); }
    }
}
