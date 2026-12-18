using System.Text;
using D1V.Core.Account;

namespace D1V.Core.Tests;

/// <summary>
/// The API client against the fake backend: the Mac's request shapes (APIClient.swift), the
/// envelope, the base URL rule, and the quiet token refresh, including two requests that hit
/// 401 at once refreshing only once.
/// </summary>
public sealed class AccountClientTests
{
    private sealed class RecordingHttp(IAccountHttp inner) : IAccountHttp
    {
        public readonly List<AccountHttpRequest> Requests = [];

        public Task<AccountHttpResponse> SendAsync(AccountHttpRequest request, CancellationToken cancellationToken = default)
        {
            lock (Requests) Requests.Add(request);
            return inner.SendAsync(request, cancellationToken);
        }
    }

    private static (AccountApiClient Api, DemoAccountBackend Backend, CapturingAccountLog Log, RecordingHttp Http) Make(Func<string>? locale = null)
    {
        var backend = new DemoAccountBackend();
        var http = new RecordingHttp(backend);
        var log = new CapturingAccountLog();
        return (new AccountApiClient(http, new Uri("http://127.0.0.1:9"), locale ?? (() => "en"), log), backend, log, http);
    }

    [Fact]
    public async Task SendsTheMacRequestShapes()
    {
        var (api, _, log, http) = Make(() => "zh-Hans");
        await api.SendVerificationCodeAsync(DemoAccountBackend.DemoEmail);
        var token = await api.LoginWithCodeAsync(DemoAccountBackend.DemoEmail, DemoAccountBackend.DemoCode);
        Assert.StartsWith("eyJ", token);

        var verify = http.Requests[0];
        Assert.Equal(AccountHttpMethod.Post, verify.Method);
        Assert.Equal("/api/user/verify-code", verify.Url.AbsolutePath);
        var query = OAuthCallback.Query(verify.Url);
        Assert.Equal(DemoAccountBackend.DemoEmail, query["email"]);
        Assert.Equal("zh-Hans", query["locale"]);
        Assert.Null(verify.Body);
        Assert.False(verify.HasAuthorization);
        Assert.Equal("d1vai_app", verify.Headers["X-D1V-Client"]);
        Assert.Equal(AccountApiClient.UserAgent, verify.Headers["User-Agent"]);

        var login = http.Requests[1];
        Assert.Equal("/api/user/login", login.Url.AbsolutePath);
        var body = Encoding.UTF8.GetString(login.Body!);
        Assert.Contains("\"verify_code\":\"246810\"", body);
        Assert.Contains("\"client_language\"", body);

        api.Token = token;
        var user = await api.UserInfoAsync();
        Assert.Equal(DemoAccountBackend.DemoEmail, user.Email);
        Assert.Equal("Bearer " + token, http.Requests[^1].Headers["Authorization"]);
        // Requests print without their credentials.
        Assert.DoesNotContain(token, http.Requests[^1].ToString());
        Assert.DoesNotContain("246810", login.ToString());
        log.AssertClean(token);
    }

    [Fact]
    public async Task ReadsBusinessErrorsFromTheEnvelope()
    {
        var (api, _, _, _) = Make();
        var error = await Assert.ThrowsAsync<AccountApiException>(() => api.LoginWithCodeAsync(DemoAccountBackend.DemoEmail, "000000"));
        Assert.Equal(AccountErrorKind.Business, error.Kind);
        Assert.Contains("Invalid verification code", error.ServerMessage);

        // A wrong password is a 400 on a public endpoint: never a session expiry.
        var password = await Assert.ThrowsAsync<AccountApiException>(() => api.LoginWithPasswordAsync(DemoAccountBackend.DemoEmail, "wrong"));
        Assert.NotEqual(AccountErrorKind.Unauthorized, password.Kind);
    }

    [Fact]
    public async Task PasswordSignInWorksForAccountsWithAPassword()
    {
        var (api, backend, log, _) = Make();
        backend.AddAccount("pat@example.com", "fake-test-pass-1", "Pat");
        var token = await api.LoginWithPasswordAsync("pat@example.com", "fake-test-pass-1");
        api.Token = token;
        Assert.Equal("Pat", (await api.UserInfoAsync()).DisplayName);
        log.AssertClean(token, "fake-test-pass-1");
    }

