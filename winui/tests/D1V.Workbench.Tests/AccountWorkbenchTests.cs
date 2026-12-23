using System.Text.RegularExpressions;
using D1V.Core.Account;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Settings;

namespace D1V.Workbench.Tests;

/// <summary>
/// The account in the workbench: the gating matrix (signed in / local-only / offline / expired),
/// the sign-in screen's flow, the entry switching between local-only and signed in without
/// touching sessions, Settings → Account, and the account strings in English and Chinese.
/// </summary>
public sealed class AccountWorkbenchTests
{
    // MARK: Gating matrix

    public static TheoryData<AccountPhase, bool, bool, bool, EntryPhase, CloudAvailability, HostedModels, bool, bool, bool> Matrix => new()
    {
        // phase, expired, localOnly, online → entry, cloud, models, expired notice, offline notice, can sign in
        { AccountPhase.SignedIn, false, false, true, EntryPhase.Workbench, CloudAvailability.Available, HostedModels.Available, false, false, false },
        { AccountPhase.SignedIn, false, false, false, EntryPhase.Workbench, CloudAvailability.Offline, HostedModels.Offline, false, false, false },
        // Signed in wins over a remembered local-only choice.
        { AccountPhase.SignedIn, false, true, true, EntryPhase.Workbench, CloudAvailability.Available, HostedModels.Available, false, false, false },
        { AccountPhase.SignedOut, false, false, true, EntryPhase.SignIn, CloudAvailability.SignedOut, HostedModels.NeedsSignIn, false, false, true },
        // Offline and signed out: the sign-in screen says so, and still offers the local workbench.
        { AccountPhase.SignedOut, false, false, false, EntryPhase.SignIn, CloudAvailability.Offline, HostedModels.Offline, false, true, false },
        { AccountPhase.SignedOut, false, true, true, EntryPhase.Workbench, CloudAvailability.SignedOut, HostedModels.NeedsSignIn, false, false, true },
        { AccountPhase.SignedOut, false, true, false, EntryPhase.Workbench, CloudAvailability.Offline, HostedModels.Offline, false, true, false },
        // Expired: back to sign-in with the notice; a local-only user keeps the workbench and is told why D1V models went away.
        { AccountPhase.SignedOut, true, false, true, EntryPhase.SignIn, CloudAvailability.SignedOut, HostedModels.SessionExpired, true, false, true },
        { AccountPhase.SignedOut, true, true, true, EntryPhase.Workbench, CloudAvailability.SignedOut, HostedModels.SessionExpired, true, false, true },
        { AccountPhase.SignedOut, true, false, false, EntryPhase.SignIn, CloudAvailability.Offline, HostedModels.Offline, true, true, false },
        // Restoring counts as signed out (the stored session is read before the window shows).
        { AccountPhase.Restoring, false, false, true, EntryPhase.SignIn, CloudAvailability.SignedOut, HostedModels.NeedsSignIn, false, false, true },
    };

    [Theory]
    [MemberData(nameof(Matrix))]
    public void GatingMatrix(AccountPhase phase, bool expired, bool localOnly, bool online,
        EntryPhase entry, CloudAvailability cloud, HostedModels models, bool expiredNotice, bool offlineNotice, bool canSignIn)
    {
        var state = AccountGates.Evaluate(phase, expired, localOnly, online);
        Assert.Equal(entry, state.Phase);
        Assert.Equal(cloud, state.Cloud);
        Assert.Equal(models, state.Models);
        Assert.Equal(expiredNotice, state.ShowsExpiredNotice);
        Assert.Equal(offlineNotice, state.ShowsOfflineNotice);
        Assert.Equal(canSignIn, state.CanStartSignIn);
        // The model picker explains every case where D1V models are missing.
        Assert.Equal(models == HostedModels.Available, AccountGates.ModelsNote(models) is null);
    }

    // MARK: Entry with an account

    private sealed class Rig : IDisposable
    {
        public required SideFixture Side { get; init; }
        public required DemoAccountBackend Backend { get; init; }
        public required AccountStore Account { get; init; }
        public required MemoryAccountTokenStore Tokens { get; init; }
        public required ManualOnlineState Online { get; init; }
        public required EntryModel Entry { get; init; }

        public void Dispose()
        {
            Entry.Dispose();
            Side.Dispose();
        }
    }

