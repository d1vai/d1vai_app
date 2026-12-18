using D1V.Core.Account;
using D1V.Platform.Activation;
using D1V.Platform.Auth;
using D1V.Platform.Shell;

namespace D1V.Platform.Tests;

/// <summary>
/// The Windows side of the account: the DPAPI token file, the d1vai:// registration, the device
/// tag (the Mac's rule), the browser launcher's URL check, and the sign-in callback activation.
/// </summary>
public sealed class AccountPlatformTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "d1v-account-tests-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch (Exception) { }
    }

    [Fact]
    public void TheTokenIsStoredEncryptedForTheCurrentUser()
    {
        if (!OperatingSystem.IsWindows()) return; // DPAPI exists only on Windows.
        var store = new ProtectedTokenStore(_dir);
        Assert.Null(store.Read());
        var token = new DemoAccountBackend().MintToken();
        store.Write(token);
        Assert.Equal(token, store.Read());
        Assert.Equal(token, new ProtectedTokenStore(_dir).Read());

        // On disk it is not readable as text.
        var bytes = File.ReadAllBytes(store.FilePath);
        var text = System.Text.Encoding.UTF8.GetString(bytes);
        Assert.DoesNotContain(token, text);
        Assert.DoesNotContain("eyJ", text);
        Assert.False(AccountRedactor.LooksSecret(text));
        Assert.Empty(Directory.GetFiles(_dir).Where(f => f != store.FilePath));

        store.Delete();
        Assert.Null(store.Read());
        Assert.False(File.Exists(store.FilePath));
        Assert.DoesNotContain(token, store.ToString());
    }

    [Fact]
    public void ACorruptTokenFileReadsAsSignedOut()
    {
        if (!OperatingSystem.IsWindows()) return;
        Directory.CreateDirectory(_dir);
        var store = new ProtectedTokenStore(_dir);
        File.WriteAllBytes(store.FilePath, [1, 2, 3, 4]);
        Assert.Null(store.Read());
    }

    [Fact]
    public void RegistersTheSignInSchemeForThisExe()
    {
        var registry = new MemoryRegistry();
        var registration = new LoginProtocolRegistration(registry, @"C:\Apps\D1V\D1V.exe");
        Assert.False(registration.IsRegisteredToThisExe);
        registration.Register();
        Assert.True(registration.IsRegisteredToThisExe);
        Assert.Equal("\"C:\\Apps\\D1V\\D1V.exe\" --uri \"%1\"", LoginProtocolRegistration.Command(@"C:\Apps\D1V\D1V.exe"));
        Assert.Contains(registry.Values, kv => kv.Key.Contains(@"Software\Classes\d1vai", StringComparison.OrdinalIgnoreCase));
        registration.Unregister();
        Assert.False(registration.IsRegisteredToThisExe);
    }

    [Fact]
    public void TheDeviceTagFollowsTheMacRule()
    {
        // SHA-256 of the Mac's salt + the hardware id, first 8 hex digits (DeviceIdentity.swift).
        Assert.Equal("8ac2db19", WindowsDeviceIdentity.TagFromSeed("4C4C4544-0042-3010-8051-B4C04F4E3132"));
        var device = new WindowsDeviceIdentity(Path.Combine(_dir, "seed"), () => "4C4C4544-0042-3010-8051-B4C04F4E3132", () => "DEV·BOX\r\n");
        Assert.Equal("8ac2db19", device.Tag);
        Assert.Equal("DEV-BOX", device.DisplayName);
        Assert.Equal("PC", WindowsDeviceIdentity.SanitizedName("  "));
        Assert.Equal(40, WindowsDeviceIdentity.SanitizedName(new string('x', 80)).Length);

        // Without a machine id: a random seed kept in a file, stable across runs.
        var a = new WindowsDeviceIdentity(Path.Combine(_dir, "seed"), () => null, () => "PC1");
        var b = new WindowsDeviceIdentity(Path.Combine(_dir, "seed"), () => null, () => "PC1");
        Assert.Equal(a.Tag, b.Tag);
        Assert.Matches("^[0-9a-f]{8}$", a.Tag);
    }

    [Fact]
    public void TheBrowserOpensOnlyHttpsOrLoopbackPages()
    {
        var opened = new List<string>();
        var launcher = new SystemBrowserSignInLauncher(opened.Add);
        Assert.True(launcher.Open(new Uri("https://api.d1v.ai/api/oauth/google/start?redirectTo=d1vai%3A%2F%2Flogin")));
        Assert.True(launcher.Open(new Uri("http://127.0.0.1:8123/api/oauth/github/start")));
        Assert.False(launcher.Open(new Uri("http://api.example.com/start")));
        Assert.False(launcher.Open(new Uri("file:///C:/Windows/System32/calc.exe")));
        Assert.Equal(2, opened.Count);
    }

    [Fact]
    public void TheSignInCallbackIsAnActivationThatNeverPrintsItsCode()
    {
        var code = new DemoAccountBackend().MintToken();
        var url = $"d1vai://login?app_state=abc&oauth=google&code={code}";
        var (request, _) = ActivationParser.ParseProcessCommandLine($"\"C:\\D1V\\D1V.exe\" --uri \"{url}\"", ["C:\\D1V\\D1V.exe", "--uri", url], testMode: false);
        var callback = Assert.IsType<ActivationRequest.SignInCallback>(request);
        Assert.Equal(code, OAuthCallback.Query(callback.Url)["code"]);
        Assert.DoesNotContain(code, callback.ToString());
        Assert.IsType<ActivationRequest.SignInCallback>(ActivationParser.ParseUri(new Uri(url)));
        // Other d1vai:// links are not sign-ins.
        Assert.IsType<ActivationRequest.Invalid>(ActivationParser.ParseUri(new Uri("d1vai://open?x=1")));
    }
}
