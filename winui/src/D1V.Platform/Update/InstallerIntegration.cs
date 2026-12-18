using D1V.Platform.Diagnostics;
using D1V.Platform.Native;
using D1V.Platform.Shell;

namespace D1V.Platform.Update;

/// <summary>
/// What the installer (installer\D1V.iss) and the app agree on:
/// <list type="bullet">
/// <item>While the app runs it holds the mutex <see cref="RunningMutexName"/>; the installer checks it.</item>
/// <item>The installer sets the event <see cref="QuitEventName"/> to ask the app to quit (as the tray's
/// Quit does), waits for the mutex to go, then stops the daemon with <c>d1vd --stop</c>, so no file is in use.</item>
/// <item><c>D1V.exe --integrations remove</c> (run by the uninstaller) takes out everything the app
/// wrote to the registry; <c>--integrations explorer-on</c> (an installer task) turns the Explorer verb on.</item>
/// </list>
/// Both names live in the session's <c>Local\</c> namespace: another signed-in user's D1V is not touched.
/// </summary>
public static class InstallerIntegration
{
    public const string RunningMutexName = @"Local\D1V.App.Running";
    public const string QuitEventName = @"Local\D1V.App.Quit";

    /// <summary>Holds the running mutex and calls <paramref name="quit"/> (on a worker thread) when the installer asks.</summary>
    public static IDisposable Listen(Action quit)
    {
        var mutex = new Mutex(initiallyOwned: false, RunningMutexName);
        var quitEvent = new EventWaitHandle(false, EventResetMode.AutoReset, QuitEventName);
        var stop = new ManualResetEvent(false);
        var thread = new Thread(() =>
        {
            try
            {
                if (WaitHandle.WaitAny([quitEvent, stop]) == 0)
                {
                    AppLog.Write("the installer asked D1V to quit");
                    quit();
                }
            }
            catch (Exception) { }
        }) { IsBackground = true, Name = "D1V installer quit listener" };
        thread.Start();
        return new Listener(mutex, quitEvent, stop);
    }

    private sealed class Listener(Mutex mutex, EventWaitHandle quitEvent, ManualResetEvent stop) : IDisposable
    {
        public void Dispose()
        {
            stop.Set();
            mutex.Dispose();
            quitEvent.Dispose();
        }
    }

    /// <summary>Asks a running D1V to quit and waits for it (used by tests and scripts; the installer does the same in Pascal).</summary>
    public static bool RequestQuit(TimeSpan timeout)
    {
        if (!Mutex.TryOpenExisting(RunningMutexName, out var running)) return true;
        running.Dispose();
        if (EventWaitHandle.TryOpenExisting(QuitEventName, out var quit)) using (quit) quit.Set();
        var deadline = DateTime.UtcNow + timeout;
        while (DateTime.UtcNow < deadline)
        {
            if (!Mutex.TryOpenExisting(RunningMutexName, out var still)) return true;
            still.Dispose();
            Thread.Sleep(100);
        }
        return false;
    }

    /// <summary>
    /// Removes every registry entry the unpackaged app writes for itself under HKCU: the d1v://
    /// handler (only when it points at <paramref name="executable"/>'s folder, so a second copy keeps
    /// its own), the Explorer verb and the Run value (likewise). Returns what was removed.
    /// </summary>
    public static IReadOnlyList<string> RemoveRegistryIntegrations(IUserRegistry registry, string executable)
    {
        var removed = new List<string>();
        var folder = Path.GetDirectoryName(Path.GetFullPath(executable)) ?? "";
        bool Ours(string? command) => command is not null && command.Contains(folder, StringComparison.OrdinalIgnoreCase);

        foreach (var scheme in new[] { Activation.ActivationParser.Scheme, Activation.ActivationParser.SignInScheme }.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            var protocolKey = @"Software\Classes\" + scheme;
            if (Ours(registry.GetValue($@"{protocolKey}\shell\open\command", null)))
            {
                registry.DeleteTree(protocolKey);
                removed.Add($"{scheme}:// handler");
            }
        }
        if (Ours(registry.GetValue($@"{ExplorerContextMenu.KeyRoots[0]}\{ExplorerContextMenu.VerbName}\command", null)))
        {
            foreach (var root in ExplorerContextMenu.KeyRoots) registry.DeleteTree($@"{root}\{ExplorerContextMenu.VerbName}");
            if (OperatingSystem.IsWindows()) Win32.SHChangeNotify(Win32.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero);
            removed.Add("Explorer verb");
        }
        if (Ours(registry.GetValue(RunKeyStartupService.RunKey, RunKeyStartupService.ValueName)))
        {
            registry.DeleteValue(RunKeyStartupService.RunKey, RunKeyStartupService.ValueName);
            removed.Add("start at sign-in");
        }
        return removed;
    }
}
