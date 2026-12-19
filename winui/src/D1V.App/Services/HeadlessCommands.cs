using System.Runtime.InteropServices;
using D1V.Platform.Daemon;
using D1V.Platform.Diagnostics;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Update;

namespace D1V.App.Services;

/// <summary>
/// Command-line modes that never open a window, handled by Program.Main before any XAML:
/// <list type="bullet">
/// <item><c>--version</c>: prints the app version and exits.</item>
/// <item><c>--self-check [--data-root &lt;dir&gt;]</c>: starts the daemon, connects, prints versions, exits (0 = fine), see <see cref="SelfCheck"/>.
/// <c>--data-root</c> only in test mode (<c>D1V_TEST_MODE=1</c>); otherwise <c>D1V_LOCAL_HOME</c> or the default root.</item>
/// <item><c>--integrations remove</c>: removes what the app wrote to the registry (the uninstaller runs it).</item>
/// <item><c>--integrations explorer-on</c>: turns on "Open in D1V" in Explorer (an installer task).</item>
/// </list>
/// D1V.exe is a Windows (GUI) program, so output goes to a redirected stdout, or to the console it
/// was started from (attached here; use <c>start /wait</c> or a pipe to wait for it in cmd).
/// </summary>
public static class HeadlessCommands
{
    public static bool TryRun(string[] args, out int exitCode)
    {
        exitCode = 0;
        if (args.Length == 0) return false;
        switch (args[0].ToLowerInvariant())
        {
            case "--version":
                Output($"D1V {BuildInfo.Current.InformationalVersion} ({BuildInfo.Current.Architecture})");
                return true;
            case "--self-check":
                exitCode = RunSelfCheck(args);
                return true;
            case "--integrations":
                exitCode = RunIntegrations(args.Length > 1 ? args[1] : "");
                return true;
            default:
                return false;
        }
    }

    private static int RunSelfCheck(string[] args)
    {
        // The daemon root the app would use: D1V_LOCAL_HOME, else %LOCALAPPDATA%\ai.d1v\local.
        var options = DaemonOptions.Default();
        // --data-root <dir> is a test-only switch, like the app's own: only with D1V_TEST_MODE=1 and a local drive path.
        var rootIndex = Array.FindIndex(args, a => a.Equals("--data-root", StringComparison.OrdinalIgnoreCase));
        if (rootIndex >= 0)
        {
            var root = rootIndex + 1 < args.Length ? args[rootIndex + 1] : null;
            if (!D1V.Platform.Activation.TestMode.IsOn() || root is null || !D1V.Platform.Activation.ActivationParser.IsLocalDrivePath(root))
            {
                Output("--data-root needs D1V_TEST_MODE=1 and a local folder path");
                return 64;
            }
            options = options with { DataRoot = Path.GetFullPath(root) };
        }
        // --allow-elevated is test-only too: a CI runner is an administrator, and the check should still
        // start the daemon there. A user's elevated run keeps being refused.
        if (args.Any(a => a.Equals("--allow-elevated", StringComparison.OrdinalIgnoreCase)))
        {
            if (!D1V.Platform.Activation.TestMode.IsOn())
            {
                Output("--allow-elevated needs D1V_TEST_MODE=1");
                return 64;
            }
            options = options with { AllowElevated = true };
        }
        var result = SelfCheck.RunAsync(options, TimeSpan.FromSeconds(30)).GetAwaiter().GetResult();
        foreach (var line in result.Lines) Output(line);
        AppLog.Write($"self-check exit {result.ExitCode}");
        return result.ExitCode;
    }

    private static int RunIntegrations(string action)
    {
        var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "D1V.exe");
        var registry = new CurrentUserRegistry();
        switch (action.ToLowerInvariant())
        {
            case "remove":
                var removed = InstallerIntegration.RemoveRegistryIntegrations(registry, exe).ToList();
                var packaged = AppIdentity.DetectPackaged();
                try
                {
                    // Toast activator and AUMID entries the Windows App SDK wrote for the unpackaged app.
                    // The headless commands run before Program.Main sets D1V's explicit AppUserModelID,
                    // and UnregisterAll acts on the process's id: without this it would clean up the
                    // id derived from the exe's path and leave D1V's own registration behind.
                    if (!packaged) D1V.Platform.Native.Win32Public.SetExplicitAppUserModelId(AppIdentity.UnpackagedAppUserModelId);
                    Microsoft.Windows.AppNotifications.AppNotificationManager.Default.UnregisterAll();
                    removed.Add("notification registration");
                }
                catch (Exception e) { AppLog.Write($"notification unregister: {e.Message}"); }
                // Whatever UnregisterAll left (keys under the path-derived id from an earlier run, the
                // activator CLSID): deleted directly, only where it belongs to this exe or D1V's own id.
                if (!packaged)
                {
                    try { removed.AddRange(InstallerIntegration.RemoveNotificationRegistrations(registry, exe, AppIdentity.UnpackagedAppUserModelId)); }
                    catch (Exception e) { AppLog.Write($"notification registry cleanup: {e.Message}"); }
                }
                Output(removed.Count == 0 ? "nothing to remove" : "removed: " + string.Join(", ", removed));
                AppLog.Write($"integrations removed: {string.Join(", ", removed)}");
                return 0;
            case "explorer-on":
                using (var store = new JsonAppSettingsStore(JsonAppSettingsStore.DefaultPath()))
                {
                    store.Update(s => s.ExplorerContextMenu = true);
                    store.Flush();
                }
                string title;
                try { title = Loc.Get("Explorer_OpenInD1V"); } catch (Exception) { title = "Open in D1V"; }
                if (string.IsNullOrEmpty(title) || title == "Explorer_OpenInD1V") title = "Open in D1V";
                new ExplorerContextMenu(registry, exe).Install(title);
                Output("Explorer verb on");
                return 0;
            default:
                Output("usage: D1V.exe --integrations remove|explorer-on");
                return 64;
        }
    }

    private static bool _consoleChecked;

    private static void Output(string line)
    {
        if (!_consoleChecked)
        {
            _consoleChecked = true;
            // Redirected (a pipe or file): write there. Otherwise borrow the parent's console, if any.
            if (GetStdHandle(-11) is var h && (h == IntPtr.Zero || h == new IntPtr(-1))) AttachConsole(-1);
        }
        try { Console.Out.WriteLine(line); Console.Out.Flush(); } catch (Exception) { }
    }

    [DllImport("kernel32.dll")]
    private static extern bool AttachConsole(int processId);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int handle);
}
