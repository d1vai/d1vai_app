using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using D1V.Core.Account;
using D1V.Platform.Shell;
using Microsoft.Win32;

namespace D1V.Platform.Auth;

/// <summary>
/// Opens a web sign-in page in the user's default browser. The Mac uses
/// ASWebAuthenticationSession, which is the system browser too; Windows has no equivalent for
/// unpackaged desktop apps (WebAuthenticationBroker is for UWP), so the app opens the browser
/// and the backend's bridge page sends the result back through <c>d1vai://login</c>.
/// No embedded web view sees the identity provider's page.
/// </summary>
public interface IWebSignInLauncher
{
    /// <summary>Opens <paramref name="url"/>; false when it is not an allowed sign-in address or nothing opened.</summary>
    bool Open(Uri url);
}

public sealed class SystemBrowserSignInLauncher(Action<string>? open = null) : IWebSignInLauncher
{
    private readonly Action<string> _open = open ?? (target => Process.Start(new ProcessStartInfo(target) { UseShellExecute = true })?.Dispose());

    /// <summary>https anywhere, or http to a loopback host (the local fake backend). Nothing else is handed to the shell.</summary>
    public static bool IsAllowed(Uri url) =>
        url.IsAbsoluteUri && string.IsNullOrEmpty(url.UserInfo)
        && (url.Scheme == Uri.UriSchemeHttps || (url.Scheme == Uri.UriSchemeHttp && url.IsLoopback));

    public bool Open(Uri url)
    {
        if (!IsAllowed(url)) return false;
        try
        {
            _open(url.AbsoluteUri);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

/// <summary>
/// <c>d1vai://</c> for the unpackaged app (the MSIX declares it in its manifest): the scheme the
/// backend's OAuth bridge opens after a web sign-in, the same one the Mac app receives.
/// </summary>
public sealed class LoginProtocolRegistration
{
    private const string Key = @"Software\Classes\" + OAuthCallback.Scheme;
    private readonly IUserRegistry _registry;
    private readonly string _executable;

    public LoginProtocolRegistration(IUserRegistry registry, string executable)
    {
        _registry = registry;
        _executable = executable;
    }

    public bool IsRegisteredToThisExe => _registry.GetValue($@"{Key}\shell\open\command", null) == Command(_executable);

    /// <summary>Points d1vai:// at this exe (idempotent; follows the exe when it moves).</summary>
    public void Register()
    {
        if (IsRegisteredToThisExe) return;
        _registry.SetValue(Key, null, "URL:D1V Sign-In");
        _registry.SetValue(Key, "URL Protocol", "");
        _registry.SetValue($@"{Key}\DefaultIcon", null, $"\"{_executable}\",0");
        _registry.SetValue($@"{Key}\shell\open\command", null, Command(_executable));
    }

    public void Unregister() => _registry.DeleteTree(Key);

    /// <summary>The link after <c>--uri</c>: the whole rest of the command line is the link, so quotes in it cannot add switches.</summary>
    public static string Command(string executable) => $"\"{executable}\" {Activation.ActivationParser.UriSwitch} \"%1\"";
}

/// <summary>
/// This PC for the default-environment bootstrap (MacDeviceIdentity): the tag is the first 8 hex
/// characters of SHA-256(salt + MachineGuid). The MachineGuid never leaves this type. When it
/// cannot be read, a random seed kept in the app's data folder is used (survives restarts and
/// sign-out, not a reinstall that wipes the folder).
/// </summary>
public sealed class WindowsDeviceIdentity : IDeviceIdentity
{
    public const string Salt = "ai.d1v.app.local-workbench.device-tag.v1";
    public const int MaximumNameLength = 40;
    private readonly Lazy<string> _tag;
    private readonly Lazy<string> _name;

    public WindowsDeviceIdentity(string fallbackSeedPath, Func<string?>? machineGuid = null, Func<string?>? machineName = null)
    {
        _tag = new Lazy<string>(() => TagFromSeed((machineGuid ?? ReadMachineGuid)() is { Length: > 0 } guid ? guid : FallbackSeed(fallbackSeedPath)));
        _name = new Lazy<string>(() => SanitizedName((machineName ?? (() => Environment.MachineName))()));
    }

    public string Tag => _tag.Value;
    public string DisplayName => _name.Value;

    public static string TagFromSeed(string seed) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Salt + seed)))[..8].ToLowerInvariant();

    /// <summary>Trimmed, without the "·" separator or line breaks, at most 40 characters; "PC" when empty.</summary>
    public static string SanitizedName(string? name)
    {
        var cleaned = string.Join(' ', (name ?? "").Replace('·', '-').Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)).Trim();
        if (cleaned.Length == 0) return "PC";
        return cleaned.Length > MaximumNameLength ? cleaned[..MaximumNameLength].Trim() : cleaned;
    }

    private static string? ReadMachineGuid()
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            using var key = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64).OpenSubKey(@"SOFTWARE\Microsoft\Cryptography");
            return key?.GetValue("MachineGuid") as string;
        }
        catch (Exception) { return null; }
    }

    private static string FallbackSeed(string path)
    {
        try
        {
            if (File.Exists(path) && File.ReadAllText(path).Trim() is { Length: > 0 } existing) return existing;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var seed = Guid.NewGuid().ToString();
            File.WriteAllText(path, seed);
            return seed;
        }
        catch (Exception) { return Environment.MachineName; }
    }

    public override string ToString() => $"WindowsDeviceIdentity({Tag})";
}
