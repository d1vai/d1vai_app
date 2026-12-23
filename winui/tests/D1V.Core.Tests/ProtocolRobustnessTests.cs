using System.Text;
using System.Text.RegularExpressions;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Transport;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>One malformed event never stops a session: it reads as unknown and its seq still counts.</summary>
public class EventDecodingTests
{
    private const string BadTodo = """{"session_id":"s1","seq":2,"at":20,"type":"todo","turn_id":"t1","items":[{"content":1}]}""";

    private static string Good(long seq) =>
        $$"""{"session_id":"s1","seq":{{seq}},"at":{{seq * 10}},"type":"assistant_text","turn_id":"t1","text":"step {{seq}}"}""";

    [Fact]
    public void ALiveEventWithABadBodyStillAdvancesTheSession()
    {
        var notification = LocalClient.DecodeIncoming($$"""{"jsonrpc":"2.0","method":"event","params":{{BadTodo}}}""");
        var e = Assert.IsType<LocalNotification.Event>(notification).Value;
        Assert.Equal(("s1", 2L, 20L), (e.SessionId, e.Seq, e.At));
        var body = Assert.IsType<LocalEventBody.Unknown>(e.Body);
        Assert.Equal("todo", body.Type);
        Assert.True(body.Undecodable);

        // seq 1, then the bad seq 2, then seq 3: nothing waits behind the bad one.
        var transcript = new LocalTranscript("s1");
        transcript.Apply(Wire.Decode<LocalEvent>(Good(1)));
        transcript.Apply(e);
        transcript.Apply(Wire.Decode<LocalEvent>(Good(3)));
        Assert.Equal(3, transcript.LastSeq);
        Assert.False(transcript.HasGap);
        Assert.Contains(transcript.Items, i => i.Kind is LocalTranscriptKind.Assistant { Text: "step 3" });
    }

    [Fact]
    public void ABadBodyInsideAPageKeepsTheRestOfThePage()
    {
        var page = Wire.Decode<LocalEventsListResult>($$"""{"events":[{{Good(1)}},{{BadTodo}},{{Good(3)}}],"has_more":true}""");
        Assert.Equal([1L, 2L, 3L], page.Events.Select(e => e.Seq));
        Assert.IsType<LocalEventBody.AssistantText>(page.Events[0].Body);
        Assert.IsType<LocalEventBody.Unknown>(page.Events[1].Body);
        Assert.True(page.HasMore);

        var transcript = new LocalTranscript("s1");
        transcript.Apply(page.Events);
        Assert.Equal(3, transcript.LastSeq);
    }

    [Fact]
    public void AnEventWithoutAReadableEnvelopeIsLeftOutOfItsPage()
    {
        // No seq: it cannot be placed, so it is skipped (and the page is not failed).
        var page = Wire.Decode<LocalEventsListResult>($$"""{"events":[{{Good(1)}},{"session_id":"s1","at":1,"type":"error","message":"x"},{{Good(2)}}]}""");
        Assert.Equal([1L, 2L], page.Events.Select(e => e.Seq));
        // A live one with no seq is dropped like any malformed notification.
        Assert.Null(LocalClient.DecodeIncoming("""{"jsonrpc":"2.0","method":"event","params":{"session_id":"s1","type":"error","message":"x"}}"""));
    }

    [Fact]
    public void OtherBodiesWithWrongTypesAlsoReadAsUnknown()
    {
        foreach (var body in new[]
        {
            """ "type":"tool_result","turn_id":"t","call_id":"c","status":5,"output":"" """,
            """ "type":"message","source":{"kind":"user"},"text":7 """,
            """ "type":"turn_finished","turn_id":"t","outcome":"completed","usage":{"input_tokens":"many"} """,
            """ "type":"compacted","through_seq":"x","summary":"s" """,
        })
        {
            var e = Wire.Decode<LocalEvent>($$"""{"session_id":"s1","seq":4,"at":1,{{body}}}""");
            Assert.Equal(4, e.Seq);
            Assert.True(Assert.IsType<LocalEventBody.Unknown>(e.Body).Undecodable, body);
        }
    }
}

