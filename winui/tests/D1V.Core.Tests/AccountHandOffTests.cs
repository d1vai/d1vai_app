using D1V.Core.Account;
using D1V.Core.Demo;
using D1V.Core.Store;
using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Core.Tests;

/// <summary>
/// Handing this PC's default D1V project to the daemon (DefaultEnvironmentBootstrap.swift),
/// against the demo daemon and the fake backend: sign-in creates the device's project and sets
/// it with <c>account.set_default_env</c>, D1V PAI then shows up in models.list, a second run
/// finds it already set, sign-out clears it (the project stays and is reused), a project deleted
/// elsewhere is recreated, and the key travels only in that one RPC.
/// </summary>
public sealed class AccountHandOffTests
{
    private static readonly FixedDeviceIdentity Device = new("a1b2c3d4", "Test PC");

    private sealed class Rig : IDisposable
    {
        public required DemoLocalDaemon Daemon { get; init; }
        public required LocalAgentStore Store { get; init; }
        public required AccountFixture Account { get; init; }
        public required AccountWorkbenchLink Link { get; init; }
        public required List<ScriptedLocalTransport> Transports { get; init; }

        /// <summary>Every line the app sent to the daemon.</summary>
        public IEnumerable<string> SentLines => Transports.SelectMany(t => t.SentLines);

        public IEnumerable<string> AccountCalls => SentLines.Select(Method).Where(m => m.StartsWith("account.", StringComparison.Ordinal));

        private static string Method(string line)
        {
            using var doc = System.Text.Json.JsonDocument.Parse(line);
            return doc.RootElement.TryGetProperty("method", out var m) ? m.GetString() ?? "" : "";
        }

        public void Dispose()
        {
            Link.Dispose();
            Daemon.Dispose();
        }
    }

