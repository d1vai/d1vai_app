using System.Text;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Core.Tests;

/// <summary>Collects the transports a client opened, so tests can drive and inspect each connection.</summary>
internal sealed class Connections(ScriptedLocalTransport.Responder responder)
{
    private readonly object _lock = new();
    private readonly List<ScriptedLocalTransport> _opened = [];

    public Task<ILocalTransport> Open(CancellationToken cancellationToken)
    {
        var transport = new ScriptedLocalTransport(responder);
        lock (_lock) _opened.Add(transport);
        return Task.FromResult<ILocalTransport>(transport);
    }

    public IReadOnlyList<ScriptedLocalTransport> All
    {
        get { lock (_lock) return _opened.ToList(); }
    }

    public ScriptedLocalTransport? Last => All.LastOrDefault();
}

/// <summary>Collects notifications from a client.</summary>
internal sealed class NotificationInbox
{
    private readonly object _lock = new();
    private readonly List<LocalNotification> _received = [];

    public NotificationInbox(LocalClient client) => _ = Task.Run(async () =>
    {
        await foreach (var notification in client.Notifications.ReadAllAsync())
            lock (_lock) _received.Add(notification);
    });

    public IReadOnlyList<LocalNotification> All
    {
        get { lock (_lock) return _received.ToList(); }
    }

    public IReadOnlyList<LocalNotification> WithoutConnection => All.Where(n => n is not LocalNotification.Connection).ToList();
}

internal static class Daemons
{
    public static (long Id, string Method, JsonValue Params)? RequestOf(string line)
    {
        try
        {
            var frame = LocalFrame.Classify(line);
            if (frame.Kind != LocalFrameKind.Request) return null;
            var json = JsonValue.Parse(line);
            return (frame.Id, frame.Method!, json["params"] ?? JsonValue.Object());
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Answers hello with <paramref name="protocolVersion"/> and other methods from <paramref name="results"/> (raw JSON); others get no answer.</summary>
    public static ScriptedLocalTransport.Responder Daemon(int protocolVersion = 1, Dictionary<string, string>? results = null) => (line, _) =>
    {
        if (RequestOf(line) is not { } request) return [];
        if (request.Method == LocalMethod.Hello)
            return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{"protocol":{{{protocolVersion}}},"daemon_version":"0.9.0","pid":77}}"""];
        if (results?.TryGetValue(request.Method, out var result) == true)
            return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{{{result}}}}"""];
        return [];
    };

    /// <summary>Polls <paramref name="condition"/> until it holds or <paramref name="timeout"/> passes.</summary>
    public static async Task Eventually(Func<bool> condition, string message = "condition not met", double timeout = 5)
    {
        var deadline = DateTime.UtcNow.AddSeconds(timeout);
        while (DateTime.UtcNow < deadline)
        {
            if (condition()) return;
            await Task.Delay(10);
        }
        Assert.Fail(message);
    }
}

/// <summary>Port of LocalClientTests.swift.</summary>
public class LocalClientTests
{
    private const string SessionJson = """{"id":"s1","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}""";

    private static LocalClient MakeClient(Connections connections, TimeSpan? timeout = null) =>
        new(connections.Open, clientVersion: "2.0.0", requestTimeout: timeout ?? TimeSpan.FromSeconds(2),
            backoff: new LocalBackoff(TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(40)));

    private static Task Connected(LocalClient client) => Daemons.Eventually(() => client.State.IsConnected, "client did not connect");