/// <summary>Protocol fields the client used to drop, and enum words it used to rewrite.</summary>
public class ProtocolFidelityTests
{
    private static string RoundTrip<T>(string json) where T : IWire<T> => Wire.Encode(Wire.Decode<T>(json));

    [Fact]
    public void ApprovalResolvedCarriesTheRejectionNote()
    {
        var e = Wire.Decode<LocalEvent>("""
            {"session_id":"s1","seq":2,"at":5,"type":"approval_resolved","approval_id":"ap_1","decision":"reject","by":{"kind":"user"},"feedback":"Put it in the footer"}
            """);
        var resolved = Assert.IsType<LocalEventBody.ApprovalResolved>(e.Body);
        Assert.Equal("Put it in the footer", resolved.Feedback);
        Assert.Contains("\"feedback\":\"Put it in the footer\"", Wire.Encode(e));
        // Without one: absent, and not written.
        var plain = Assert.IsType<LocalEventBody.ApprovalResolved>(Wire.Decode<LocalEvent>(
            """{"session_id":"s1","seq":2,"at":5,"type":"approval_resolved","approval_id":"ap_1","decision":"allow_once","by":null}""").Body);
        Assert.Null(plain.Feedback);
        Assert.DoesNotContain("feedback", Wire.Encode(new LocalEvent("s1", 2, 5, plain)));

        // The transcript's approval card shows it.
        var transcript = new LocalTranscript("s1");
        transcript.Apply(new LocalEvent("s1", 1, 1, new LocalEventBody.ApprovalRequested("t1", new LocalApproval("ap_1", "c1", "edit", "Edit a file", "a.txt"))));
        transcript.Apply(e);
        var card = Assert.Single(transcript.Items, i => i.Kind is LocalTranscriptKind.Approval).Kind as LocalTranscriptKind.Approval;
        Assert.Equal(LocalDecision.Reject, card!.Entry.Decision);
        Assert.Equal("Put it in the footer", card.Entry.Feedback);
    }

    [Fact]
    public void ProvidersTestSendsBearerAsTheRustTypeDefinesIt()
    {
        // `#[serde(default)] pub bearer: bool`: always present.
        var plain = Wire.Encode(new LocalProvidersTestParams("https://api.example.com", ApiKey: "sk-x"));
        Assert.Contains("\"bearer\":false", plain);
        Assert.Contains("\"bearer\":true", Wire.Encode(new LocalProvidersTestParams("https://api.example.com", LocalProviderProtocolChoice.Anthropic, Bearer: true)));
        Assert.True(Wire.Decode<LocalProvidersTestParams>("""{"base_url":"u","protocol":"anthropic","bearer":true}""").Bearer);
        Assert.False(Wire.Decode<LocalProvidersTestParams>("""{"base_url":"u"}""").Bearer);
        Assert.DoesNotContain("sk-x", new LocalProvidersTestParams("u", ApiKey: "sk-x", Bearer: true).ToString());
    }

