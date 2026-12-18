using D1V.Platform.Activation;
using D1V.Platform.Native;
using Microsoft.Win32;

namespace D1V.Platform.Shell;

/// <summary>How this process runs: with package identity (MSIX) or as a plain exe.</summary>
public interface IAppIdentity
{
    bool IsPackaged { get; }
    /// <summary>The exe that relaunches the app: the execution alias when packaged, else this exe.</summary>
    string LaunchExecutable { get; }
    string AppUserModelId { get; }
}

public sealed class AppIdentity : IAppIdentity
{
    public const string UnpackagedAppUserModelId = "ai.d1v.D1V.Windows";

    /// <summary>The MSIX execution alias (Package.appxmanifest). Never <c>d1v.exe</c>, the CLI's name.</summary>
    public const string ExecutionAlias = "d1v-app.exe";

    public AppIdentity()
    {
        IsPackaged = DetectPackaged();
        var exe = Environment.ProcessPath ?? Path.Combine(AppContext.BaseDirectory, "D1V.exe");
        // Packaged: the install folder is not meant to be launched directly; the alias in
        // %LOCALAPPDATA%\Microsoft\WindowsApps starts the app with its identity.
        // The alias is not "d1v.exe": that name belongs to the d1v CLI, which the alias would shadow on PATH.
        var alias = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", ExecutionAlias);
        LaunchExecutable = IsPackaged && File.Exists(alias) ? alias : exe;
        AppUserModelId = IsPackaged ? PackagedAumid() ?? UnpackagedAppUserModelId : UnpackagedAppUserModelId;
    }

    public bool IsPackaged { get; }
    public string LaunchExecutable { get; }
    public string AppUserModelId { get; }

    public static bool DetectPackaged()
    {
        if (!OperatingSystem.IsWindows()) return false;
        var length = 0;
        return Win32.GetCurrentPackageFullName(ref length, null) != Win32.APPMODEL_ERROR_NO_PACKAGE;
    }

    private static string? PackagedAumid()
    {
        try { return Windows.ApplicationModel.Package.Current.Id.FamilyName + "!App"; }
        catch (Exception) { return null; }
    }
}

/// <summary>The bits of the registry the integrations write. Abstract so tests can check what would be written.</summary>
public interface IUserRegistry
{
    void SetValue(string keyPath, string? name, string value);
    string? GetValue(string keyPath, string? name);
    void DeleteTree(string keyPath);
    void DeleteValue(string keyPath, string name);
}

/// <summary>HKEY_CURRENT_USER.</summary>
public sealed class CurrentUserRegistry : IUserRegistry
{
    public void SetValue(string keyPath, string? name, string value)
    {
        using var key = Registry.CurrentUser.CreateSubKey(keyPath, writable: true);
        key.SetValue(name ?? "", value, RegistryValueKind.String);
    }

    public string? GetValue(string keyPath, string? name)
    {
        using var key = Registry.CurrentUser.OpenSubKey(keyPath);
        return key?.GetValue(name ?? "") as string;
    }

    public void DeleteTree(string keyPath) => Registry.CurrentUser.DeleteSubKeyTree(keyPath, throwOnMissingSubKey: false);

    public void DeleteValue(string keyPath, string name)
    {
        using var key = Registry.CurrentUser.OpenSubKey(keyPath, writable: true);
        key?.DeleteValue(name, throwOnMissingValue: false);
    }
}

/// <summary>Registry contents kept in memory, for tests.</summary>
public sealed class MemoryRegistry : IUserRegistry
{
    public Dictionary<string, string> Values { get; } = new(StringComparer.OrdinalIgnoreCase);
    private static string Key(string path, string? name) => path + "|" + (name ?? "");
    public void SetValue(string keyPath, string? name, string value) => Values[Key(keyPath, name)] = value;
    public string? GetValue(string keyPath, string? name) => Values.GetValueOrDefault(Key(keyPath, name));
    public void DeleteTree(string keyPath)
    {
        foreach (var k in Values.Keys.Where(k => k.StartsWith(keyPath + "|", StringComparison.OrdinalIgnoreCase) || k.StartsWith(keyPath + "\\", StringComparison.OrdinalIgnoreCase)).ToList())
            Values.Remove(k);
    }
    public void DeleteValue(string keyPath, string name) => Values.Remove(Key(keyPath, name));
}

/// <summary>
/// "Open in D1V" on folders and folder backgrounds in Explorer. Opt-in from Settings and removable.
/// Written under HKCU\Software\Classes for both modes: the MSIX manifest disables registry write
/// virtualisation (unvirtualizedResources) so the keys reach the real hive. On Windows 11 the verb
/// appears under "Show more options"; a top-level entry needs an IExplorerCommand COM server
/// (sparse package) — not done yet.
/// </summary>
public sealed class ExplorerContextMenu
{
    public const string VerbName = "D1V.Open";
    public static readonly string[] KeyRoots = [@"Software\Classes\Directory\shell", @"Software\Classes\Directory\Background\shell", @"Software\Classes\Drive\shell"];

    private readonly IUserRegistry _registry;
    private readonly string _executable;

    public ExplorerContextMenu(IUserRegistry registry, string executable)
    {
        _registry = registry;
        _executable = executable;
    }

    /// <summary>Some form of the verb is registered (this or an older version's command).</summary>
    public bool IsInstalled => _registry.GetValue($@"{KeyRoots[0]}\{VerbName}\command", null) is not null;

