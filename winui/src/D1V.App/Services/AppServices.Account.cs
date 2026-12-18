using D1V.Core.Account;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Platform.Activation;
using D1V.Platform.Auth;
using D1V.Platform.Settings;
using D1V.Platform.Shell;

namespace D1V.App.Services;

/// <summary>
/// The D1V account: sign-in, the session token (DPAPI, current user), the plan, and the link that
/// hands this PC's default D1V project to the daemon (see AccountWorkbenchLink). The API base URL
/// is production unless <c>%D1V_API_BASE_URL%</c> names another https (or loopback http) server.
/// Demo mode answers from D1V.Core's DemoAccountBackend; <c>--demo-account</c> starts signed in.
/// </summary>
public static partial class AppServices
{
    /// <summary>The account log: the app log, every line already redacted by the account code.</summary>
    private static readonly IAccountLog AccountLog = new DelegateAccountLog(message => Diagnostics.Log(message));

    private static string AccountLocale() => D1V.Core.Localization.L.IsChinese ? "zh-Hans" : "en";

    /// <summary>The real account (or, for screenshot runs, one that never touches the stored session).</summary>
    internal static (AccountStore Account, Func<Uri, bool> OpenSignInPage) LiveAccount(IUiDispatcher ui, ISettingsStore settings, LaunchOptions options)
    {
        var api = new AccountApiClient(new HttpClientAccountHttp(), AccountApiClient.ResolveBaseUrl(), AccountLocale, AccountLog);
        if (!api.IsProduction) Diagnostics.Log($"account: API base URL overridden ({api.BaseUrl.GetLeftPart(UriPartial.Authority)})");
        IAccountTokenStore tokens = options.ScreenshotPath is not null
            ? new MemoryAccountTokenStore()
            : new ProtectedTokenStore(Path.Combine(AppPaths.AppDataRoot(), "secrets"));
        var account = new AccountStore(api, tokens, settings, ui, AccountLog);
        var browser = new SystemBrowserSignInLauncher();
        return (account, browser.Open);
    }

    /// <summary>Demo mode: the in-process demo backend; signed in as the demo user with <c>--demo-account</c>.</summary>
    internal static (AccountStore Account, Func<Uri, bool> OpenSignInPage) DemoAccount(IUiDispatcher ui, ISettingsStore settings)
    {
        var backend = new DemoAccountBackend();
        var api = new AccountApiClient(backend, AccountApiClient.DefaultBaseUrl, AccountLocale, AccountLog);
        var signedIn = Environment.GetCommandLineArgs().Contains("--demo-account", StringComparer.OrdinalIgnoreCase);
        var account = new AccountStore(api, new MemoryAccountTokenStore(signedIn ? backend.MintToken() : null), settings, ui, AccountLog);
        AccountStore? self = account;
        // The demo has no browser round trip: ask the demo backend where its start page redirects, and deliver that callback.
        bool Open(Uri start)
        {
            _ = Task.Run(async () =>
            {
                var response = await backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, start, new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
                var location = System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString();
                if (location is not null && Uri.TryCreate(location, UriKind.Absolute, out var callback))
                    ui.Post(() => _ = self.HandleCallbackAsync(callback));
            });
            return true;
        }
        return (account, Open);
    }

    /// <summary>Registers d1vai:// (the web sign-in callback) for the unpackaged app; the MSIX declares it in its manifest.</summary>
    public static void RegisterSignInProtocol()
    {
        var identity = Get<IAppIdentity>();
        if (identity.IsPackaged) return;
        try { new LoginProtocolRegistration(Get<IUserRegistry>(), identity.LaunchExecutable).Register(); }
        catch (Exception e) { Diagnostics.Log($"sign-in protocol: {e.GetType().Name}"); }
    }

    internal static IDeviceIdentity DeviceIdentity() => new WindowsDeviceIdentity(Path.Combine(AppPaths.AppDataRoot(), "device-seed"));
}
