using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transport;

namespace D1V.Core.Tests;

/// <summary>
/// The daemon's <c>methods</c> list in <c>hello</c>: decoded tolerantly, answered from up front when present,
/// the lazy <c>method_not_found</c> memory when absent, and both reset when the client reconnects.
/// </summary>
public sealed class DaemonMethodsTests
{
    private static LocalClient MakeClient(Connections connections) =>
        new(connections.Open, requestTimeout: TimeSpan.FromSeconds(2),
            backoff: new LocalBackoff(TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(40)));

    /// <summary>Answers hello as <paramref name="version"/> with <paramref name="methods"/> (raw JSON, or none), and any other method with <c>method_not_found</c>.</summary>
    private static ScriptedLocalTransport.Responder Daemon(string version, string? methods) => (line, _) =>
    {
        if (Daemons.RequestOf(line) is not { } request) return [];
        if (request.Method == LocalMethod.Hello)
        {
            var list = methods is null ? "" : $$$""","methods":{{{methods}}}""";
            return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{"protocol":1,"daemon_version":"{{{version}}}","pid":77{{{list}}}}}"""];
        }
        return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"error":{"code":"method_not_found","message":"method {{{request.Method}}}"}}"""];
    };

    // MARK: Wire

    [Fact]
    public void HelloMethodsAreOptionalAndDecodedTolerantly()
    {
        var old = Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.1.0","pid":7}""");
        Assert.Null(old.Methods);
        Assert.DoesNotContain("methods", Wire.Encode(old));

        var listed = Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.2.0","pid":7,"methods":["hello","sessions.list"],"later":true}""");
        Assert.Equal(["hello", "sessions.list"], listed.Methods!);
        Assert.Equal(listed, Wire.Decode<LocalHelloResult>(Wire.Encode(listed)));

        // Not a list of strings: read as absent, never a failed handshake.
        Assert.Null(Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.2.0","pid":7,"methods":"all"}""").Methods);
        Assert.Null(Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.2.0","pid":7,"methods":["hello",3]}""").Methods);
        Assert.Null(Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.2.0","pid":7,"methods":null}""").Methods);
        Assert.Empty(Wire.Decode<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.2.0","pid":7,"methods":[]}""").Methods!);
    }

    // MARK: LocalClient

    [Fact]
    public async Task WithAListTheClientAnswersFromItBeforeAnyCall()
    {
        var connections = new Connections(Daemon("0.2.0", """["hello","sessions.fork","sessions.list"]"""));
        var client = MakeClient(connections);
        client.Start();
        await Daemons.Eventually(() => client.State.IsConnected);
        Assert.Equal(["hello", "sessions.fork", "sessions.list"], client.State.Methods!);
        Assert.True(client.Supports(LocalMethod.SessionsFork));
        Assert.False(client.Supports(LocalMethod.SessionsRewind));
        Assert.False(client.Supports(LocalMethod.InboxList));
        Assert.Equal(false, client.State.Lists(LocalMethod.SessionsRewind));
        Assert.Single(connections.Last!.SentLines); // only hello was sent
        client.Stop();
    }

    [Fact]
    public async Task WithoutAListTheClientLearnsFromMethodNotFound()
    {
        var connections = new Connections(Daemon("0.1.0", null));
        var client = MakeClient(connections);
        client.Start();
        await Daemons.Eventually(() => client.State.IsConnected);
        Assert.Null(client.State.Methods);
        Assert.Null(client.State.Lists(LocalMethod.SessionsRewind));
        Assert.True(client.Supports(LocalMethod.SessionsRewind));
        var error = await Assert.ThrowsAsync<LocalClientException>(() => client.RewindSessionAsync(new LocalSessionsRewindParams("s1", 3)));
        Assert.True(error.IsMethodNotFound);
        Assert.False(client.Supports(LocalMethod.SessionsRewind));
        Assert.True(client.Supports(LocalMethod.SessionsFork));
        client.Stop();
    }

    [Fact]
    public async Task ReconnectingToAnotherDaemonResetsTheList()
    {
        ScriptedLocalTransport? first = null;
        var newer = Daemon("0.2.0", """["hello","inbox.list","sessions.list"]""");
        var older = Daemon("0.1.0", null);
        var connections = new Connections((line, transport) => (first ??= transport) == transport ? newer(line, transport) : older(line, transport));
        var client = MakeClient(connections);
        client.Start();
        await Daemons.Eventually(() => client.State.IsConnected);
        Assert.False(client.Supports(LocalMethod.SessionsFork));
        Assert.True(client.Supports(LocalMethod.InboxList));

        // The daemon is replaced by an older one without a list: every method counts as offered again.
        connections.Last!.Disconnect();
        await Daemons.Eventually(() => client.State.IsConnected && client.Daemon?.DaemonVersion == "0.1.0", "did not reconnect");
        Assert.Null(client.State.Methods);
        Assert.True(client.Supports(LocalMethod.SessionsFork));
        await Assert.ThrowsAsync<LocalClientException>(() => client.ListInboxAsync("s1"));
        Assert.False(client.Supports(LocalMethod.InboxList));

        // And what that one lacked is forgotten on the next connection.
        connections.Last!.Disconnect();
        await Daemons.Eventually(() => connections.All.Count >= 3 && client.State.IsConnected, "did not reconnect again");
        Assert.True(client.Supports(LocalMethod.InboxList));
        client.Stop();
    }

    // MARK: ComposerCenter

    [Fact]
    public void TheComposerCenterAnswersFromTheListAndFallsBackWithoutOne()
    {
        var center = new ComposerCenter();
        var changes = 0;
        center.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(ComposerCenter.Unsupported)) changes++; };

        center.NoteConnection(LocalConnectionState.Connected("0.2.0", ["hello", "sessions.fork", "sessions.side"]));
        Assert.True(center.Supports(LocalMethod.SessionsFork));
        Assert.False(center.Supports(LocalMethod.SessionsRewind));
        Assert.Equal(1, changes);

        // Same daemon again: nothing changes.
        center.NoteConnection(LocalConnectionState.Connected("0.2.0", ["hello", "sessions.fork", "sessions.side"]));
        Assert.Equal(1, changes);

        // A listed method that still fails as unknown is believed.
        center.NoteFailure(LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.MethodNotFound, "x")), LocalMethod.SessionsSide);
        Assert.False(center.Supports(LocalMethod.SessionsSide));

        // Same version, another list (a dev build): starts afresh.
        center.NoteConnection(LocalConnectionState.Connected("0.2.0", ["hello", "sessions.rewind", "sessions.side"]));
        Assert.True(center.Supports(LocalMethod.SessionsSide));
        Assert.True(center.Supports(LocalMethod.SessionsRewind));
        Assert.False(center.Supports(LocalMethod.SessionsFork));

        // An older daemon without a list: lazy again.
        center.NoteConnection(LocalConnectionState.Connected("0.1.0"));
        Assert.Null(center.Methods);
        Assert.True(center.Supports(LocalMethod.SessionsFork));
        center.NoteFailure(LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.MethodNotFound, "x")), LocalMethod.SessionsFork);
        Assert.False(center.Supports(LocalMethod.SessionsFork));
        // Each daemon change and each newly unsupported method told the views.
        Assert.Equal(5, changes);
    }

    // MARK: Store over the demo daemon

    private static (LocalAgentStore Store, DemoLocalDaemon Daemon) MakeStore(IUiDispatcher ui, bool supportsInbox = true, bool? listsMethods = null,
        params string[] without)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), null, null, supportsInbox, listsMethods: listsMethods, withoutMethods: without);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        return (store, daemon);
    }

    [Fact]
    public Task TheDemoDaemonListsWhatItAnswers() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        Assert.Equal(DemoLocalDaemon.HandledMethods, store.Connection.Methods!);
        Assert.Equal(DemoLocalDaemon.HandledMethods.Order(StringComparer.Ordinal), DemoLocalDaemon.HandledMethods);
        Assert.True(store.Supports(LocalMethod.SessionsRewind));
        Assert.True(store.InboxSupported);
        // Every listed method reaches a handler (params it rejects are fine); the ones left out answer method_not_found.
        foreach (var method in DemoLocalDaemon.HandledMethods.Where(m => m != LocalMethod.Hello))
            Assert.False(await NotFound(store, method), method);
        foreach (var method in new[] { LocalMethod.ProvidersSave, LocalMethod.ProvidersRemove, LocalMethod.ProvidersTest })
        {
            Assert.DoesNotContain(method, DemoLocalDaemon.HandledMethods);
            Assert.True(await NotFound(store, method), method);
        }
        store.Disconnect();
    });

    [Fact]
    public Task AListMissingOneMethodHidesItWithoutTryingIt() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, without: LocalMethod.SessionsRewind);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        Assert.DoesNotContain(LocalMethod.SessionsRewind, store.Connection.Methods!);
        Assert.False(store.Supports(LocalMethod.SessionsRewind));
        Assert.True(store.Supports(LocalMethod.SessionsFork));
        var center = new ComposerCenter();
        center.NoteConnection(store.Connection);
        Assert.False(center.Supports(LocalMethod.SessionsRewind));
        Assert.True(center.Supports(LocalMethod.SessionsSide));
        Assert.Empty(daemon.ReceivedParams<LocalSessionsRewindParams>(LocalMethod.SessionsRewind));
        store.Disconnect();
    });

    [Fact]
    public Task AListWithoutTheInboxNeverAsksForIt() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, supportsInbox: false, listsMethods: true);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        Assert.False(store.InboxSupported); // known from the first connected frame
        const string id = DemoLocalDaemon.ReleaseSession;
        store.Open(id);
        await StoreTesting.Eventually(() => store.TranscriptItems(id).Count > 0);
        store.Send("Anything", id, LocalDelivery.Queue);
        await StoreTesting.Eventually(() => store.Messages("Anything", id) == 1);
        Assert.Empty(daemon.ReceivedParams<LocalSessionRef>(LocalMethod.InboxList));
        Assert.Empty(store.PendingMessages);
        Assert.Null(store.LastError);
        store.Disconnect();
    });

    [Fact]
    public Task WithoutAListTheStoreFallsBackToMethodNotFound() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, listsMethods: false, without: LocalMethod.SessionsRewind);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        Assert.Null(store.Connection.Methods);
        Assert.True(store.Supports(LocalMethod.SessionsRewind));
        await Assert.ThrowsAsync<LocalClientException>(() => store.RewindSessionAsync(DemoLocalDaemon.ReleaseSession, 1));
        Assert.False(store.Supports(LocalMethod.SessionsRewind));
        store.Disconnect();
    });

    /// <summary>Calls <paramref name="method"/> with no params: whether the daemon answered <c>method_not_found</c>.</summary>
    private static async Task<bool> NotFound(LocalAgentStore store, string method)
    {
        try
        {
            await store.Client.CallAsync<LocalEmpty>(method, null);
            return false;
        }
        catch (Exception error)
        {
            return error.IsMethodNotFound();
        }
    }
}
