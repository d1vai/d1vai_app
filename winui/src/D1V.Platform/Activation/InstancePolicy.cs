using System.Security.Cryptography;
using System.Text;
using D1V.Platform.Settings;

namespace D1V.Platform.Activation;

/// <summary>
/// Which running D1V a launch belongs to. One D1V runs per data root: a second launch with the same
/// app data folder and daemon root is handed to the first (its windows, its daemon connection, its
/// settings file) instead of starting a second process that would fight over them.
/// <list type="bullet">
/// <item>A normal launch uses the one system-wide key, <see cref="MainKey"/>.</item>
/// <item><c>--isolated</c> (tests, scripts) uses a key of its own data root
/// (<c>D1V_APP_DATA</c> or the default, plus <c>--data-root</c> or <c>D1V_LOCAL_HOME</c>): it never takes
/// over the normal app, and two isolated launches with the same profile are one instance.</item>
/// <item>A screenshot run is always a process of its own (null: no key).</item>
/// </list>
/// </summary>
public static class InstancePolicy
{
    public const string MainKey = "D1V.Main";

    public static string? KeyFor(LaunchOptions options, Func<string, string?>? environment = null)
    {
        if (options.ScreenshotPath is not null) return null;
        if (!options.Isolated) return MainKey;
        environment ??= Environment.GetEnvironmentVariable;
        var appData = Normalize(AppPaths.AppDataRoot(environment));
        var daemonRoot = options.DataRoot ?? environment("D1V_LOCAL_HOME");
        var profile = appData + "|" + (string.IsNullOrEmpty(daemonRoot) ? "" : Normalize(daemonRoot));
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(profile));
        return "D1V.Isolated." + Convert.ToHexString(hash, 0, 12);
    }

    /// <summary>A folder as Windows compares them: full path, no trailing separator, case-insensitive.</summary>
    private static string Normalize(string folder)
    {
        string full;
        try { full = Path.GetFullPath(folder); }
        catch (Exception) { full = folder; }
        return full.Replace('/', '\\').TrimEnd('\\').ToUpperInvariant();
    }
}
