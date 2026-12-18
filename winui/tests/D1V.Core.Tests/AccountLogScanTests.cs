using D1V.Core.Account;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>
/// Greps everything the account code logged during the tests for token-shaped strings (JWTs,
/// bearer headers, <c>sk-…</c> keys, <c>code=</c> / <c>password=</c> / <c>pai_api_key</c>
/// assignments). One test drives every path that traces, including failures that print the
/// request; it then scans its own lines and every line any account test wrote in this run.
/// </summary>
public sealed class AccountLogScanTests
{
    [Fact]
    public Task NothingTokenShapedReachesTheLog() => StoreTesting.OnUi(async ui =>
    {
        var f = new AccountFixture(ui);
        f.Backend.AddAccount("pat@example.com", "fake-test-pass-2");
        var secrets = new List<string?> { "fake-test-pass-2", DemoAccountBackend.DemoCode };

        // Every sign-in path, a wrong code and a wrong password.
        await f.Account.RestoreAsync();
        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.SignInWithCodeAsync(DemoAccountBackend.DemoEmail, "999999"));
        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.SignInWithPasswordAsync("pat@example.com", "fake-wrong-pass"));
        await f.Account.SignInWithPasswordAsync("pat@example.com", "fake-test-pass-2");
        secrets.Add(f.Tokens.Read());
        f.Account.SignOut();

        var start = f.Account.BeginOAuth(OAuthProvider.Google);
        var response = await f.Backend.SendAsync(new AccountHttpRequest(AccountHttpMethod.Get, start, new Dictionary<string, string>(), null, TimeSpan.FromSeconds(5)));
        var callback = new Uri(System.Text.Json.JsonDocument.Parse(response.Body).RootElement.GetString()!);
        secrets.Add(OAuthCallback.Query(callback)["code"]);
        Assert.True(await f.Account.HandleCallbackAsync(callback));
        secrets.Add(f.Tokens.Read());

        // A refresh, a transport failure (which traces the request), then a revoked session.
        f.Backend.Failures["/api/user/membership"] = new Queue<int>([401]);
        await f.Account.RefreshMembershipAsync();
        secrets.Add(f.Api.Token);
        f.Backend.Offline = true;
        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.RefreshUserAsync());
        f.Backend.Offline = false;
        f.Backend.RevokeSessions(DemoAccountBackend.DemoEmail);
        await Assert.ThrowsAsync<AccountApiException>(() => f.Account.RefreshUserAsync());
        await StoreTesting.Eventually(() => f.Account.SessionExpired);

        Assert.NotEmpty(f.Log.Lines);
        f.Log.AssertClean([.. secrets]);

        // Objects that hold secrets print without them.
        var key = f.Backend.PaiKeyPrefix + "0123456789abcdef";
        Assert.DoesNotContain(key, new LocalSetDefaultEnvParams("p1", key, null).ToString());
        Assert.DoesNotContain(secrets[2]!, f.Api.ToString());
        Assert.DoesNotContain(secrets[3]!, new ActivationLikeCallback(callback).ToString());

        // And every line any account test logged so far in this run.
        foreach (var line in CapturingAccountLog.All)
            Assert.False(AccountRedactor.LooksSecret(line), $"token-shaped text in the log: {line}");
    });

    /// <summary>What the app's activation record prints for a callback (D1V.Platform's ActivationRequest.SignInCallback does the same).</summary>
    private sealed record ActivationLikeCallback(Uri Url)
    {
        public override string ToString() => AccountRedactor.Redact(Url.OriginalString);
    }
}
