using D1V.Platform.Shell;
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
    private static CancellationTokenSource? _updateLoop;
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
            var catalog = Get<IWorkbenchHost>().Catalog;
            var sessions = catalog.Sessions;
            return new BusyState(sessions.Count(s => s.IsActive), sessions.Sum(s => s.BackgroundTasks),
                catalog.Connection is ConnectionStatus.Connecting or ConnectionStatus.Disconnected);
        }
        catch (Exception) { return new BusyState(0, 0, Unknown: true); }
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

        if (Updates.IsConfigured && !AppIdentity.DetectPackaged())
        {
            _updateLoop = new CancellationTokenSource();
            var token = _updateLoop.Token;
            _ = Task.Run(() => MonitorUpdatesAsync(token));
        }
    }

    private static async Task MonitorUpdatesAsync(CancellationToken token)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(30), token);
            bool first = true;
            while (!token.IsCancellationRequested)
            {
                try
                {
                    if (Updates.Preferences.AutomaticChecks && (first || Updates.IsBackgroundCheckDue)
                        && Updates.Status.Phase is UpdatePhase.Idle or UpdatePhase.UpToDate or UpdatePhase.Failed
                        && await Updates.CheckForUpdateAsync(false, token) is { } offer
                        && (Updates.Preferences.AutomaticChecks || offer.IsMandatory) && Updates.Status.Phase == UpdatePhase.Available)
                        await Updates.DownloadAsync(offer, token);
                }
                catch (Exception e) when (!token.IsCancellationRequested) { AppLog.Write($"update: {e.Message}"); }
                first = false;
                await Task.Delay(TimeSpan.FromMinutes(30), token);
            }
        }
        catch (OperationCanceledException) { }
    }

    public static void StopRelease()
    {
        _updateLoop?.Cancel();
        _updateLoop?.Dispose();
        _updateLoop = null;
        _installerListener?.Dispose();
        _installerListener = null;
    }
}