    [Fact]
    public void TheBaseUrlIsProductionUnlessAnHttpsOrLoopbackOverrideIsGiven()
    {
        Assert.Equal(AccountApiClient.DefaultBaseUrl, AccountApiClient.ResolveBaseUrl(_ => null));
        Assert.Equal(new Uri("http://127.0.0.1:8123/"), AccountApiClient.ResolveBaseUrl(_ => "http://127.0.0.1:8123"));
        Assert.Equal(new Uri("http://localhost:8123/"), AccountApiClient.ResolveBaseUrl(_ => "http://localhost:8123/"));
        Assert.Equal(new Uri("https://staging-api.example.test/"), AccountApiClient.ResolveBaseUrl(_ => "https://staging-api.example.test"));
        // Plain http to another host, credentials in the URL and other schemes fall back to production.
        Assert.Equal(AccountApiClient.DefaultBaseUrl, AccountApiClient.ResolveBaseUrl(_ => "http://api.example.com"));
        Assert.Equal(AccountApiClient.DefaultBaseUrl, AccountApiClient.ResolveBaseUrl(_ => "https://user:pw@api.example.com"));
        Assert.Equal(AccountApiClient.DefaultBaseUrl, AccountApiClient.ResolveBaseUrl(_ => "file:///c:/x"));
        Assert.True(new AccountApiClient(new DemoAccountBackend()).IsProduction);
    }

    [Fact]
    public void BuildsUrlsLikeTheMac()
    {
        var api = new AccountApiClient(new DemoAccountBackend(), new Uri("https://api.example.test/api"));
        Assert.Equal("https://api.example.test/api/user/info", api.Url("/api/user/info").AbsoluteUri);
        var start = api.OAuthStartUrl(OAuthProvider.GitHub, OAuthCallback.RedirectFor("abc"));
        Assert.Equal("/api/oauth/github/start", start.AbsolutePath);
        Assert.Equal("d1vai://login?app_state=abc", OAuthCallback.Query(start)["redirectTo"]);
        Assert.True(AccountApiClient.IsPublicEndpoint("/api/user/login"));
        Assert.True(AccountApiClient.IsPublicEndpoint("/api/oauth/google/exchange"));
        Assert.False(AccountApiClient.IsPublicEndpoint("/api/user/info"));
    }

    [Fact]
    public async Task TwoRequestsHitting401AtOnceRefreshOnce()
    {
        var (api, backend, log, _) = Make();
        var token = backend.MintToken();
        api.Token = token;
        var refreshed = 0;
        var invalid = 0;
        api.TokenRefreshed += _ => Interlocked.Increment(ref refreshed);
        api.SessionInvalid += () => Interlocked.Increment(ref invalid);
        backend.Latency = TimeSpan.FromMilliseconds(60);
        backend.Failures["/api/user/info"] = new Queue<int>([401, 401]);

        var results = await Task.WhenAll(api.UserInfoAsync(), api.UserInfoAsync(), Task.Run(() => api.UserInfoAsync()));

        Assert.All(results, user => Assert.Equal(DemoAccountBackend.DemoEmail, user.Email));
        Assert.Equal(1, backend.CallCount("POST /api/user/token/refresh"));
        Assert.Equal(1, refreshed);
        Assert.Equal(0, invalid);
        Assert.NotEqual(token, api.Token);
        log.AssertClean(token, api.Token);
    }

    [Fact]
    public async Task ARevokedSessionIsReportedOnceAndNotRetriedForever()
    {
        var (api, backend, log, _) = Make();
        var token = backend.MintToken();
        api.Token = token;
        var invalid = 0;
        api.SessionInvalid += () => Interlocked.Increment(ref invalid);
        backend.RevokeSessions(DemoAccountBackend.DemoEmail);
        backend.Latency = TimeSpan.FromMilliseconds(30);

        var a = Assert.ThrowsAsync<AccountApiException>(() => api.UserInfoAsync());
        var b = Assert.ThrowsAsync<AccountApiException>(() => api.MembershipAsync());
        var errors = await Task.WhenAll(a, b);

        Assert.All(errors, e => Assert.Equal(AccountErrorKind.Unauthorized, e.Kind));
        Assert.Equal(1, backend.CallCount("POST /api/user/token/refresh"));
        Assert.Equal(1, invalid);
        log.AssertClean(token);
    }