    /// <summary>
    /// The verb is registered with this exe and the current command form. False for an older form,
    /// so the app rewrites it (the coordinator installs when on and not current).
    /// </summary>
    public bool IsCurrent => KeyRoots.All(root => _registry.GetValue($@"{root}\{VerbName}\command", null) == Command(_executable));

    public void Install(string title)
    {
        foreach (var root in KeyRoots)
        {
            var key = $@"{root}\{VerbName}";
            _registry.SetValue(key, null, title);
            _registry.SetValue(key, "MUIVerb", title);
            _registry.SetValue(key, "Icon", $"\"{_executable}\",0");
            // %V is the folder (for a background click, the folder shown).
            _registry.SetValue($@"{key}\command", null, Command(_executable));
        }
        NotifyShell();
    }

    public void Uninstall()
    {
        foreach (var root in KeyRoots) _registry.DeleteTree($@"{root}\{VerbName}");
        NotifyShell();
    }

    /// <summary>
    /// <c>"exe" --open-folder "%V\."</c>: the <c>\.</c> keeps a drive root (<c>C:\</c>) from ending in
    /// <c>\"</c>, which would escape the closing quote and run the rest of the line into the argument.
    /// The folder is checked again by <see cref="ActivationParser.NormalizeFolder"/>.
    /// </summary>
    public static string Command(string executable) => $"\"{executable}\" --open-folder \"%V\\.\"";

    private static void NotifyShell()
    {
        if (OperatingSystem.IsWindows()) Win32.SHChangeNotify(Win32.SHCNE_ASSOCCHANGED, 0, IntPtr.Zero, IntPtr.Zero);
    }
}

/// <summary>d1v:// for the unpackaged app (the MSIX declares it in its manifest instead).</summary>
public sealed class ProtocolRegistration
{
    private const string Key = @"Software\Classes\" + ActivationParser.Scheme;
    private readonly IUserRegistry _registry;
    private readonly string _executable;

    public ProtocolRegistration(IUserRegistry registry, string executable)
    {
        _registry = registry;
        _executable = executable;
    }

    public bool IsRegisteredToThisExe => _registry.GetValue($@"{Key}\shell\open\command", null) == Command(_executable);

    /// <summary>
    /// The registered command is an older form (<c>"exe" "%1"</c>, which let a link's quotes add
    /// switches); <see cref="Register"/> on the next launch replaces it.
    /// </summary>
    public bool NeedsMigration => _registry.GetValue($@"{Key}\shell\open\command", null) is { } current
        && !current.Contains(" " + ActivationParser.UriSwitch + " ", StringComparison.OrdinalIgnoreCase);

    /// <summary>Points d1v:// at this exe (idempotent; updates the path after the app moved, and replaces the old command form).</summary>
    public void Register()
    {
        if (IsRegisteredToThisExe) return;
        _registry.SetValue(Key, null, "URL:D1V");
        _registry.SetValue(Key, "URL Protocol", "");
        _registry.SetValue($@"{Key}\DefaultIcon", null, $"\"{_executable}\",0");
        _registry.SetValue($@"{Key}\shell\open\command", null, Command(_executable));
    }

    public void Unregister() => _registry.DeleteTree(Key);

    /// <summary>
    /// <c>"exe" --uri "%1"</c>. Everything after <c>--uri</c> is read as one link from the raw command
    /// line (<see cref="ActivationParser.LinkFromRawCommandLine"/>), so a quote in the link cannot
    /// start another switch.
    /// </summary>
    public static string Command(string executable) => $"\"{executable}\" {ActivationParser.UriSwitch} \"%1\"";
}

public interface IStartupService
{
    Task<bool> IsEnabledAsync();
    /// <summary>Turns start-at-sign-in on or off; returns the resulting state (the user or policy may refuse).</summary>
    Task<bool> SetEnabledAsync(bool enabled);
}

/// <summary>Unpackaged: the HKCU Run key, starting with <c>--background</c>.</summary>
public sealed class RunKeyStartupService(IUserRegistry registry, string executable) : IStartupService
{
    public const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string ValueName = "D1V";

    public Task<bool> IsEnabledAsync() => Task.FromResult(registry.GetValue(RunKey, ValueName) is not null);

    public Task<bool> SetEnabledAsync(bool enabled)
    {
        if (enabled) registry.SetValue(RunKey, ValueName, $"\"{executable}\" --background");
        else registry.DeleteValue(RunKey, ValueName);
        return IsEnabledAsync();
    }
}

/// <summary>Packaged: the manifest's StartupTask (the user can still turn it off in Task Manager).</summary>
public sealed class PackagedStartupService : IStartupService
{
    public const string TaskId = "D1VStartup";

    public async Task<bool> IsEnabledAsync()
    {
        var task = await Windows.ApplicationModel.StartupTask.GetAsync(TaskId);
        return task.State is Windows.ApplicationModel.StartupTaskState.Enabled or Windows.ApplicationModel.StartupTaskState.EnabledByPolicy;
    }

    public async Task<bool> SetEnabledAsync(bool enabled)
    {
        var task = await Windows.ApplicationModel.StartupTask.GetAsync(TaskId);
        if (enabled) await task.RequestEnableAsync();
        else task.Disable();
        return await IsEnabledAsync();
    }
}