    [Fact]
    public void UnknownEnumWordsRoundTripUnchanged()
    {
        var session = RoundTrip<LocalSessionInfo>("""
            {"id":"s","title":"T","cwd":"/x","state":"hibernating","preset":"yolo","engine":"gemini_cli","model":"m","color":1,
             "last_seq":0,"created_at":1,"updated_at":2,"title_source":"imported","effort":"max"}
            """);
        foreach (var word in new[] { "\"state\":\"hibernating\"", "\"preset\":\"yolo\"", "\"engine\":\"gemini_cli\"", "\"title_source\":\"imported\"", "\"effort\":\"max\"" })
            Assert.Contains(word, session);
        Assert.DoesNotContain("\"unknown\"", session);
        var decoded = Wire.Decode<LocalSessionInfo>(session);
        Assert.Equal(LocalSessionState.Unknown, decoded.State); // still reads as unknown for the UI
        Assert.Equal(LocalEffort.Unknown, decoded.Effort);
        // A value set in the app replaces the kept word.
        Assert.Contains("\"state\":\"idle\"", Wire.Encode(decoded with { State = LocalSessionState.Idle }));

        var task = RoundTrip<LocalTaskInfo>("""
            {"id":"k","kind":"gpu_job","title":"t","origin":{"session_id":"s"},"state":"paused","wake":{"kind":"origin"},"lifetime":"forever","created_at":0}
            """);
        Assert.Contains("\"kind\":\"gpu_job\"", task);
        Assert.Contains("\"state\":\"paused\"", task);
        Assert.Contains("\"lifetime\":\"forever\"", task);

        var events = new[]
        {
            ("""{"session_id":"s","seq":1,"at":1,"type":"tool_result","turn_id":"t","call_id":"c","status":"skipped","output":""}""", "\"status\":\"skipped\""),
            ("""{"session_id":"s","seq":1,"at":1,"type":"approval_resolved","approval_id":"a","decision":"defer","by":null}""", "\"decision\":\"defer\""),
            ("""{"session_id":"s","seq":1,"at":1,"type":"turn_finished","turn_id":"t","outcome":"paused","usage":{}}""", "\"outcome\":\"paused\""),
            ("""{"session_id":"s","seq":1,"at":1,"type":"todo","turn_id":"t","items":[{"content":"x","status":"blocked"}]}""", "\"status\":\"blocked\""),
            ("""{"session_id":"s","seq":1,"at":1,"type":"message","source":{"kind":"user"},"text":"x","attachments":[{"path":"/a.mp4","name":"a.mp4","kind":"video"}],"mentions":[{"kind":"session","session_id":"s2","state":"hibernating"}]}""",
                "\"kind\":\"video\""),
        };
        foreach (var (json, word) in events)
        {
            var written = RoundTrip<LocalEvent>(json);
            Assert.Contains(word, written);
            Assert.DoesNotContain("\"unknown\"", written);
        }
        Assert.Contains("\"state\":\"hibernating\"", RoundTrip<LocalEvent>(events[^1].Item1));

        Assert.Contains("\"channel\":\"audio\"", RoundTrip<LocalStreamDelta>("""{"session_id":"s","turn_id":"t","channel":"audio","text":"x"}"""));
        Assert.Contains("\"delivery\":\"later\"", RoundTrip<LocalInboxEntry>("""{"id":"i","text":"x","delivery":"later","created_at":1}"""));
        Assert.Contains("\"kind\":\"symlink\"", RoundTrip<LocalFileHit>("""{"path":"a","kind":"symlink"}"""));
        Assert.Contains("\"source\":\"plugin\"", RoundTrip<LocalCustomCommand>("""{"name":"n","source":"plugin"}"""));
        Assert.Contains("\"code\":\"rate_limited\"", RoundTrip<LocalRpcError>("""{"code":"rate_limited","message":"slow down"}"""));
        var provider = RoundTrip<LocalModelProvider>("""{"id":"p","name":"P","kind":"plugin","protocol":"gemini","models":[],"requested_protocol":"gemini"}""");
        Assert.Contains("\"kind\":\"plugin\"", provider);
        Assert.Contains("\"protocol\":\"gemini\"", provider);
        Assert.Contains("\"requested_protocol\":\"gemini\"", provider);
        Assert.Contains("\"protocol\":\"gemini\"", RoundTrip<LocalProvidersTestResult>("""{"ok":true,"protocol":"gemini"}"""));

        // A pending message given back to the composer is sent again with its attachment's own kind.
        var entry = Wire.Decode<LocalInboxEntry>("""{"id":"i","text":"x","created_at":1,"attachments":[{"path":"/a.mp4","name":"a.mp4","kind":"video"}]}""");
        var resend = new LocalSessionsSendParams("s", entry.Text, attachments: entry.Attachments);
        Assert.Contains("\"kind\":\"video\"", Wire.Encode(resend));
    }

    [Fact]
    public void KnownWordsKeepNoExtraState()
    {
        var session = Wire.Decode<LocalSessionInfo>("""
            {"id":"s","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":1,"last_seq":0,"created_at":1,"updated_at":2}
            """);
        Assert.Null(session.UnknownEnumNames);
        Assert.Null(Wire.Decode<LocalEvent>("""{"session_id":"s","seq":1,"at":1,"type":"tool_result","turn_id":"t","call_id":"c","status":"ok","output":""}""").Body.UnknownEnumNames);
        // Two reads of one unknown word are equal records.
        const string json = """{"code":"rate_limited","message":"m"}""";
        Assert.Equal(Wire.Decode<LocalRpcError>(json), Wire.Decode<LocalRpcError>(json));
    }
}