    private static Rig Make(IUiDispatcher ui, DemoAccountBackend? backend = null)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var transports = new List<ScriptedLocalTransport>();
        var store = LocalAgentStore.Scripted(() =>
        {
            var t = daemon.Connect();
            transports.Add(t);
            return t;
        }, ui);
        var account = new AccountFixture(ui, backend: backend);
        var link = new AccountWorkbenchLink(account.Account, store, Device, account.Cache, () => true, log: account.Log);
        return new Rig { Daemon = daemon, Store = store, Account = account, Link = link, Transports = transports };
    }

    private static async Task<LocalAccountStatus> StatusAsync(Rig rig) => await rig.Store.Client.AccountStatusAsync();

    /// <summary>Polls an asynchronous condition without blocking the store thread.</summary>
    private static async Task EventuallyAsync(Func<Task<bool>> condition, string message)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        while (!await condition())
        {
            if (clock.Elapsed.TotalSeconds > 5) Assert.Fail(message);
            await Task.Delay(10);
        }
    }

    [Fact]
    public Task SignInHandsTheDeviceProjectToTheDaemonAndPaiAppears() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Store.Connection.IsConnected, "daemon not connected");
        var before = await rig.Store.LoadCatalogAsync(null, force: true);
        Assert.False(before!.Providers.Any(p => p.UsesAccountDefault));

        await rig.Account.SignInAsync();
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied, "default environment not applied");

        var project = Assert.Single(rig.Account.Backend.Projects);
        Assert.Equal("Local Workbench · Test PC · a1b2c3d4", project.Name);
        Assert.Equal("a1b2c3d4", project.DeviceTag);
        Assert.Equal(project.Id, (await StatusAsync(rig)).DefaultEnv?.ProjectId);
        Assert.Equal(project.Id, rig.Link.Bootstrap.RememberedProjectId(rig.Account.Account.User!.Id));
        Assert.Equal(["account.status", "account.set_default_env"], rig.AccountCalls.Distinct().Take(2));

        // The catalogues reload: D1V PAI is there through the account.
        await StoreTesting.Eventually(() => rig.Store.ModelCatalogs.TryGetValue("", out var c) && c.Providers.Any(p => p.UsesAccountDefault), "PAI not in models.list");

        // The key went to the daemon in exactly one request, and nowhere else: not in the log, the cache or the token store.
        var keyLines = rig.SentLines.Where(l => l.Contains(rig.Account.Backend.PaiKeyPrefix, StringComparison.Ordinal)).ToList();
        Assert.Single(keyLines);
        Assert.Contains("account.set_default_env", keyLines[0]);
        rig.Account.Log.AssertClean(rig.Account.Tokens.Read(), rig.Account.Backend.PaiKeyPrefix);
        foreach (var key in new[] { AccountStore.UserCacheKey, AccountStore.MembershipCacheKey, DefaultEnvironmentBootstrap.RememberedKey(rig.Account.Account.User!.Id, Device.Tag) })
            Assert.DoesNotContain(rig.Account.Backend.PaiKeyPrefix, rig.Account.Cache.Get(key) ?? "");

        // Again (a reconnect, an app launch): already set, nothing created or sent.
        Assert.Equal(DefaultEnvironmentBootstrap.Outcome.AlreadySet, await rig.Link.Bootstrap.RunAsync());
        Assert.Single(rig.Account.Backend.Projects);
        Assert.Single(rig.SentLines.Where(l => l.Contains(rig.Account.Backend.PaiKeyPrefix, StringComparison.Ordinal)));
    });

    [Fact]
    public Task SignOutClearsTheDaemonAndSigningInAgainReusesTheProject() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Store.Connection.IsConnected);
        await rig.Account.SignInAsync();
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied);
        var projectId = (await StatusAsync(rig)).DefaultEnv!.ProjectId;
        var sessions = rig.Store.Sessions.Count;
        // The composer has read the account's catalogue: it lists D1V PAI.
        Assert.Contains((await rig.Store.LoadCatalogAsync(null, force: true))!.Providers, p => p.UsesAccountDefault);

        rig.Account.Account.SignOut();
        await StoreTesting.Eventually(() => rig.AccountCalls.Contains("account.clear_default_env"), "daemon not told");
        await EventuallyAsync(async () => (await StatusAsync(rig)).DefaultEnv is null, "default environment still set");
        // Local sessions are untouched; the project stays on the server.
        Assert.Equal(sessions, rig.Store.Sessions.Count);
        Assert.Single(rig.Account.Backend.Projects);
        await StoreTesting.Eventually(() => rig.Store.ModelCatalogs.TryGetValue("", out var c) && !c.Providers.Any(p => p.UsesAccountDefault), "PAI still offered");

        await rig.Account.Account.SignInWithCodeAsync(DemoAccountBackend.DemoEmail, DemoAccountBackend.DemoCode);
        await EventuallyAsync(async () => (await StatusAsync(rig)).DefaultEnv?.ProjectId == projectId, "project not reused");
        Assert.Single(rig.Account.Backend.Projects);
    });

    [Fact]
    public Task ExpiryClearsTheDaemonToo() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Store.Connection.IsConnected);
        await rig.Account.SignInAsync();
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied);

        rig.Account.Backend.RevokeSessions(DemoAccountBackend.DemoEmail);
        await Assert.ThrowsAsync<AccountApiException>(() => rig.Account.Account.RefreshUserAsync());
        await StoreTesting.Eventually(() => rig.Account.Account.SessionExpired, "not expired");
        await EventuallyAsync(async () => (await StatusAsync(rig)).DefaultEnv is null, "default environment still set after expiry");
    });

    [Fact]
    public Task AProjectDeletedElsewhereIsRecreated() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Store.Connection.IsConnected);
        await rig.Account.SignInAsync();
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied);
        var first = (await StatusAsync(rig)).DefaultEnv!.ProjectId;

        rig.Account.Backend.DeleteProject(first);
        Assert.Equal(DefaultEnvironmentBootstrap.Outcome.Applied, await rig.Link.Bootstrap.RunAsync());
        var second = (await StatusAsync(rig)).DefaultEnv!.ProjectId;
        Assert.NotEqual(first, second);
        Assert.Single(rig.Account.Backend.Projects);
    });

    [Fact]
    public Task SignedInBeforeTheDaemonConnectsHandsOffOnConnect() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        await rig.Account.SignInAsync();
        Assert.Equal(DefaultEnvironmentBootstrap.Outcome.Skipped, await rig.Link.Bootstrap.RunAsync());
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied, "not applied on connect");
    });

    [Fact]
    public Task OfflineKeepsWhatTheDaemonHasAndLocalOnlySendsNothing() => StoreTesting.OnUi(async ui =>
    {
        using var rig = Make(ui);
        rig.Store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => rig.Store.Connection.IsConnected);
        // Local-only: never signed in, so no account.* call at all.
        await rig.Account.Account.RestoreAsync();
        Assert.Equal(DefaultEnvironmentBootstrap.Outcome.Skipped, await rig.Link.Bootstrap.RunAsync());
        Assert.Empty(rig.AccountCalls);

        await rig.Account.SignInAsync();
        await StoreTesting.Eventually(() => rig.Link.Bootstrap.LastOutcome == DefaultEnvironmentBootstrap.Outcome.Applied);
        rig.Account.Backend.Offline = true;
        Assert.Equal(DefaultEnvironmentBootstrap.Outcome.AlreadySet, await rig.Link.Bootstrap.RunAsync());
        Assert.NotNull((await StatusAsync(rig)).DefaultEnv);
    });
}
