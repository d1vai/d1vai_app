using D1V.Core.Account;

namespace D1V.Core.Tests;

/// <summary>
/// The account (AuthSession.swift): restoring the stored session, the email code, password and
/// web sign-ins, the default invitation, expiry, and sign-out clearing everything.
/// </summary>
public sealed class AccountStoreTests
{
    [Fact]
    public Task SignsInWithAnEmailCodeAndStoresOnlyTheToken() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        var signedIn = 0;
        f.Account.SignedInEvent += () => signedIn++;
        await f.Account.RestoreAsync();
        // A new account: the code sign-in creates it, without a referral code.
        await f.Account.SendVerificationCodeAsync("new.user@example.com");
        await f.Account.SignInWithCodeAsync("new.user@example.com", DemoAccountBackend.DemoCode);

        Assert.Equal(AccountPhase.SignedIn, f.Account.Phase);
        Assert.Equal(1, signedIn);
        Assert.Equal("new.user@example.com", f.Account.User?.Email);
        var token = f.Tokens.Read();
        Assert.NotNull(token);
        Assert.Equal(token, f.Api.Token);
        // A new account without a referral code joins the default invitation (best effort).
        Assert.Equal(1, f.Backend.CallCount("POST /api/user/invitation/accept"));
        Assert.True(f.Account.User!.HasReferralCode);
        await StoreTesting.Eventually(() => f.Account.Membership is not null, "plan not loaded");
        Assert.Equal(AccountPlan.Build, f.Account.Plan);
        // The cache holds the user and plan, never the token.
        Assert.DoesNotContain(token!, f.Cache.Get(AccountStore.UserCacheKey) ?? "");
        Assert.DoesNotContain(token!, f.Cache.Get(AccountStore.MembershipCacheKey) ?? "");
        f.Log.AssertClean(token, DemoAccountBackend.DemoCode);
    });

    [Fact]
    public Task AWrongCodeLeavesYouSignedOut() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        await f.Account.RestoreAsync();
        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.SignInWithCodeAsync(DemoAccountBackend.DemoEmail, "111111"));
        Assert.Equal(AccountPhase.SignedOut, f.Account.Phase);
        Assert.Null(f.Tokens.Read());
        Assert.Null(f.Api.Token);
    });

    [Fact]
    public Task RestoresAStoredSessionAndShowsTheCachedUserFirst() => StoreTesting.OnUi(async ui =>
    {
        var backend = new DemoAccountBackend();
        var first = new AccountFixture(ui, backend: backend);
        await first.SignInAsync();
        await StoreTesting.Eventually(() => first.Account.Membership is not null);

        var second = new AccountFixture(ui, first.Tokens.Read(), backend);
        foreach (var key in new[] { AccountStore.UserCacheKey, AccountStore.MembershipCacheKey }) second.Cache.Set(key, first.Cache.Get(key));
        backend.Offline = true;
        await second.Account.RestoreAsync();
        // Offline: still signed in with the cached user and plan (the local workbench keeps working).
        Assert.Equal(AccountPhase.SignedIn, second.Account.Phase);
        Assert.Equal(DemoAccountBackend.DemoEmail, second.Account.User?.Email);
        Assert.Equal(AccountPlan.Build, second.Account.Plan);

        var empty = new AccountFixture(ui);
        await empty.Account.RestoreAsync();
        Assert.Equal(AccountPhase.SignedOut, empty.Account.Phase);
    });

    [Fact]
    public Task WebSignInAcceptsOnlyTheCallbackOfASignInStartedHere() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        await f.Account.RestoreAsync();

        // A callback nobody asked for (e.g. a link on a web page) is ignored.
        var stray = await CallbackFor(f, f.Api.OAuthStartUrl(OAuthProvider.Google, OAuthCallback.Redirect));
        Assert.False(await f.Account.HandleCallbackAsync(stray));
        Assert.False(f.Account.IsSignedIn);

        var start = f.Account.BeginOAuth(OAuthProvider.GitHub);
        Assert.Equal(OAuthProvider.GitHub, f.Account.PendingProvider);
        Assert.Equal("/api/oauth/github/start", start.AbsolutePath);
        var callback = await CallbackFor(f, start);
        Assert.StartsWith("d1vai://login?app_state=", callback.OriginalString);

        // The right shape with another sign-in's state is ignored too.
        var forged = new Uri(callback.OriginalString.Replace("app_state=", "app_state=0", StringComparison.Ordinal));
        Assert.False(await f.Account.HandleCallbackAsync(forged));
        Assert.True(await f.Account.HandleCallbackAsync(callback));
        Assert.True(f.Account.IsSignedIn);
        Assert.Null(f.Account.PendingProvider);
        // Replaying it does nothing.
        Assert.False(await f.Account.HandleCallbackAsync(callback));
        f.Log.AssertClean(f.Tokens.Read(), OAuthCallback.Query(callback)["code"]);
    });

    [Fact]
    public Task AWebSignInExpiresAndReportsProviderErrors() => StoreTesting.OnUi(async ui =>
    {
        var time = new ManualTime(DateTimeOffset.UtcNow);
        var f = new AccountFixture(ui, time: time);
        await f.Account.RestoreAsync();
        var start = f.Account.BeginOAuth(OAuthProvider.Microsoft);
        var callback = await CallbackFor(f, start);
        time.Advance(AccountStore.OAuthWindow + TimeSpan.FromMinutes(1));
        Assert.False(await f.Account.HandleCallbackAsync(callback));
        Assert.Null(f.Account.PendingProvider);

        var again = f.Account.BeginOAuth(OAuthProvider.Apple);
        var state = OAuthCallback.Query(new Uri(OAuthCallback.Query(again)["redirectTo"]))["app_state"];
        var error = await Assert.ThrowsAsync<AccountApiException>(() =>
            f.Account.HandleCallbackAsync(new Uri($"d1vai://login?app_state={state}&oauth_error=access_denied")));
        Assert.Equal(AccountErrorKind.OAuth, error.Kind);
        Assert.False(f.Account.IsSignedIn);
    });

    [Fact]
    public Task SignOutClearsTheTokenCacheAndPendingSignIn() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        await f.SignInAsync();
        await StoreTesting.Eventually(() => f.Account.Membership is not null);
        var ended = new List<AccountSessionEnd>();
        f.Account.SessionEnded += ended.Add;
        f.Account.SignOut();

        Assert.Equal(AccountPhase.SignedOut, f.Account.Phase);
        Assert.Null(f.Tokens.Read());
        Assert.Null(f.Api.Token);
        Assert.Null(f.Account.User);
        Assert.Null(f.Account.Membership);
        Assert.Null(f.Cache.Get(AccountStore.UserCacheKey));
        Assert.Null(f.Cache.Get(AccountStore.MembershipCacheKey));
        Assert.False(f.Account.SessionExpired);
        Assert.Equal([AccountSessionEnd.SignedOut], ended);
    });

    [Fact]
    public Task ARevokedSessionExpiresAfterOneQuietRefresh() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        await f.SignInAsync();
        var ended = new List<AccountSessionEnd>();
        f.Account.SessionEnded += ended.Add;
        f.Backend.RevokeSessions(DemoAccountBackend.DemoEmail);

        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.RefreshUserAsync());
        await StoreTesting.Eventually(() => !f.Account.IsSignedIn, "session not expired");
        Assert.True(f.Account.SessionExpired);
        Assert.Equal([AccountSessionEnd.Expired], ended);
        Assert.Null(f.Tokens.Read());
        Assert.Equal(1, f.Backend.CallCount("POST /api/user/token/refresh"));

        // Signing in again clears the notice.
        await f.Account.SignInWithCodeAsync(DemoAccountBackend.DemoEmail, DemoAccountBackend.DemoCode);
        Assert.False(f.Account.SessionExpired);
    });

    [Fact]
    public Task AnExpiredTokenIsRenewedQuietlyWhenTheServerAllows() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        await f.SignInAsync();
        var before = f.Tokens.Read();
        f.Backend.Failures["/api/user/membership"] = new Queue<int>([401]);
        await f.Account.RefreshMembershipAsync();
        await StoreTesting.Eventually(() => f.Tokens.Read() != before, "refreshed token not stored");
        Assert.True(f.Account.IsSignedIn);
        Assert.Equal(f.Api.Token, f.Tokens.Read());
    });

    /// <summary>Asks the fake backend's start page where it redirects (the browser's job), as the d1vai:// callback.</summary>
    private static async Task<Uri> CallbackFor(AccountFixture f, Uri start)
    {
        var response = await f.Backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, start, new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
        Assert.Equal(302, response.Status);
        return new Uri(System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString()!);
    }
}