    private static async Task<Rig> MakeAsync(IUiDispatcher ui, bool online = true, string? token = null, DemoAccountBackend? backend = null)
    {
        var side = await SideFixture.StartAsync(ui);
        backend ??= new DemoAccountBackend();
        var api = new AccountApiClient(backend, new Uri("http://127.0.0.1:9"), () => "en");
        var tokens = new MemoryAccountTokenStore(token);
        var account = new AccountStore(api, tokens, side.Settings, ui);
        var onlineState = new ManualOnlineState(online);
        var entry = new EntryModel(side.Settings, onlineState, side.Store, account, _ => true);
        var rig = new Rig { Side = side, Backend = backend, Account = account, Tokens = tokens, Online = onlineState, Entry = entry };
        await account.RestoreAsync();
        return rig;
    }

    [Fact]
    public Task SigningInFromLocalOnlyKeepsSessionsAndSigningOutReturnsToSignIn() => SideFixture.OnUi(async ui =>
    {
        using var rig = await MakeAsync(ui);
        var entry = rig.Entry;
        Assert.Equal(EntryPhase.SignIn, entry.Phase);
        Assert.False(entry.IsSignedIn);
        Assert.Equal(HostedModels.NeedsSignIn, entry.HostedModels);
        Assert.NotNull(entry.HostedModelsNote);
        Assert.False(entry.Summary.IsSignedIn);

        entry.ChooseLocalOnly();
        Assert.True(entry.IsLocalOnly);
        var sessions = rig.Side.Store.Sessions.Select(s => s.Id).ToList();

        // Sidebar "Sign In": the sign-in screen; then the email code.
        entry.LeaveLocalOnly();
        Assert.Equal(EntryPhase.SignIn, entry.Phase);
        var signIn = entry.SignIn!;
        signIn.Show(SignInStep.Email);
        signIn.Email = DemoAccountBackend.DemoEmail;
        await signIn.SendCodeAsync();
        Assert.Equal(SignInStep.Code, signIn.Step);
        signIn.Code = DemoAccountBackend.DemoCode;
        await signIn.SubmitAsync();

        Assert.True(entry.IsSignedIn);
        Assert.Equal(EntryPhase.Workbench, entry.Phase);
        Assert.False(entry.IsLocalOnly);
        Assert.False(rig.Side.Settings.GetBool(EntryModel.LocalOnlyKey));
        Assert.Equal(HostedModels.Available, entry.HostedModels);
        Assert.Equal(CloudAvailability.Available, entry.Cloud);
        Assert.Equal("Avery", entry.Summary.Title);
        await SideFixture.Eventually(() => entry.Summary.PlanBadge == "Build", "plan badge missing");
        Assert.Equal(SignInStep.Choose, signIn.Step);
        Assert.Equal("", signIn.Code);
        Assert.Equal(sessions, rig.Side.Store.Sessions.Select(s => s.Id).ToList());

        entry.SignOut();
        Assert.Equal(EntryPhase.SignIn, entry.Phase);
        Assert.Null(rig.Tokens.Read());
        Assert.Equal(sessions, rig.Side.Store.Sessions.Select(s => s.Id).ToList());
        // Local-only again, with the same sessions.
        entry.ChooseLocalOnly();
        Assert.Equal(EntryPhase.Workbench, entry.Phase);
        Assert.Equal(sessions, rig.Side.Store.Sessions.Select(s => s.Id).ToList());
    });

    [Fact]
    public Task AnExpiredSessionShowsTheNoticeOnTheSignInScreen() => SideFixture.OnUi(async ui =>
    {
        var backend = new DemoAccountBackend();
        using var rig = await MakeAsync(ui, token: backend.MintToken(), backend: backend);
        Assert.True(rig.Entry.IsSignedIn);
        Assert.Equal(EntryPhase.Workbench, rig.Entry.Phase);

        backend.RevokeSessions(DemoAccountBackend.DemoEmail);
        await Assert.ThrowsAsync<AccountApiException>(() => rig.Account.RefreshUserAsync());
        await SideFixture.Eventually(() => rig.Entry.Phase == EntryPhase.SignIn, "not back at sign-in");
        Assert.True(rig.Entry.State.ShowsExpiredNotice);
        Assert.Equal(HostedModels.SessionExpired, rig.Entry.HostedModels);
    });

    [Fact]
    public Task OfflineSignedOutStillOpensTheLocalWorkbench() => SideFixture.OnUi(async ui =>
    {
        using var rig = await MakeAsync(ui, online: false);
        Assert.Equal(OnlineGate.Offline, rig.Entry.SignInGate);
        Assert.True(rig.Entry.State.ShowsOfflineNotice);
        rig.Entry.ChooseLocalOnly();
        Assert.Equal(EntryPhase.Workbench, rig.Entry.Phase);
        Assert.Equal(HostedModels.Offline, rig.Entry.HostedModels);
        Assert.Equal(OnlineGate.Offline, rig.Entry.Gate());
        Assert.Equal(OnlineGate.Enabled, rig.Entry.Gate(requiresCloud: false));
    });

