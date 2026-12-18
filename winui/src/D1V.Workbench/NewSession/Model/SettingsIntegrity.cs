using System.Security.Cryptography;
using System.Text;
using D1V.Core.Options;
using D1V.Core.Workbench;

namespace D1V.Workbench.NewSession;

/// <summary>
/// Seals setting values with an HMAC-SHA256 whose key the app keeps DPAPI-protected (the platform's
/// secret store, <c>%LOCALAPPDATA%\D1V\secrets</c>). A value written into a settings file by
/// anything but the app (an agent's shell command editing <c>workbench-settings.json</c>) carries no
/// valid seal and is not believed. Format: <c>v1.&lt;base64 mac&gt;.&lt;value&gt;</c>; the MAC
/// covers the setting's name and value, so a sealed value cannot be moved to another setting.
/// </summary>
public sealed class SettingsSeal
{
    private const string Prefix = "v1.";
    private readonly Func<byte[]> _key;

    public SettingsSeal(Func<byte[]> key) => _key = key;

    /// <summary>
    /// A seal whose key lives in a secret store: read with <paramref name="get"/>, created (32 random
    /// bytes) and saved with <paramref name="set"/> the first time. The app passes its DPAPI store.
    /// </summary>
    public static SettingsSeal FromSecretStore(Func<string?> get, Action<string> set)
    {
        byte[]? cached = null;
        var gate = new object();
        return new SettingsSeal(() =>
        {
            lock (gate)
            {
                if (cached is not null) return cached;
                if (get() is { Length: > 0 } stored)
                {
                    try { return cached = Convert.FromBase64String(stored); } catch (FormatException) { }
                }
                var fresh = RandomNumberGenerator.GetBytes(32);
                set(Convert.ToBase64String(fresh));
                return cached = fresh;
            }
        });
    }

    public string Seal(string name, string value) => Prefix + Mac(name, value) + "." + value;

    /// <summary>The value when <paramref name="sealedValue"/> carries a valid seal for <paramref name="name"/>, else null.</summary>
    public string? Open(string name, string? sealedValue)
    {
        if (sealedValue is null || !sealedValue.StartsWith(Prefix, StringComparison.Ordinal)) return null;
        var dot = sealedValue.IndexOf('.', Prefix.Length);
        if (dot < 0) return null;
        var mac = sealedValue[Prefix.Length..dot];
        var value = sealedValue[(dot + 1)..];
        return CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(mac), Encoding.ASCII.GetBytes(Mac(name, value))) ? value : null;
    }

    private string Mac(string name, string value) =>
        Convert.ToBase64String(HMACSHA256.HashData(_key(), Encoding.UTF8.GetBytes(name + "\0" + value)));
}

/// <summary>
/// The workbench settings with the permission settings sealed: <c>bypassPermissionsAccepted</c> and
/// <c>defaultPreset</c> are written sealed and only believed with a valid seal. A plain or edited
/// value (an agent rewriting the file, or a settings file from before this check) is removed, so
/// Bypass counts as not accepted and new sessions start in Ask. Every other key passes through.
/// </summary>
public sealed class SealedPresetSettings : ISettingsStore
{
    public static readonly IReadOnlySet<string> SealedKeys = new HashSet<string>(StringComparer.Ordinal)
    {
        PermissionPresetMemory.BypassAcceptedKey,
        PermissionPresetMemory.DefaultPresetKey,
    };

    private readonly ISettingsStore _inner;
    private readonly SettingsSeal _seal;
    private readonly Action<string>? _log;

    public SealedPresetSettings(ISettingsStore inner, SettingsSeal seal, Action<string>? log = null)
    {
        _inner = inner;
        _seal = seal;
        _log = log;
    }

    public string? Get(string key)
    {
        var raw = _inner.Get(key);
        if (!SealedKeys.Contains(key) || raw is null) return raw;
        if (_seal.Open(key, raw) is { } value) return value;
        // Not written by the app: reset to the safe default (Ask, Bypass not accepted).
        _log?.Invoke($"settings: {key} was changed outside D1V; reset");
        _inner.Set(key, null);
        return null;
    }

    public void Set(string key, string? value) =>
        _inner.Set(key, SealedKeys.Contains(key) && value is not null ? _seal.Seal(key, value) : value);
}

/// <summary>
/// The terminal shell setting (<c>TerminalShell</c> in settings.json) is used only when it is one of
/// the shells found at their system locations, or carries an approval sealed by the Settings page
/// (<see cref="Approve"/>, saved in the secret store when the user sets it there). Anything else
/// (an edited file naming some other program) falls back to the automatic choice.
/// </summary>
public static class TerminalShellPolicy
{
    public const string SealName = "terminalShell";

    /// <summary>Shells at fixed system locations (never a PATH lookup): PowerShell 7, Windows PowerShell, cmd, WSL, Git Bash.</summary>
    public static IReadOnlyList<string> DetectedShells(Func<string, string?> environment, Func<string, bool> fileExists)
    {
        var system = environment("SystemRoot") ?? @"C:\Windows";
        var programFiles = environment("ProgramFiles") ?? @"C:\Program Files";
        string[] candidates =
        [
            programFiles + @"\PowerShell\7\pwsh.exe",
            programFiles + @"\PowerShell\7-preview\pwsh.exe",
            system + @"\System32\WindowsPowerShell\v1.0\powershell.exe",
            system + @"\System32\cmd.exe",
            system + @"\System32\wsl.exe",
            programFiles + @"\Git\bin\bash.exe",
        ];
        return candidates.Where(fileExists).ToList();
    }

    /// <summary>The seal the Settings page stores when the user sets <paramref name="shell"/>.</summary>
    public static string Approve(string shell, SettingsSeal seal) => seal.Seal(SealName, Normal(shell));

    /// <summary>The configured shell when it may be used, else null (automatic).</summary>
    public static string? Accept(string? configured, IReadOnlyCollection<string> detected, string? approval, SettingsSeal seal)
    {
        if (string.IsNullOrWhiteSpace(configured)) return null;
        var shell = Normal(configured);
        if (detected.Any(d => string.Equals(Normal(d), shell, StringComparison.OrdinalIgnoreCase))) return configured;
        return seal.Open(SealName, approval) is { } approved && string.Equals(approved, shell, StringComparison.OrdinalIgnoreCase) ? configured : null;
    }

    private static string Normal(string path) => path.Trim().Trim('"').Replace('/', '\\');
}
