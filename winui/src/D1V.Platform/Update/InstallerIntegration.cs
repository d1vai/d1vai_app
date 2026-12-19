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

    /// <summary>Where Windows keeps the name, icon and toast activator of an unpackaged app's AppUserModelID.</summary>
    public const string AppUserModelIdRoot = @"Software\Classes\AppUserModelId\";
    public const string ClsidRoot = @"Software\Classes\CLSID\";

    /// <summary>
    /// The AppUserModelID Windows (and the Windows App SDK) derive for an exe that set none: its full
    /// path with each backslash turned into a dot (<c>C:\Users\a\D1V.exe</c> becomes <c>C:.Users.a.D1V.exe</c>).
    /// A process that registered toasts before setting D1V's explicit id leaves a key under this name.
    /// </summary>
    public static string PathDerivedAppUserModelId(string executable) => Path.GetFullPath(executable).Replace('\\', '.');

    /// <summary>
    /// Removes the toast registrations the Windows App SDK wrote for this install under HKCU (the
    /// uninstaller runs this through <c>--integrations remove</c>, after AppNotificationManager's own
    /// UnregisterAll, which misses keys made under another AppUserModelID):
    /// <list type="bullet">
    /// <item><c>Software\Classes\AppUserModelId\&lt;id&gt;</c> for D1V's fixed id (<paramref name="appUserModelId"/>),
    /// unless its activator or icon belong to another copy of D1V (a second install or a developer build keeps its own);</item>
    /// <item>the same key under the id derived from this exe's path (<see cref="PathDerivedAppUserModelId"/>): it can only be this install's;</item>
    /// <item>the COM activator <c>Software\Classes\CLSID\{guid}</c> either key names in <c>CustomActivator</c>, only when its
    /// <c>LocalServer32</c> starts this exe.</item>
    /// </list>
    /// Nothing else is touched: other apps' ids and CLSIDs are never read as candidates. Returns what was removed.
    /// </summary>
    public static IReadOnlyList<string> RemoveNotificationRegistrations(IUserRegistry registry, string executable, string appUserModelId)
    {
        var removed = new List<string>();
        var exe = Path.GetFullPath(executable);
        var folder = Path.GetDirectoryName(exe) ?? "";
        var derived = PathDerivedAppUserModelId(exe);
        foreach (var aumid in new[] { appUserModelId, derived }.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            if (!IsPlainKeyName(aumid)) continue;
            var key = AppUserModelIdRoot + aumid;
            var rawActivator = registry.GetValue(key, "CustomActivator");
            var activator = ActivatorClsid(rawActivator);
            var activatorKey = activator is null ? null : ClsidRoot + activator;
            var command = activatorKey is null ? null : registry.GetValue(activatorKey + @"\LocalServer32", null);
            var icon = registry.GetValue(key, "IconUri");
            var name = registry.GetValue(key, "DisplayName");
            var activatorIsOurs = StartsExecutable(command, exe);
            // The fixed id is shared by every copy of D1V: it goes only when nothing in it points at another copy.
            var isDerived = string.Equals(aumid, derived, StringComparison.OrdinalIgnoreCase);
            var pointsElsewhere = (command is not null && !activatorIsOurs) || (icon is not null && !IsInside(icon, folder));
            if (!isDerived && pointsElsewhere) continue;
            if (activatorKey is not null && activatorIsOurs)
            {
                registry.DeleteTree(activatorKey);
                removed.Add($"toast activator {activator}");
            }
            if (rawActivator is not null || icon is not null || name is not null)
            {
                registry.DeleteTree(key);
                removed.Add($"AppUserModelId {aumid}");
            }
        }
        return removed;
    }

    /// <summary>A CLSID in registry form (<c>{xxxxxxxx-...}</c>), or null for anything else (so a value can never name another key).</summary>
    internal static string? ActivatorClsid(string? value) =>
        value is not null && Guid.TryParseExact(value.Trim(), "B", out var guid) ? guid.ToString("B").ToUpperInvariant() : null;

    /// <summary>A single key name: no separators or relative parts.</summary>
    private static bool IsPlainKeyName(string name) => name.Length is > 0 and < 256 && !name.Contains('\\') && name != "." && name != "..";

    /// <summary>True when a LocalServer32 command line starts <paramref name="exe"/> (quoted or not).</summary>
    internal static bool StartsExecutable(string? command, string exe)
    {
        if (string.IsNullOrWhiteSpace(command)) return false;
        var text = command.Trim();
        string first;
        if (text.StartsWith('"'))
        {
            var end = text.IndexOf('"', 1);
            first = end > 1 ? text[1..end] : text.Trim('"');
        }
        else
        {
            // Unquoted: the longest prefix that is the exe (paths may contain spaces).
            return text.StartsWith(exe, StringComparison.OrdinalIgnoreCase)
                && (text.Length == exe.Length || char.IsWhiteSpace(text[exe.Length]));
        }
        try { return string.Equals(Path.GetFullPath(first), exe, StringComparison.OrdinalIgnoreCase); }
        catch (Exception) { return false; }
    }

    /// <summary>True when <paramref name="pathOrUri"/> (a path or a file: URI) is inside <paramref name="folder"/>.</summary>
    internal static bool IsInside(string pathOrUri, string folder)
    {
        try
        {
            var path = Uri.TryCreate(pathOrUri, UriKind.Absolute, out var uri) && uri.IsFile ? uri.LocalPath : pathOrUri;
            var full = Path.GetFullPath(path);
            var root = folder.EndsWith('\\') ? folder : folder + "\\";
            return full.StartsWith(root, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception) { return false; }
    }
}