    // MARK: Sign-in screen

    [Fact]
    public Task TheSignInScreenValidatesLikeTheMac() => SideFixture.OnUi(async ui =>
    {
        using var rig = await MakeAsync(ui);
        var s = rig.Entry.SignIn!;
        s.Show(SignInStep.Email);
        foreach (var bad in new[] { "", "avery", "avery@", "@example.com", "avery@example", "avery@example.", "a@b@c.d" })
        {
            s.Email = bad;
            Assert.False(s.CanSendCode, bad);
        }
        s.Email = "  avery@example.com ";
        Assert.True(s.CanSendCode);
        await s.SendCodeAsync();
        Assert.Equal(SignInStep.Code, s.Step);
        Assert.InRange(s.ResendSeconds, 55, 60);
        s.Code = "123";
        Assert.False(s.CanSubmit);
        s.Code = "0000";
        Assert.True(s.CanSubmit);
        await s.SubmitAsync();
        Assert.NotNull(s.Error);
        Assert.False(rig.Account.IsSignedIn);

        // The password step forgets the password after an attempt and when left.
        s.Show(SignInStep.Password);
        s.Password = "fake-wrong-pass";
        Assert.True(s.CanSubmit);
        await s.SubmitAsync();
        Assert.Equal("", s.Password);
        Assert.NotNull(s.Error);
        s.Password = "x";
        s.Show(SignInStep.Email);
        Assert.Equal("", s.Password);

        s.Show(SignInStep.Password);
        s.Password = DemoAccountBackend.DemoPassword;
        await s.SubmitAsync();
        Assert.True(rig.Account.IsSignedIn);
        Assert.Equal("", s.Password);
    });

    [Fact]
    public Task WebSignInOpensTheBrowserAndFinishesOnTheCallback() => SideFixture.OnUi(async ui =>
    {
        var side = await SideFixture.StartAsync(ui);
        var backend = new DemoAccountBackend();
        var api = new AccountApiClient(backend, new Uri("http://127.0.0.1:9"));
        var account = new AccountStore(api, new MemoryAccountTokenStore(), side.Settings, ui);
        var opened = new List<Uri>();
        var browserWorks = false;
        using var entry = new EntryModel(side.Settings, new ManualOnlineState(true), side.Store, account, url => { opened.Add(url); return browserWorks; });
        await account.RestoreAsync();
        var s = entry.SignIn!;

        // No browser: says so, nothing waits.
        s.StartWebSignIn(OAuthProvider.Apple);
        Assert.Equal(SignInStep.Choose, s.Step);
        Assert.NotNull(s.Error);
        Assert.Null(account.PendingProvider);

        browserWorks = true;
        s.Show(SignInStep.OtherOptions);
        s.StartWebSignIn(OAuthProvider.Google);
        Assert.Equal(SignInStep.Browser, s.Step);
        Assert.Equal(OAuthProvider.Google, s.BrowserProvider);
        var start = opened[^1];
        Assert.Equal("/api/oauth/google/start", start.AbsolutePath);

        // Cancel, then a callback for that sign-in is ignored.
        var response = await backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, start, new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
        var callback = new Uri(System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString()!);
        s.Show(SignInStep.Choose);
        Assert.False(await entry.HandleSignInCallbackAsync(callback));
        Assert.False(account.IsSignedIn);

        s.StartWebSignIn(OAuthProvider.GitHub);
        response = await backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, opened[^1], new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
        callback = new Uri(System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString()!);
        Assert.True(await entry.HandleSignInCallbackAsync(callback));
        Assert.True(account.IsSignedIn);
        Assert.Equal(EntryPhase.Workbench, entry.Phase);
        Assert.Equal(SignInStep.Choose, s.Step);
        side.Dispose();
    });

    [Fact]
    public Task ContinueWithD1VAnswersOnlyItsOwnRequest() => SideFixture.OnUi(async ui =>
    {
        var side = await SideFixture.StartAsync(ui);
        var backend = new DemoAccountBackend();
        var account = new AccountStore(new AccountApiClient(backend, new Uri("http://127.0.0.1:9")), new MemoryAccountTokenStore(), side.Settings, ui);
        var opened = new List<Uri>();
        using var entry = new EntryModel(side.Settings, new ManualOnlineState(true), side.Store, account, url => { opened.Add(url); return true; });
        await account.RestoreAsync();
        var s = entry.SignIn!;

        async Task<Uri> Approve(Uri page)
        {
            var response = await backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, page, new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
            return new Uri(System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString()!);
        }

        s.StartBrowserSignIn();
        Assert.Equal(SignInStep.Browser, s.Step);
        Assert.Null(s.BrowserProvider);
        Assert.Equal("www.d1v.ai", opened[^1].Host);
        var old = await Approve(opened[^1]);
        // Opening the page again replaces the request: the first answer is ignored.
        s.StartBrowserSignIn();
        Assert.Equal(SignInStep.Browser, s.Step);
        Assert.False(await entry.HandleSignInCallbackAsync(old));
        Assert.False(account.IsSignedIn);

        var callback = await Approve(opened[^1]);
        Assert.True(await entry.HandleSignInCallbackAsync(callback));
        Assert.True(account.IsSignedIn);
        Assert.False(await entry.HandleSignInCallbackAsync(callback));
        side.Dispose();
    });