    [Fact]
    public async Task AnUnreachableRefreshKeepsTheSession()
    {
        var (api, backend, _, _) = Make();
        api.Token = backend.MintToken();
        var invalid = 0;
        api.SessionInvalid += () => invalid++;
        backend.Failures["/api/user/info"] = new Queue<int>([401]);
        backend.Failures["/api/user/token/refresh"] = new Queue<int>([503]);

        var error = await Assert.ThrowsAsync<AccountApiException>(() => api.UserInfoAsync());
        Assert.Equal(AccountErrorKind.Unauthorized, error.Kind);
        Assert.Equal(0, invalid);
        Assert.NotNull(api.Token);

        backend.Offline = true;
        var offline = await Assert.ThrowsAsync<AccountApiException>(() => api.UserInfoAsync());
        Assert.Equal(AccountErrorKind.Transport, offline.Kind);
        Assert.Equal(0, invalid);
    }

    [Fact]
    public async Task ProactiveRefreshSlidesTheSessionAfterAQuarterOfItsLifetime()
    {
        var time = new ManualTime(new DateTimeOffset(2026, 12, 1, 9, 0, 0, TimeSpan.Zero));
        var backend = new DemoAccountBackend(time.GetUtcNow);
        var log = new CapturingAccountLog();
        var api = new AccountApiClient(backend, new Uri("http://127.0.0.1:9"), log: log, time: time);
        var token = backend.MintToken(lifetime: TimeSpan.FromHours(100));
        api.Token = token;

        Assert.False(await api.RefreshIfDueAsync());
        Assert.Equal(0, backend.CallCount("POST /api/user/token/refresh"));

        time.Advance(TimeSpan.FromHours(13));
        Assert.True(await api.RefreshIfDueAsync());
        Assert.NotEqual(token, api.Token);
        // Not again within five minutes, even when forced by the timer.
        Assert.False(await api.RefreshIfDueAsync());
        Assert.Equal(1, backend.CallCount("POST /api/user/token/refresh"));
        log.AssertClean(token, api.Token);
    }

    [Fact]
    public void TheRedactorHidesEverythingTokenShaped()
    {
        var jwt = new DemoAccountBackend().MintToken();
        var text = $"Bearer {jwt} code=abc123 pai_api_key=sk-live-0123456789abcdef password=hunter2 token={jwt}";
        var redacted = AccountRedactor.Redact(text);
        Assert.True(AccountRedactor.LooksSecret(text));
        Assert.False(AccountRedactor.LooksSecret(redacted), redacted);
        Assert.DoesNotContain(jwt, redacted);
        Assert.DoesNotContain("abc123", redacted);
        Assert.DoesNotContain("hunter2", redacted);
        Assert.DoesNotContain("sk-live", redacted);

        var log = new CapturingAccountLog();
        log.Trace("account: login failed with " + jwt);
        Assert.DoesNotContain(jwt, log.Lines[0]);
    }

    [Fact]
    public void DecodesTokenClaimsWithoutTrustingThem()
    {
        var now = new DateTimeOffset(2026, 12, 1, 0, 0, 0, TimeSpan.Zero);
        var backend = new DemoAccountBackend(() => now);
        var fresh = backend.MintToken(lifetime: TimeSpan.FromHours(100), issuedAt: now);
        Assert.False(LoginTokenClaims.ShouldRefresh(fresh, now.AddHours(1)));
        Assert.True(LoginTokenClaims.ShouldRefresh(fresh, now.AddHours(26)));
        Assert.Null(LoginTokenClaims.Decode("not a token"));
        Assert.False(LoginTokenClaims.ShouldRefresh("not a token", now));
    }
}