/// <summary>Calls made before the connection's hello is answered wait for it instead of failing.</summary>
public class HelloGateTests
{
    [Fact]
    public async Task ACallMadeBeforeHelloIsAnsweredWaitsForIt()
    {
        var helloAnswered = 0;
        long helloId = -1;
        ScriptedLocalTransport? connection = null;
        var responder = new ScriptedLocalTransport.Responder((line, transport) =>
        {
            connection = transport;
            if (Daemons.RequestOf(line) is not { } request) return [];
            if (request.Method == LocalMethod.Hello)
            {
                Interlocked.Exchange(ref helloId, request.Id);
                return []; // answered by the test, later
            }
            // Like d1vd: anything before hello is refused.
            if (Volatile.Read(ref helloAnswered) == 0)
                return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"error":{"code":"version_mismatch","message":"hello first"}}"""];
            return request.Method == LocalMethod.SessionsList
                ? [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{"sessions":[]}}"""]
                : [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{}}"""];
        });
        var connections = new Connections(responder);
        var client = new LocalClient(connections.Open, requestTimeout: TimeSpan.FromSeconds(5),
            backoff: new LocalBackoff(TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(40)));
        client.Start();
        await Daemons.Eventually(() => Interlocked.Read(ref helloId) >= 0, "hello not sent");
        Assert.False(client.State.IsConnected);

        // Connected, handshake pending: the call is not sent yet.
        var call = client.ListSessionsAsync();
        Assert.DoesNotContain(connections.Last!.SentLines, l => l.Contains("sessions.list"));
        Assert.False(call.IsCompleted);

        Volatile.Write(ref helloAnswered, 1);
        connection!.Push($$$"""{"jsonrpc":"2.0","id":{{{Interlocked.Read(ref helloId)}}},"result":{"protocol":1,"daemon_version":"0.9.0","pid":7}}""");
        Assert.Empty(await call.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Single(connections.All); // no reconnect: nothing was refused
        client.Stop();
    }

    [Fact]
    public async Task ACallWaitingForHelloFailsWhenTheConnectionEnds()
    {
        var connections = new Connections((_, _) => []); // never answers hello
        var client = new LocalClient(connections.Open, requestTimeout: TimeSpan.FromSeconds(5),
            backoff: new LocalBackoff(TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(10)));
        client.Start();
        await Daemons.Eventually(() => connections.Last?.SentLines.Count > 0, "hello not sent");
        var call = client.ListSessionsAsync();
        connections.Last!.Disconnect();
        var error = await Assert.ThrowsAsync<LocalClientException>(() => call.WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Contains(error.Kind, new[] { LocalClientErrorKind.Disconnected, LocalClientErrorKind.NotConnected });
        client.Stop();
    }

    [Fact]
    public async Task AWaitingCallKeepsItsOwnTimeout()
    {
        var connections = new Connections((_, _) => []);
        var client = new LocalClient(connections.Open, requestTimeout: TimeSpan.FromMilliseconds(200),
            backoff: new LocalBackoff(TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(10)));
        client.Start();
        await Daemons.Eventually(() => connections.Last?.SentLines.Count > 0, "hello not sent");
        var error = await Assert.ThrowsAsync<LocalClientException>(() => client.ListSessionsAsync().WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal(LocalClientErrorKind.TimedOut, error.Kind);
        client.Stop();
    }
}

/// <summary>Frames over the transport's limit, and a framer that stays linear for large frames.</summary>
public class OversizedFrameTests
{
    [Fact]
    public void TheFramerScansEachByteOnceForAFrameInManyChunks()
    {
        var framer = new LineFramer();
        const int size = 4 * 1024 * 1024, chunk = 4096;
        var frame = Encoding.UTF8.GetBytes("{\"t\":\"" + new string('x', size) + "\"}\r\n{\"b\":2}\n");
        var lines = new List<string>();
        for (var i = 0; i < frame.Length; i += chunk) lines.AddRange(framer.Append(frame.AsSpan(i, Math.Min(chunk, frame.Length - i))));
        Assert.Equal(2, lines.Count);
        Assert.Equal(size + 8, lines[0].Length);
        Assert.Equal("{\"b\":2}", lines[1]);
        // Linear: every byte searched once (the old framer searched ~size²/(2·chunk) ≈ 2 GB here).
        Assert.True(framer.BytesScanned <= frame.Length, $"scanned {framer.BytesScanned} bytes of {frame.Length}");
        Assert.Equal(0, framer.PendingByteCount);
    }

    [Fact]
    public void TheFramerStillFindsNewlinesAfterAPartialFrame()
    {
        var framer = new LineFramer();
        Assert.Empty(framer.Append("abc"u8));
        Assert.Empty(framer.Append("def"u8));
        Assert.Equal(["abcdefg", "h"], framer.Append("g\nh\ni"u8));
        Assert.Equal(["ij"], framer.Append("j\n"u8));
        Assert.Equal(13, framer.BytesScanned); // each of the 13 bytes once
    }

    [Fact]
    public async Task AnOversizedFrameFailsTheWaitingCallsWithFrameTooLarge()
    {
        var connections = new Connections((line, transport) =>
        {
            if (Daemons.RequestOf(line) is not { } request) return [];
            if (request.Method == LocalMethod.Hello)
                return [$$$"""{"jsonrpc":"2.0","id":{{{request.Id}}},"result":{"protocol":1,"daemon_version":"0.9.0","pid":7}}"""];
            transport.Disconnect(new LocalTransportException(LocalTransportError.FrameTooLarge, "a frame is larger than the limit"));
            return [];
        });
        var client = new LocalClient(connections.Open, requestTimeout: TimeSpan.FromSeconds(5),
            backoff: new LocalBackoff(TimeSpan.FromMilliseconds(10), TimeSpan.FromMilliseconds(40)));
        client.Start();
        await Daemons.Eventually(() => client.State.IsConnected, "not connected");
        var error = await Assert.ThrowsAsync<LocalClientException>(() =>
            client.ListEventsAsync(new LocalEventsListParams("s1", 0)).WaitAsync(TimeSpan.FromSeconds(5)));
        Assert.Equal(LocalClientErrorKind.FrameTooLarge, error.Kind);
        client.Stop();
    }

    /// <summary>A daemon whose events.list pages are over the frame limit above <paramref name="largestLimit"/> events.</summary>
    private sealed class PagingDaemon(int largestLimit, int events)
    {
        private readonly object _lock = new();
        public List<int> Limits { get; } = [];

        public int[] LimitsAsked { get { lock (_lock) return Limits.ToArray(); } }

        public ScriptedLocalTransport Connect() => new((line, transport) =>
        {
            if (Daemons.RequestOf(line) is not { } request) return [];
            string Result(string json) => $$"""{"jsonrpc":"2.0","id":{{request.Id}},"result":{{json}}}""";
            switch (request.Method)
            {
                case LocalMethod.Hello: return [Result("""{"protocol":1,"daemon_version":"0.9.0","pid":7}""")];
                case LocalMethod.SessionsList: return [Result("""{"sessions":[]}""")];
                case LocalMethod.TasksList: return [Result("""{"tasks":[]}""")];
                case LocalMethod.SessionsGet:
                    return [Result("""{"session":{"id":"s1","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":1,"last_seq":0,"created_at":1,"updated_at":2},"live_text":""}""")];
                case LocalMethod.InboxList: return [Result("""{"items":[]}""")];
                // Opening a session reads its latest turns first: nothing here, the tests are about backfills.
                case LocalMethod.EventsList when request.Params["before_seq"] is { IsNull: false }:
                    return [Result("""{"events":[],"has_more":false}""")];
                case LocalMethod.EventsList:
                {
                    var after = (long)(request.Params["after_seq"]?.IntValue ?? 0);
                    var limit = (int)(request.Params["limit"]?.IntValue ?? 0);
                    lock (_lock) Limits.Add(limit);
                    if (limit > largestLimit)
                    {
                        transport.Disconnect(new LocalTransportException(LocalTransportError.FrameTooLarge, "a frame is larger than the limit"));
                        return [];
                    }
                    var page = Enumerable.Range((int)after + 1, Math.Max(0, Math.Min(limit, events - (int)after)))
                        .Select(seq => $$"""{"session_id":"s1","seq":{{seq}},"at":{{seq}},"type":"assistant_text","turn_id":"t","text":"e{{seq}}"}""");
                    return [Result($$"""{"events":[{{string.Join(",", page)}}],"has_more":{{(after + limit < events ? "true" : "false")}}}""")];
                }
                default: return [Result("{}")];
            }
        });
    }

    private static LocalAgentStoreTiming Fast => new() { BackfillDelay = TimeSpan.FromMilliseconds(5), FlushInterval = TimeSpan.FromMilliseconds(1) };

    [Fact]
    public Task ABackfillPageOverTheLimitIsAskedForAgainInSmallerPages() => StoreTesting.OnUi(async ui =>
    {
        var daemon = new PagingDaemon(largestLimit: 40, events: 100);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui, Fast);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not connected");
        store.Open("s1");
        // seq 101 arrives live: 1…100 are missing.
        store.Apply(new LocalNotification.Event(new LocalEvent("s1", 101, 101, new LocalEventBody.AssistantText("t", "e101"))));
        await StoreTesting.Eventually(() => store.TranscriptFor("s1").LastSeq == 101, "gap not filled", timeout: 15);
        // 500 → 250 → 125 → 62 → 31: halves until a page fits, then keeps that size.
        Assert.Equal([500, 250, 125, 62, 31, 31, 31, 31], daemon.LimitsAsked);
        Assert.Equal(31, store.BackfillLimit("s1"));
        Assert.Null(store.LastError);
        store.Disconnect();
    });

    [Fact]
    public Task ASingleEventOverTheLimitStopsTheBackfillInsteadOfLooping() => StoreTesting.OnUi(async ui =>
    {
        var daemon = new PagingDaemon(largestLimit: 0, events: 10);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui, Fast);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not connected");
        store.Open("s1");
        store.Apply(new LocalNotification.Event(new LocalEvent("s1", 11, 11, new LocalEventBody.AssistantText("t", "e11"))));
        await StoreTesting.Eventually(() => store.LastError is not null, "did not give up", timeout: 15);
        using (L.Use("en")) Assert.Equal("An event of this session is too large to load.", store.LastError);
        Assert.Equal([500, 250, 125, 62, 31, 15, 7, 3, 1], daemon.LimitsAsked);
        // Another gap at the same place does not ask again.
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not reconnected");
        store.Apply(new LocalNotification.Event(new LocalEvent("s1", 12, 12, new LocalEventBody.AssistantText("t", "e12"))));
        store.FlushPending();
        Assert.Equal(9, daemon.LimitsAsked.Length);
        Assert.Equal(0, store.TranscriptFor("s1").LastSeq);
        store.Disconnect();
    });
}

/// <summary>Windows folders compare without regard to case or separator; Unix ones exactly.</summary>
public class FolderKeyTests
{
    [Theory]
    [InlineData(@"C:\Proj", "c:/proj\\", true)]
    [InlineData(@"C:\Proj", @"C:\PROJ\", true)]
    [InlineData(@"C:\", "c:/", true)]
    [InlineData(@"\\server\share\x", "//SERVER/share/X", false)] // "//…" alone is a Unix path
    [InlineData(@"\\server\share\x", @"\\SERVER\share\X\", true)]
    [InlineData("/Users/a/Proj", "/Users/a/proj", false)]
    [InlineData("/Users/a/proj/", "/Users/a/proj", true)]
    [InlineData(@"C:\a", @"C:\b", false)]
    public void FolderKeys(string a, string b, bool same)
    {
        Assert.Equal(same, WorkbenchPaths.FolderComparer.Equals(a, b));
        if (same) Assert.Equal(WorkbenchPaths.FolderComparer.GetHashCode(a), WorkbenchPaths.FolderComparer.GetHashCode(b));
    }

    private static LocalSessionInfo Session(string id, string cwd, long updated) => new()
    {
        Id = id, Title = id, Cwd = cwd, State = LocalSessionState.Idle, Model = "m", CreatedAt = 1, UpdatedAt = updated,
    };

    [Fact]
    public void SpellingsOfOneWindowsFolderMakeOneSidebarGroup()
    {
        var groups = SessionSidebarModel.Groups([
            Session("a", @"C:\Code\Shop", 3), Session("b", "c:/code/shop\\", 2), Session("c", @"C:\Code\Docs", 1),
            Session("d", "/home/x/Shop", 5), Session("e", "/home/x/shop", 4),
        ]);
        Assert.Equal(4, groups.Count);
        var shop = Assert.Single(groups, g => WorkbenchPaths.FolderComparer.Equals(g.Folder, @"C:\Code\Shop"));
        Assert.Equal(["a", "b"], shop.Nodes.Select(n => n.Id).Order());
        // Unix paths keep their case.
        Assert.Contains(groups, g => g.Folder == "/home/x/Shop");
        Assert.Contains(groups, g => g.Folder == "/home/x/shop");
    }

    [Fact]
    public void CollapseStateAndRecentsIgnoreTheSpelling()
    {
        var state = new SidebarCollapseState().SetFolderExpanded(@"C:\Code\Shop", false);
        Assert.False(state.IsExpandedFolder("c:/code/shop/"));
        Assert.True(state.SetFolderExpanded("C:/CODE/SHOP", true).IsExpandedFolder(@"C:\Code\Shop"));
        Assert.Single(state.Pruned([@"c:\code\shop"], []).CollapsedFolders);
        Assert.True(new SidebarCollapseState().SetFolderExpanded("/a/B", false).IsExpandedFolder("/a/b"));

        var recents = NewSessionFolders.Recents([@"C:\Code\Shop", "c:/code/shop/", "/a/B", "/a/b"], [Session("s", @"C:\CODE\SHOP", 1)], _ => true);
        Assert.Equal([@"C:\Code\Shop", "/a/B", "/a/b"], recents);
    }
}

/// <summary>The string tables: every <c>L.T("…")</c> key has Chinese, and no Mac wording is left.</summary>
public class StringTableTests
{
    // The sources are found through the folder the build embedded (SourceTree), so these run with
    // the build output anywhere; without the sources on the machine they are skipped, saying so.

    private static readonly Regex Literal = new("""\bL\.T\(\s*"((?:[^"\\]|\\.)*)"(?!\s*\+)""", RegexOptions.Compiled);

    /// <summary>Every <c>L.T("…")</c> key in the app's sources (C# escapes undone), with the file it is in.</summary>
    private static List<(string Key, string File)> Keys()
    {
        var keys = new List<(string, string)>();
        foreach (var file in D1V.Tests.Shared.SourceTree.CSharpFiles("src"))
            foreach (Match m in Literal.Matches(File.ReadAllText(file)))
                keys.Add((Regex.Unescape(m.Groups[1].Value), Path.GetFileName(file)));
        return keys;
    }

    [D1V.Tests.Shared.SourceFact]
    public void EveryLiteralKeyHasAChineseEntry()
    {
        var keys = Keys();
        Assert.True(keys.Count > 200, $"only {keys.Count} L.T keys found");
        var missing = keys.Where(k => !L.Has(L.SimplifiedChinese, k.Key)).Select(k => $"\"{k.Key}\" ({k.File})").Distinct().ToList();
        Assert.True(missing.Count == 0, "no zh-Hans entry for: " + string.Join(", ", missing));
    }

    private static readonly Regex MacWording = new(@"\bMac\b|macOS|\bFinder\b|⌘|⌥|访达|Mac 上|这台 Mac", RegexOptions.Compiled);

    [D1V.Tests.Shared.SourceFact]
    public void NoMacWordingInTheStrings()
    {
        var found = new List<string>();
        foreach (var (key, value) in L.Table(L.SimplifiedChinese))
            if (MacWording.IsMatch(key) || MacWording.IsMatch(value)) found.Add($"\"{key}\" → \"{value}\"");
        foreach (var (key, file) in Keys())
            if (MacWording.IsMatch(key)) found.Add($"\"{key}\" ({file})");
        Assert.True(found.Count == 0, "Mac wording left: " + string.Join(", ", found.Distinct()));
        // The guard itself catches the tokens.
        Assert.True(MacWording.IsMatch("on this Mac") && MacWording.IsMatch("⌘N") && MacWording.IsMatch("Show in Finder"));
    }
}