    [Fact]
    public async Task HelloHandshake()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections);
        var inbox = new NotificationInbox(client);
        client.Start();
        await Connected(client);
        var hello = Daemons.RequestOf(connections.Last!.SentLines[0])!.Value;
        Assert.Equal("hello", hello.Method);
        Assert.Equal(1, hello.Params["protocol"]?.IntValue);
        Assert.Equal("app", hello.Params["client"]?.StringValue);
        Assert.Equal("2.0.0", hello.Params["client_version"]?.StringValue);
        Assert.Equal("0.9.0", client.Daemon?.DaemonVersion);
        await Daemons.Eventually(() => inbox.All.Contains(new LocalNotification.Connection(LocalConnectionState.Connected("0.9.0"))));
        client.Stop();
    }

    [Fact]
    public async Task ProtocolMismatchStopsReconnecting()
    {
        var connections = new Connections(Daemons.Daemon(protocolVersion: 2));
        var client = MakeClient(connections);
        client.Start();
        await Daemons.Eventually(() => client.State == LocalConnectionState.Incompatible(2), "not marked incompatible");
        await Task.Delay(150);
        Assert.Single(connections.All);
        Assert.True(connections.Last!.Closed);
        client.Stop();
    }

    [Fact]
    public async Task ResponsesAreMatchedById()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections);
        client.Start();
        await Connected(client);
        var sessions = client.ListSessionsAsync();
        var tasks = client.ListTasksAsync();
        await Daemons.Eventually(() => connections.Last!.SentLines.Count == 3);
        var transport = connections.Last!;
        var requests = transport.SentLines.Skip(1).Select(Daemons.RequestOf).Where(r => r is not null).Select(r => r!.Value).ToList();
        var sessionsId = requests.First(r => r.Method == "sessions.list").Id;
        var tasksId = requests.First(r => r.Method == "tasks.list").Id;
        Assert.NotEqual(sessionsId, tasksId);
        // Answered in the opposite order.
        transport.Push($$$"""{"jsonrpc":"2.0","id":{{{tasksId}}},"result":{"tasks":[]}}""");
        transport.Push($$$"""{"jsonrpc":"2.0","id":{{{sessionsId}}},"result":{"sessions":[{{{SessionJson}}}]}}""");
        Assert.Equal(["s1"], (await sessions).Select(s => s.Id));
        Assert.Empty(await tasks);
        Assert.Equal(true, requests.First(r => r.Method == "tasks.list").Params["include_finished"]?.BoolValue);
        client.Stop();
    }

    [Fact]
    public async Task CallsTimeOut()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections, TimeSpan.FromMilliseconds(80));
        client.Start();
        await Connected(client);
        var error = await Assert.ThrowsAsync<LocalClientException>(() => client.ListSessionsAsync());
        Assert.Equal(LocalClientErrorKind.TimedOut, error.Kind);
        Assert.Equal("sessions.list", error.Method);
        client.Stop();
    }

    [Fact]
    public async Task ErrorsAndNotConnected()
    {
        var connections = new Connections((line, transport) =>
        {
            if (Daemons.RequestOf(line) is not { } request) return [];
            if (request.Method == "hello") return Daemons.Daemon()(line, transport);
            return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"error":{"code":"conflict","message":"task already finished"}}"""];
        });
        var client = MakeClient(connections);
        var notConnected = await Assert.ThrowsAsync<LocalClientException>(() => client.StopTaskAsync("k1"));
        Assert.Equal(LocalClientErrorKind.NotConnected, notConnected.Kind);
        client.Start();
        await Connected(client);
        var rpc = await Assert.ThrowsAsync<LocalClientException>(() => client.StopTaskAsync("k1"));
        Assert.Equal(LocalClientErrorKind.Rpc, rpc.Kind);
        Assert.Equal(new LocalRpcError(LocalErrorCode.Conflict, "task already finished"), rpc.Rpc);
        Assert.Equal("task already finished", D1V.Core.Store.LocalAgentStore.Message(rpc));
        client.Stop();
    }

    [Fact]
    public async Task PendingCallsFailOnDisconnect()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections);
        client.Start();
        await Connected(client);
        var pending = client.ListSessionsAsync();
        await Daemons.Eventually(() => connections.Last!.SentLines.Count == 2);
        connections.Last!.Disconnect();
        var error = await Assert.ThrowsAsync<LocalClientException>(() => pending);
        Assert.Equal(LocalClientErrorKind.Disconnected, error.Kind);
        client.Stop();
    }

    [Fact]
    public async Task NotificationsAreDecoded()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections);
        var inbox = new NotificationInbox(client);
        client.Start();
        await Connected(client);
        var transport = connections.Last!;
        transport.Push("""{"jsonrpc":"2.0","method":"event","params":{"session_id":"s1","seq":1,"at":5,"agent_path":["main"],"type":"turn_started","turn_id":"t1"}}""");
        transport.Push("""{"jsonrpc":"2.0","method":"stream.delta","params":{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"text","text":"He"}}""");
        transport.Push($$$"""{"jsonrpc":"2.0","method":"session.changed","params":{{{SessionJson}}}}""");
        transport.Push("""{"jsonrpc":"2.0","method":"task.changed","params":{"id":"k1","kind":"shell","title":"x","origin":{"session_id":"s1","agent_path":["main"]},"state":"running","ports":[],"cpu":0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}}""");
        transport.Push("""{"jsonrpc":"2.0","method":"remote.status","params":{}}""");
        // Malformed known notifications and garbage lines are dropped, not fatal.
        transport.Push("""{"jsonrpc":"2.0","method":"event","params":{"seq":"nope"}}""");
        transport.Push("not json at all");
        await Daemons.Eventually(() => inbox.WithoutConnection.Count == 5);
        var received = inbox.WithoutConnection;
        Assert.Equal(new LocalNotification.Event(new LocalEvent("s1", 1, 5, new LocalEventBody.TurnStarted("t1"))), received[0]);
        Assert.Equal(new LocalNotification.StreamDelta(new LocalStreamDelta("s1", "t1", "He")), received[1]);
        Assert.Equal(4, Assert.IsType<LocalNotification.SessionChanged>(received[2]).Value.Color);
        Assert.Equal("k1", Assert.IsType<LocalNotification.TaskChanged>(received[3]).Value.Id);
        Assert.Equal(new LocalNotification.Unknown("remote.status"), received[4]);
        Assert.True(client.State.IsConnected);
        client.Stop();
    }

    [Fact]
    public async Task ProviderCallsAreAnswered()
    {
        var connections = new Connections(Daemons.Daemon());
        var client = MakeClient(connections);
        client.Start();
        await Connected(client);
        var transport = connections.Last!;

        async Task<JsonValue> Reply(long id)
        {
            JsonValue? found = null;
            await Daemons.Eventually(() =>
            {
                found = transport.SentLines.Select(JsonValue.Parse).FirstOrDefault(j => j["id"]?.IntValue == id && j["method"] is null);
                return found is not null;
            }, $"no reply to {id}");
            return found!;
        }

        // No handler yet: unavailable.
        transport.Push("""{"jsonrpc":"2.0","id":900,"method":"provider.call","params":{"session_id":"s1","tool":"tap","arguments":{"x":1}}}""");
        Assert.Equal("unavailable", (await Reply(900))["error"]?["code"]?.StringValue);

        client.SetProviderHandler((call, _) =>
            Task.FromResult(new LocalProviderResult(true, $"tapped {call.Arguments["x"]?.IntValue ?? -1} in {call.SessionId}")));
        transport.Push("""{"jsonrpc":"2.0","id":901,"method":"provider.call","params":{"session_id":"s1","tool":"tap","arguments":{"x":7}}}""");
        var answered = await Reply(901);
        Assert.Equal("tapped 7 in s1", answered["result"]?["output"]?.StringValue);
        Assert.Null(answered["error"]);

        transport.Push("""{"jsonrpc":"2.0","id":902,"method":"settings.ask","params":{}}""");
        Assert.Equal("method_not_found", (await Reply(902))["error"]?["code"]?.StringValue);
        client.Stop();
    }

    [Fact]
    public async Task ReconnectResubscribesAfterLastSeenEvent()
    {
        var connections = new Connections(Daemons.Daemon(results: new() { ["events.subscribe"] = "null", ["providers.register"] = "null" }));
        var client = MakeClient(connections);
        var inbox = new NotificationInbox(client);
        client.Start();
        await Connected(client);
        await client.SubscribeAsync();
        await client.SubscribeAsync("s1", 2);
        await client.RegisterProviderAsync(new LocalProvidersRegisterParams("simulator", []));
        var first = connections.Last!;
        for (var seq = 3; seq <= 5; seq++)
            first.Push($$$"""{"jsonrpc":"2.0","method":"event","params":{"session_id":"s1","seq":{{{seq}}},"at":1,"agent_path":["main"],"type":"error","message":"x"}}""");
        // Events of sessions without their own subscription do not move any cursor.
        first.Push("""{"jsonrpc":"2.0","method":"event","params":{"session_id":"s2","seq":9,"at":1,"agent_path":["main"],"type":"error","message":"x"}}""");
        await Daemons.Eventually(() => inbox.WithoutConnection.Count == 4);
        Assert.Equal(new Dictionary<string, long> { [""] = 0, ["s1"] = 5 }, client.ActiveSubscriptions);

        first.Disconnect();
        await Daemons.Eventually(() => connections.All.Count == 2 && client.State.IsConnected, "did not reconnect");
        Assert.Contains(inbox.All, n => n is LocalNotification.Connection { State.Kind: LocalConnectionKind.Reconnecting });
        var second = connections.Last!;
        await Daemons.Eventually(() => second.SentLines.Count(l => Daemons.RequestOf(l)?.Method is "events.subscribe" or "providers.register") == 3);
        var requests = second.SentLines.Select(Daemons.RequestOf).Where(r => r is not null).Select(r => r!.Value).ToList();
        Assert.Equal("hello", requests[0].Method);
        var subscribes = requests.Where(r => r.Method == "events.subscribe").ToList();
        Assert.Equal(2, subscribes.Count);
        Assert.Contains(subscribes, s => s.Params["session_id"] is null && s.Params["after_seq"]?.IntValue == 0);
        Assert.Contains(subscribes, s => s.Params["session_id"]?.StringValue == "s1" && s.Params["after_seq"]?.IntValue == 5);
        Assert.Single(requests, r => r.Method == "providers.register");
        client.Stop();
    }

    [Theory]
    [InlineData(SessionJson)]
    [InlineData("{\"session\":" + SessionJson + ",\"live_text\":\"\"}")]
    [InlineData("""{"session_id":"s1"}""")]
    public async Task CreateSessionAcceptsEveryResultShape(string result)
    {
        var connections = new Connections(Daemons.Daemon(results: new() { ["sessions.create"] = result, ["sessions.get"] = "{\"session\":" + SessionJson + "}" }));
        var client = MakeClient(connections);
        client.Start();
        await Connected(client);
        Assert.Equal("s1", (await client.CreateSessionAsync(new LocalSessionsCreateParams { Cwd = "/x" })).Id);
        client.Stop();
    }

    private const string TaskJson = """{"id":"k1","kind":"shell","title":"x","origin":{"session_id":"s1","agent_path":["main"]},"state":"running","ports":[],"cpu":0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}""";

    [Theory]
    [InlineData(TaskJson)]
    [InlineData("{\"task\":" + TaskJson + "}")]
    public async Task TaskGetAcceptsBareOrWrapped(string result)
    {
        var connections = new Connections(Daemons.Daemon(results: new() { ["tasks.get"] = result }));
        var client = MakeClient(connections);
        client.Start();
        await Connected(client);
        Assert.Equal("k1", (await client.GetTaskAsync("k1")).Id);
        client.Stop();
    }

    [Fact]
    public void Backoff()
    {
        var backoff = new LocalBackoff(TimeSpan.FromMilliseconds(250), TimeSpan.FromSeconds(8));
        Assert.Equal(TimeSpan.FromMilliseconds(250), backoff.Delay(1));
        Assert.Equal(TimeSpan.FromMilliseconds(500), backoff.Delay(2));
        Assert.Equal(TimeSpan.FromSeconds(2), backoff.Delay(4));
        Assert.Equal(TimeSpan.FromSeconds(8), backoff.Delay(6));
        Assert.Equal(TimeSpan.FromSeconds(8), backoff.Delay(60));
        Assert.Equal(TimeSpan.FromMilliseconds(250), backoff.Delay(0));
    }
}

/// <summary>Port of LocalTransportTests (the platform-neutral parts) plus the Windows endpoint rule.</summary>
public class LocalTransportTests
{
    [Fact]
    public void FramerHandlesPartialAndMultipleFrames()
    {
        var framer = new LineFramer();
        Assert.Empty(framer.Append("""{"a":1}"""u8));
        Assert.Equal(7, framer.PendingByteCount);
        Assert.Equal(["""{"a":1}""", """{"b":2}"""], framer.Append("\n{\"b\":2}\n{\"c\""u8));
        Assert.Equal(["""{"c":3}"""], framer.Append(":3}\r\n\n\n"u8));
        Assert.Equal(0, framer.PendingByteCount);
    }

    [Fact]
    public void FramerKeepsMultibyteCharactersSplitAcrossReads()
    {
        var framer = new LineFramer();
        var bytes = Encoding.UTF8.GetBytes("{\"t\":\"燕子\"}\n");
        Assert.Empty(framer.Append(bytes.AsSpan(0, 8)));
        Assert.Equal(["{\"t\":\"燕子\"}"], framer.Append(bytes.AsSpan(8)));
    }

    [Fact]
    public void FramerRejectsRunawayFrames()
    {
        var framer = new LineFramer(16);
        var error = Assert.Throws<LocalTransportException>(() => framer.Append(new byte[17].Select(_ => (byte)0x41).ToArray()));
        Assert.Equal(LocalTransportError.FrameTooLarge, error.Error);
        Assert.Equal(0, framer.PendingByteCount);
    }

    [Fact]
    public async Task ScriptedTransport()
    {
        var transport = new ScriptedLocalTransport((line, _) => ["echo:" + line]);
        await transport.SendAsync("ping");
        transport.Push("hello");
        transport.Disconnect();
        var lines = new List<string>();
        await foreach (var line in transport.ReadLinesAsync()) lines.Add(line);
        Assert.Equal(["echo:ping", "hello"], lines);
        Assert.Equal(["ping"], transport.SentLines);
        var error = await Assert.ThrowsAsync<LocalTransportException>(() => transport.SendAsync("late"));
        Assert.Equal(LocalTransportError.Closed, error.Error);
    }

    /// <summary>The live stream transport against an in-memory pipe that answers in odd chunks.</summary>
    [Fact]
    public async Task StreamTransportRoundTrip()
    {
        var (client, server) = DuplexPipe.Create();
        var transport = new StreamTransport(client);
        var serving = Task.Run(async () =>
        {
            var buffer = new byte[4096];
            var received = new List<byte>();
            while (!received.Contains((byte)'\n'))
            {
                var count = await server.ReadAsync(buffer);
                if (count <= 0) break;
                received.AddRange(buffer.AsSpan(0, count).ToArray());
            }
            var reply = Encoding.UTF8.GetBytes("""{"jsonrpc":"2.0","id":1,"result":{"echo":true}}""");
            await server.WriteAsync(reply.AsMemory(0, 10));
            await Task.Delay(20);
            await server.WriteAsync(reply.AsMemory(10));
            await server.WriteAsync("\n"u8.ToArray());
            await Task.Delay(20);
            await server.WriteAsync(Encoding.UTF8.GetBytes("{\"a\":1}\n{\"b\":2}\n").Concat(received).ToArray());
            server.Dispose();
        });
        await transport.SendAsync("""{"jsonrpc":"2.0","id":1,"method":"hello"}""");
        var lines = new List<string>();
        await foreach (var line in transport.ReadLinesAsync()) lines.Add(line);
        await serving;
        Assert.Equal(["""{"jsonrpc":"2.0","id":1,"result":{"echo":true}}""", """{"a":1}""", """{"b":2}""", """{"jsonrpc":"2.0","id":1,"method":"hello"}"""], lines);
        transport.Close();
    }

    // d1v-core/src/paths.rs: windows_key_text_follows_the_documented_rule.
    [Fact]
    public void EndpointKeyFollowsTheDaemonRule()
    {
        Assert.Equal(@"c:\users\ada\appdata\local\ai.d1v\local", DefaultDaemonEndpointResolver.EndpointKeyText(@"C:\Users\Ada\AppData\Local\ai.d1v\local\"));
        Assert.Equal(@"c:\x\z", DefaultDaemonEndpointResolver.EndpointKeyText("C:/X/./y/../Z"));
        Assert.Equal(@"c:\", DefaultDaemonEndpointResolver.EndpointKeyText(@"C:\"));
        Assert.Equal(@"\\.\pipe\d1vd-ba88e30de3d9a8469d0cd331594e44c3",
            DefaultDaemonEndpointResolver.ForRoot(@"C:\Users\Ada\AppData\Local\ai.d1v\local").PipePath);
        Assert.Equal("ba88e30de3d9a8469d0cd331594e44c3", DefaultDaemonEndpointResolver.EndpointKey("c:/users/ada/appdata/local/ai.d1v/local/"));
        Assert.NotEqual(DefaultDaemonEndpointResolver.EndpointKey(@"C:\a"), DefaultDaemonEndpointResolver.EndpointKey(@"C:\b"));
    }

    [Fact]
    public void EndpointResolutionOrder()
    {
        Dictionary<string, string> env = new() { ["LOCALAPPDATA"] = @"C:\Users\Ada\AppData\Local" };
        var files = new Dictionary<string, string>();
        var resolver = new DefaultDaemonEndpointResolver(k => env.GetValueOrDefault(k), p => files.GetValueOrDefault(p.Replace('/', '\\')));
        Assert.Equal("d1vd-ba88e30de3d9a8469d0cd331594e44c3", resolver.Resolve()!.PipeName);
        // A reported endpoint file comes next…
        files[@"C:\Users\Ada\AppData\Local\ai.d1v\local\run\d1vd.endpoint"] = @"\\.\pipe\d1vd-reported" + "\n";
        Assert.Equal("d1vd-reported", resolver.Resolve()!.PipeName);
        // …and the override before everything.
        env["D1V_DAEMON_ENDPOINT"] = "d1vd-dev";
        Assert.Equal(@"\\.\pipe\d1vd-dev", resolver.Resolve()!.PipePath);
        // Only pipes on this machine (a remote pipe would get this user's credentials).
        Assert.Throws<FormatException>(() => DaemonEndpoint.Parse(@"\\srv\pipe\p"));
        Assert.Throws<FormatException>(() => DaemonEndpoint.Parse(@"\\srv\share\p"));
        // D1V_LOCAL_HOME moves the root.
        Assert.Equal(@"D:\d1v", DefaultDaemonEndpointResolver.DefaultRoot(k => k == "D1V_LOCAL_HOME" ? @"D:\d1v" : null));
        Assert.Null(DefaultDaemonEndpointResolver.DefaultRoot(_ => null));
    }

    /// <summary>On Windows: a named pipe server, the real transport, CurrentUserOnly on both ends.</summary>
    [Fact]
    public async Task NamedPipeRoundTripOnWindows()
    {
        if (!OperatingSystem.IsWindows()) return;
        var name = "d1v-core-test-" + Guid.NewGuid().ToString("N")[..8];
        using var server = new System.IO.Pipes.NamedPipeServerStream(name, System.IO.Pipes.PipeDirection.InOut, 1,
            System.IO.Pipes.PipeTransmissionMode.Byte, System.IO.Pipes.PipeOptions.Asynchronous | System.IO.Pipes.PipeOptions.CurrentUserOnly);
        var serving = Task.Run(async () =>
        {
            await server.WaitForConnectionAsync();
            using var reader = new StreamReader(server, leaveOpen: true);
            var line = await reader.ReadLineAsync();
            var reply = Encoding.UTF8.GetBytes(line + "\n");
            await server.WriteAsync(reply);
            await server.FlushAsync();
            server.Disconnect();
        });
        var transport = await NamedPipeTransport.ConnectAsync(new DaemonEndpoint(name), TimeSpan.FromSeconds(5));
        await transport.SendAsync("""{"ping":1}""");
        var lines = new List<string>();
        await foreach (var line in transport.ReadLinesAsync()) lines.Add(line);
        await serving;
        Assert.Equal(["""{"ping":1}"""], lines);
        transport.Close();
    }
}

/// <summary>A pair of connected in-memory streams.</summary>
internal static class DuplexPipe
{
    public static (Stream Client, Stream Server) Create()
    {
        var toServer = new System.IO.Pipelines.Pipe();
        var toClient = new System.IO.Pipelines.Pipe();
        return (new Duplex(toClient.Reader.AsStream(), toServer.Writer.AsStream()), new Duplex(toServer.Reader.AsStream(), toClient.Writer.AsStream()));
    }

    private sealed class Duplex(Stream input, Stream output) : Stream
    {
        public override bool CanRead => true;
        public override bool CanWrite => true;
        public override bool CanSeek => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() => output.Flush();
        public override Task FlushAsync(CancellationToken cancellationToken) => output.FlushAsync(cancellationToken);
        public override int Read(byte[] buffer, int offset, int count) => input.Read(buffer, offset, count);
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => input.ReadAsync(buffer, cancellationToken);
        public override void Write(byte[] buffer, int offset, int count) => output.Write(buffer, offset, count);
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => output.WriteAsync(buffer, cancellationToken);
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();

        protected override void Dispose(bool disposing)
        {
            if (disposing) { output.Dispose(); input.Dispose(); }
            base.Dispose(disposing);
        }
    }
}