    // MARK: Settings → Account

    [Fact]
    public Task AccountSettingsShowThePlanAndUsage() => SideFixture.OnUi(async ui =>
    {
        var backend = new DemoAccountBackend();
        using var rig = await MakeAsync(ui, token: backend.MintToken(), backend: backend);
        var model = new AccountSettingsModel(rig.Entry);
        await model.RefreshAsync();
        Assert.True(model.IsSignedIn);
        Assert.Equal("Build", model.Summary.PlanBadge);
        Assert.NotNull(model.PlanSource);
        Assert.Contains(model.Usage, l => l.Label == AccountStrings.T("Acct_Projects") && l.Fraction is not null);
        Assert.Contains(model.Usage, l => l.Label == AccountStrings.T("Acct_WorkspaceHours"));
        Assert.Equal(AccountStrings.T("Acct_ModelsReady"), model.HostedModelsNote);
        Assert.Equal("https://www.d1v.ai/settings", AccountSettingsModel.ManageUrl.AbsoluteUri);

        model.SignOut();
        Assert.False(model.IsSignedIn);
        Assert.Empty(model.Usage);
        Assert.Equal(AccountStrings.T("Acct_NotSignedIn"), model.Summary.Title);
    });

    [Fact]
    public void CloudPagesHandOffToTheWebsite()
    {
        Assert.Equal("https://www.d1v.ai/dashboard", CloudPages.WebUrl(CloudPage.Projects).AbsoluteUri);
        Assert.Equal("https://www.d1v.ai/community", CloudPages.WebUrl(CloudPage.Community).AbsoluteUri);
        Assert.Equal("https://www.d1v.ai/chat", CloudPages.WebUrl(CloudPage.Chat).AbsoluteUri);
    }

    [Fact]
    public void TheSidebarSummaryPrefersTheNickname()
    {
        var user = AccountUser.FromCacheJson("""{"id":7,"slug":"avery-k","email":"avery@example.com","nickname":"Avery"}""")!;
        var summary = AccountSummary.Make(user, null, signedIn: true);
        Assert.Equal("Avery", summary.Title);
        Assert.Equal("avery@example.com", summary.Subtitle);
        Assert.Equal("Free", summary.PlanBadge);
        Assert.Contains("Avery", summary.AccessibleText);
        var signedOut = AccountSummary.Make(null, null, signedIn: false);
        Assert.False(signedOut.IsSignedIn);
        Assert.Null(signedOut.PlanBadge);
    }

    // MARK: Strings

    [Fact]
    public void AccountStringsExistInEnglishAndChineseWithTheSamePlaceholders()
    {
        var english = AccountStrings.Table("en-US");
        var chinese = AccountStrings.Table("zh-Hans");
        Assert.NotEmpty(english);
        Assert.Equal(english.Keys.OrderBy(k => k), chinese.Keys.OrderBy(k => k));
        foreach (var (key, text) in english)
            Assert.Equal(Regex.Matches(text, @"\{\d\}").Count, Regex.Matches(chinese[key], @"\{\d\}").Count);

        // Every Acct_ key the code uses exists.
        var root = Path.GetFullPath(Path.Combine(Root(), "..", "..", "src", "D1V.Workbench"));
        var used = new HashSet<string>(StringComparer.Ordinal);
        foreach (var file in Directory.EnumerateFiles(root, "*.cs", SearchOption.AllDirectories).Where(f => !f.Contains($"{Path.DirectorySeparatorChar}obj{Path.DirectorySeparatorChar}")))
            foreach (Match m in Regex.Matches(File.ReadAllText(file), "\"(Acct_[A-Za-z]+)\""))
                used.Add(m.Groups[1].Value);
        Assert.NotEmpty(used);
        var missing = used.Where(k => !english.ContainsKey(k)).ToList();
        Assert.True(missing.Count == 0, "missing: " + string.Join(", ", missing));
        Assert.Contains("登录", chinese["Acct_SignIn"]);
    }

    private static string Root([System.Runtime.CompilerServices.CallerFilePath] string path = "") => Path.GetDirectoryName(path)!;
}
