using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>
/// Port of LocalProtocolTests.swift. Fixtures written from the serde definitions in
/// d1v-cli/d1v-proto/src/*.rs: each must decode, and encode back to the same JSON object.
/// </summary>
public class LocalProtocolTests
{
    /// <summary>Decodes, re-encodes and compares the JSON objects (key order and number spelling aside), then decodes again.</summary>
    private static TValue RoundTrip<TValue>(string json) where TValue : IWire<TValue>
    {
        var value = Wire.Decode<TValue>(json);
        var encoded = Wire.Encode(value);
        Assert.Equal(JsonValue.Parse(json), JsonValue.Parse(encoded));
        Assert.Equal(value, Wire.Decode<TValue>(encoded));
        return value;
    }

    private static ValueList<TValue> RoundTripList<TValue>(string json) where TValue : IWire<TValue>
    {
        var value = Wire.DecodeList<TValue>(json);
        Assert.Equal(JsonValue.Parse(json), JsonValue.Parse(Wire.EncodeList(value)));
        return value;
    }

    private static void Encodes<TValue>(TValue value, string json) where TValue : IWire<TValue> =>
        Assert.Equal(JsonValue.Parse(json), JsonValue.Parse(Wire.Encode(value)));

    private static TEnum DecodeEnum<TEnum>(string name) where TEnum : struct, Enum => EnumMap<TEnum>.Instance.Parse(name);

    private static string Event(string body, int seq = 1, string agent = """["main"]""") =>
        $$"""{"session_id":"s1","seq":{{seq}},"at":1765000000123,"agent_path":{{agent}},{{body}}}""";

    // MARK: session.rs

    [Fact]
    public void SessionInfoRoundTrips()
    {
        var full = RoundTrip<LocalSessionInfo>("""
            {"id":"s1","title":"Checkout","cwd":"/Users/a/shop","parent_id":"s0","state":"waiting","preset":"accept_edits",
             "engine":"claude_code","provider":"openrouter","model":"m-1","color":11,"last_seq":42,
             "created_at":1765000000000,"updated_at":1765000000500,"emoji":"🛒","title_source":"user",
             "project_root":"/Users/a/shop","branch":"feature/apple-pay","effort":"high","worktree":true,"plan":true}
            """);
        Assert.True(full.Plan);
        Assert.Equal(LocalEffort.High, full.Effort);
        Assert.True(full.Worktree);
        Assert.Equal("s0", full.ParentId);
        Assert.Equal("🛒", full.Emoji);
        Assert.Equal(LocalTitleSource.User, full.TitleSource);
        Assert.Equal("/Users/a/shop", full.ProjectRoot);
        Assert.Equal("feature/apple-pay", full.Branch);
        Assert.Equal(LocalSessionState.Waiting, full.State);
        Assert.Equal(LocalPermissionPreset.AcceptEdits, full.Preset);
        Assert.Equal(LocalEngine.ClaudeCode, full.Engine);
        Assert.Equal(11, full.Color);
        Assert.Equal(42, full.LastSeq);

        var minimal = RoundTrip<LocalSessionInfo>("""
            {"id":"s2","title":"","cwd":"/","state":"idle","preset":"read_only","engine":"native","model":"m","color":0,
             "last_seq":0,"created_at":1,"updated_at":2,"title_source":"placeholder","worktree":false}
            """);
        Assert.Null(minimal.ParentId);
        Assert.Null(minimal.Provider);
        Assert.Null(minimal.Emoji);
        Assert.Null(minimal.ProjectRoot);
        Assert.Null(minimal.Branch);
        Assert.Equal("/", minimal.Folder);
    }

    [Fact]
    public void SessionInfoFromAnOlderDaemonUsesDefaults()
    {
        var old = Wire.Decode<LocalSessionInfo>("""
            {"id":"s3","title":"Old","cwd":"/w/app/sub","state":"idle","preset":"ask","engine":"native","model":"m","color":2,
             "last_seq":3,"created_at":1,"updated_at":2}
            """);
        Assert.Null(old.Emoji);
        Assert.Equal(LocalTitleSource.Placeholder, old.TitleSource);
        Assert.Null(old.ProjectRoot);
        Assert.Null(old.Branch);
        Assert.Equal("/w/app/sub", old.Folder);
        var newer = Wire.Decode<LocalSessionInfo>("""
            {"id":"s4","title":"New","cwd":"/w","state":"idle","preset":"ask","engine":"native","model":"m","color":2,
             "last_seq":3,"created_at":1,"updated_at":2,"emoji":null,"title_source":"imported","project_root":null,"branch":null}
            """);
        Assert.Equal(LocalTitleSource.Unknown, newer.TitleSource);
        Assert.Null(newer.Emoji);
        foreach (var source in new[] { "placeholder", "auto", "user" }) Assert.NotEqual(LocalTitleSource.Unknown, DecodeEnum<LocalTitleSource>(source));
    }

    [Fact]
    public void EverySessionEnumValue()
    {
        foreach (var state in new[] { "idle", "running", "waiting", "interrupted", "archived" }) Assert.NotEqual(LocalSessionState.Unknown, DecodeEnum<LocalSessionState>(state));
        foreach (var preset in new[] { "read_only", "ask", "accept_edits", "full_access" }) Assert.NotEqual(LocalPermissionPreset.Unknown, DecodeEnum<LocalPermissionPreset>(preset));
        foreach (var engine in new[] { "native", "codex", "claude_code" }) Assert.NotEqual(LocalEngine.Unknown, DecodeEnum<LocalEngine>(engine));
        Assert.Equal([LocalDelivery.Steer, LocalDelivery.Queue], new[] { "steer", "queue" }.Select(DecodeEnum<LocalDelivery>));
        Assert.Equal([LocalSessionContext.Fork, LocalSessionContext.Fresh], new[] { "fork", "fresh" }.Select(DecodeEnum<LocalSessionContext>));
        Assert.Equal([LocalIsolation.Worktree, LocalIsolation.Shared], new[] { "worktree", "shared" }.Select(DecodeEnum<LocalIsolation>));
        Assert.Equal("steer", EnumMap<LocalDelivery>.Instance.Name(LocalDelivery.Steer));
    }

    [Fact]
    public void MessageSourceVariants()
    {
        Assert.Equal(LocalMessageSource.User, RoundTrip<LocalMessageSource>("""{"kind":"user"}"""));
        Assert.Equal(LocalMessageSource.RemoteUser, RoundTrip<LocalMessageSource>("""{"kind":"remote_user"}"""));
        Assert.Equal(LocalMessageSource.Session("s9"), RoundTrip<LocalMessageSource>("""{"kind":"session","session_id":"s9"}"""));
        Assert.Equal(LocalMessageSource.Session("s9", "Fix login"), RoundTrip<LocalMessageSource>("""{"kind":"session","session_id":"s9","title":"Fix login"}"""));
        Assert.False(LocalMessageSource.Session("s", "Lead").CanAuthorize);
        Assert.Equal(LocalMessageSource.System, RoundTrip<LocalMessageSource>("""{"kind":"system"}"""));
        Assert.Equal(LocalMessageSource.Unknown("webhook"), Wire.Decode<LocalMessageSource>("""{"kind":"webhook","url":"x"}"""));
        Assert.True(LocalMessageSource.User.CanAuthorize);
        Assert.True(LocalMessageSource.RemoteUser.CanAuthorize);
        Assert.False(LocalMessageSource.Session("s").CanAuthorize);
        Assert.False(LocalMessageSource.System.CanAuthorize);
    }

    [Fact]
    public void GrantRoundTrips()
    {
        Assert.Equal("src/**", RoundTrip<LocalGrant>("""{"id":"g1","session_id":"s1","cwd":"/x","tool":"edit_file","pattern":"src/**","created_at":5}""").Pattern);
        Assert.Null(RoundTrip<LocalGrant>("""{"id":"g2","cwd":"/x","tool":"run","pattern":"pnpm *","created_at":6}""").SessionId);
    }

    // MARK: task.rs

    [Fact]
    public void TaskInfoRoundTrips()
    {
        var task = RoundTrip<LocalTaskInfo>("""
            {"id":"t1","kind":"dev_server","title":"pnpm dev","origin":{"session_id":"s1","turn_id":"u1","agent_path":["main","explore#2"]},
             "command":"pnpm dev","cwd":"/x","state":"running","exit_code":0,"pid":4242,"ports":[3000,24678],"cpu":12.5,"rss":314572800,
             "wake":{"kind":"session","session_id":"s2"},"lifetime":"pinned","created_at":1,"started_at":2,"ended_at":3}
            """);
        Assert.Equal(LocalTaskKind.DevServer, task.Kind);
        Assert.Equal(["main", "explore#2"], task.Origin.AgentPath);
        Assert.Equal([3000, 24678], task.Ports);
        Assert.Equal(12.5, task.Cpu);
        Assert.Equal(314_572_800, task.Rss);
        Assert.Equal(LocalWake.Session("s2"), task.Wake);
        Assert.Equal(LocalLifetime.Pinned, task.Lifetime);

        // Optional fields are skipped when absent; ports, cpu and rss are always written.
        var minimal = RoundTrip<LocalTaskInfo>("""
            {"id":"t2","kind":"subagent","title":"explore#2","origin":{"session_id":"s1","agent_path":["main"]},"state":"queued",
             "ports":[],"cpu":0.0,"rss":0,"wake":{"kind":"origin"},"lifetime":"turn","created_at":1}
            """);
        Assert.Null(minimal.Command);
        Assert.Null(minimal.Origin.TurnId);
        Assert.Null(minimal.StartedAt);

        var sparse = Wire.Decode<LocalTaskInfo>("""
            {"id":"t3","kind":"cloud","title":"deploy","origin":{"session_id":"s1","agent_path":["main"]},"state":"waiting",
             "wake":{"kind":"none"},"lifetime":"session","created_at":1}
            """);
        Assert.Empty(sparse.Ports);
        Assert.Equal(0, sparse.Rss);
        Assert.Equal(LocalWake.None, sparse.Wake);
    }

    [Fact]
    public void TaskEnums()
    {
        string[] kinds = ["shell", "dev_server", "subagent", "session", "monitor", "schedule", "build", "simulator", "mcp", "cloud"];
        var decodedKinds = kinds.Select(DecodeEnum<LocalTaskKind>).ToList();
        Assert.DoesNotContain(LocalTaskKind.Unknown, decodedKinds);
        Assert.Equal(kinds, decodedKinds.Select(k => EnumMap<LocalTaskKind>.Instance.Name(k)));

        var states = new[] { "queued", "running", "waiting", "succeeded", "failed", "stopped", "lost" }.Select(DecodeEnum<LocalTaskState>).ToList();
        Assert.Equal([LocalTaskState.Succeeded, LocalTaskState.Failed, LocalTaskState.Stopped, LocalTaskState.Lost], states.Where(s => s.IsTerminal()));
        Assert.Equal([LocalTaskState.Queued, LocalTaskState.Running, LocalTaskState.Waiting], states.Where(s => s.IsActive()));

        Assert.Equal(LocalWake.Origin, RoundTrip<LocalWake>("""{"kind":"origin"}"""));
        Assert.Equal(LocalWake.None, RoundTrip<LocalWake>("""{"kind":"none"}"""));
        Assert.Equal(LocalWake.Unknown("later"), Wire.Decode<LocalWake>("""{"kind":"later"}"""));
        Assert.Equal([LocalLifetime.Turn, LocalLifetime.Session, LocalLifetime.Pinned], new[] { "turn", "session", "pinned" }.Select(DecodeEnum<LocalLifetime>));
    }

    [Fact]
    public void TaskSpecEnvironmentIsArrayOfPairs()
    {
        var spec = RoundTrip<LocalTaskSpec>("""
            {"kind":"shell","title":"t","origin":{"session_id":"s","agent_path":["main"]},"command":"make","cwd":"/x",
             "env":[["PORT","3000"],["NODE_ENV","development"]],"wake":{"kind":"origin"},"lifetime":"turn"}
            """);
        Assert.Equal([new LocalEnvironmentVariable("PORT", "3000"), new LocalEnvironmentVariable("NODE_ENV", "development")], spec.Env);
    }

    // MARK: event.rs

    [Fact]
    public void MessageEvents()
    {
        var user = RoundTrip<LocalEvent>(Event("\"type\":\"message\",\"source\":{\"kind\":\"user\"},\"text\":\"hi\""));
        Assert.Equal(new LocalEventBody.Message(LocalMessageSource.User, "hi"), user.Body);
        Assert.Equal(1, user.Seq);
        Assert.Equal(1_765_000_000_123, user.At);
        var fromSession = RoundTrip<LocalEvent>(Event("\"type\":\"message\",\"source\":{\"kind\":\"session\",\"session_id\":\"s2\"},\"text\":\"done\""));
        Assert.Equal(new LocalEventBody.Message(LocalMessageSource.Session("s2"), "done"), fromSession.Body);
        var titled = RoundTrip<LocalEvent>(Event("\"type\":\"message\",\"source\":{\"kind\":\"session\",\"session_id\":\"s2\",\"title\":\"Lead\"},\"text\":\"What is 2+2?\""));
        Assert.Equal(new LocalEventBody.Message(LocalMessageSource.Session("s2", "Lead"), "What is 2+2?"), titled.Body);
    }

    [Fact]
    public void TurnAndTextEvents()
    {
        Assert.Equal(new LocalEventBody.TurnStarted("t1"), RoundTrip<LocalEvent>(Event("\"type\":\"turn_started\",\"turn_id\":\"t1\"")).Body);
        Assert.Equal(new LocalEventBody.AssistantText("t1", "**ok**"), RoundTrip<LocalEvent>(Event("\"type\":\"assistant_text\",\"turn_id\":\"t1\",\"text\":\"**ok**\"")).Body);
        var reasoning = RoundTrip<LocalEvent>(Event("\"type\":\"reasoning\",\"turn_id\":\"t1\",\"text\":\"hmm\"", agent: """["main","explore#2"]"""));
        Assert.Equal(new LocalEventBody.Reasoning("t1", "hmm"), reasoning.Body);
        Assert.True(reasoning.IsFromSubagent);
        Assert.Equal("explore#2", reasoning.AgentLabel);
    }

    [Fact]
    public void ToolEvents()
    {
        var call = RoundTrip<LocalEvent>(Event("""
            "type":"tool_call","turn_id":"t1","call_id":"c1","name":"run","arguments":{"command":"ls -la","timeout":30,"env":{"A":"1"},"flags":[true,null]}
            """));
        var body = Assert.IsType<LocalEventBody.ToolCall>(call.Body);
        Assert.Equal(["t1", "c1", "run"], new[] { body.Turn, body.CallId, body.Name });
        Assert.Equal("ls -la", body.Arguments["command"]?.StringValue);
        Assert.Equal(30, body.Arguments["timeout"]?.IntValue);

        var result = Assert.IsType<LocalEventBody.ToolResult>(RoundTrip<LocalEvent>(Event("""
            "type":"tool_result","turn_id":"t1","call_id":"c1","status":"ok","output":"done","detail":{"diff":"+a","task_id":"k1"}
            """)).Body);
        Assert.Equal(LocalToolStatus.Ok, result.Status);
        Assert.Equal("done", result.Output);
        Assert.Equal("k1", result.Detail?["task_id"]?.StringValue);

        var bare = Assert.IsType<LocalEventBody.ToolResult>(RoundTrip<LocalEvent>(Event("""
            "type":"tool_result","turn_id":"t1","call_id":"c2","status":"denied","output":"no"
            """)).Body);
        Assert.Equal(LocalToolStatus.Denied, bare.Status);
        Assert.Null(bare.Detail);
        Assert.Equal([LocalToolStatus.Ok, LocalToolStatus.Error, LocalToolStatus.Denied, LocalToolStatus.Interrupted],
            new[] { "ok", "error", "denied", "interrupted" }.Select(DecodeEnum<LocalToolStatus>));
    }

    [Fact]
    public void ApprovalEvents()
    {
        var requested = Assert.IsType<LocalEventBody.ApprovalRequested>(RoundTrip<LocalEvent>(Event("""
            "type":"approval_requested","turn_id":"t1","approval":{"id":"a1","call_id":"c1","tool":"edit_file","summary":"Edit x","subject":"src/x.ts",
            "diff":"--- a\n+++ b","grant_pattern":"src/**","local_only":true}
            """)).Body);
        Assert.Equal("--- a\n+++ b", requested.Approval.Diff);
        Assert.Equal("src/**", requested.Approval.GrantPattern);
        Assert.True(requested.Approval.LocalOnly);

        RoundTrip<LocalApproval>("""{"id":"a2","call_id":"c2","tool":"run","summary":"Run","subject":"rm -rf build","local_only":false}""");

        var resolved = RoundTrip<LocalEvent>(Event("\"type\":\"approval_resolved\",\"approval_id\":\"a1\",\"decision\":\"allow_always\",\"by\":{\"kind\":\"remote_user\"}"));
        Assert.Equal(new LocalEventBody.ApprovalResolved("a1", LocalDecision.AllowAlways, LocalMessageSource.RemoteUser), resolved.Body);
        var timedOut = RoundTrip<LocalEvent>(Event("\"type\":\"approval_resolved\",\"approval_id\":\"a1\",\"decision\":\"unavailable\",\"by\":null"));
        Assert.Equal(new LocalEventBody.ApprovalResolved("a1", LocalDecision.Unavailable, null), timedOut.Body);

        var decisions = new[] { "allow_once", "allow_always", "reject", "cancelled", "unavailable" }.Select(DecodeEnum<LocalDecision>);
        Assert.Equal([LocalDecision.AllowOnce, LocalDecision.AllowAlways], decisions.Where(d => d.Allows()));
    }

    [Fact]
    public void TodoCompactedNoteAndErrorEvents()
    {
        var todo = RoundTrip<LocalEvent>(Event("""
            "type":"todo","turn_id":"t1","items":[{"content":"a","status":"pending"},{"content":"b","status":"in_progress"},{"content":"c","status":"completed"}]
            """));
        Assert.Equal(new LocalEventBody.Todo("t1", [
            new LocalTodoItem("a", LocalTodoStatus.Pending), new LocalTodoItem("b", LocalTodoStatus.InProgress), new LocalTodoItem("c", LocalTodoStatus.Completed),
        ]), todo.Body);
        Assert.Equal(new LocalEventBody.Compacted(40, "so far"), RoundTrip<LocalEvent>(Event("\"type\":\"compacted\",\"through_seq\":40,\"summary\":\"so far\"")).Body);
        Assert.Equal(new LocalEventBody.TaskNote("k1", "exited 0"), RoundTrip<LocalEvent>(Event("\"type\":\"task_note\",\"task_id\":\"k1\",\"text\":\"exited 0\"")).Body);
        Assert.Equal(new LocalEventBody.Error("model unavailable"), RoundTrip<LocalEvent>(Event("\"type\":\"error\",\"message\":\"model unavailable\"")).Body);
    }

    [Fact]
    public void TurnFinishedEvents()
    {
        var withWrapUp = RoundTrip<LocalEvent>(Event("""
            "type":"turn_finished","turn_id":"t1","outcome":"completed","wrap_up":{"recap":"Done.","ask":"Ship it?","actions":["Ship","Wait"]},
            "usage":{"input_tokens":100,"output_tokens":20,"cached_tokens":50}
            """));
        Assert.Equal(new LocalEventBody.TurnFinished("t1", LocalTurnOutcome.Completed, new LocalWrapUp("Done.", "Ship it?", ["Ship", "Wait"]),
            new LocalUsage(100, 20, 50)), withWrapUp.Body);
        RoundTrip<LocalWrapUp>("""{"recap":"r","actions":[]}""");
        var bare = RoundTrip<LocalEvent>(Event("""
            "type":"turn_finished","turn_id":"t2","outcome":"step_limit","usage":{"input_tokens":0,"output_tokens":0,"cached_tokens":0}
            """));
        Assert.Equal(new LocalEventBody.TurnFinished("t2", LocalTurnOutcome.StepLimit, null, new LocalUsage()), bare.Body);
        Assert.Equal([LocalTurnOutcome.Completed, LocalTurnOutcome.Interrupted, LocalTurnOutcome.Failed, LocalTurnOutcome.StepLimit],
            new[] { "completed", "interrupted", "failed", "step_limit" }.Select(DecodeEnum<LocalTurnOutcome>));
    }

    [Fact]
    public void StreamDeltaRoundTrips()
    {
        Assert.Equal(LocalStreamChannel.Reasoning,
            RoundTrip<LocalStreamDelta>("""{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"reasoning","text":"Thin"}""").Channel);
        Assert.Equal(LocalStreamChannel.Text,
            RoundTrip<LocalStreamDelta>("""{"session_id":"s1","turn_id":"t1","agent_path":["main"],"channel":"text","text":"x"}""").Channel);
    }

    // MARK: Unknown values

    [Fact]
    public void UnknownValuesDecodeInsteadOfThrowing()
    {
        Assert.Equal(LocalSessionState.Unknown, DecodeEnum<LocalSessionState>("hibernating"));
        Assert.Equal(LocalTaskKind.Unknown, DecodeEnum<LocalTaskKind>("gpu_job"));
        Assert.Equal(LocalTaskState.Unknown, DecodeEnum<LocalTaskState>("paused"));
        Assert.False(LocalTaskState.Unknown.IsActive());
        Assert.False(LocalTaskState.Unknown.IsTerminal());
        Assert.Equal(LocalDecision.Unknown, DecodeEnum<LocalDecision>("defer"));
        Assert.Equal(LocalErrorCode.Unknown, DecodeEnum<LocalErrorCode>("rate_limited"));

        var future = Wire.Decode<LocalEvent>(Event("\"type\":\"file_snapshot\",\"path\":\"a.ts\",\"hash\":\"abc\"", seq: 7));
        Assert.Equal(7, future.Seq);
        Assert.Equal(new LocalEventBody.Unknown("file_snapshot"), future.Body);
        Assert.Equal("file_snapshot", future.Body.Type);

        var task = Wire.Decode<LocalTaskInfo>("""
            {"id":"t","kind":"quantum","title":"q","origin":{"session_id":"s","agent_path":["main"]},"state":"teleporting",
             "wake":{"kind":"carrier_pigeon"},"lifetime":"forever","created_at":1}
            """);
        Assert.Equal(LocalTaskKind.Unknown, task.Kind);
        Assert.Equal(LocalTaskState.Unknown, task.State);
        Assert.Equal(LocalWake.Unknown("carrier_pigeon"), task.Wake);
        Assert.Equal(LocalLifetime.Unknown, task.Lifetime);
    }

    // MARK: rpc.rs

    [Fact]
    public void FrameClassification()
    {
        Assert.Equal(LocalFrame.Request(7, "provider.call"), LocalFrame.Classify("""{"jsonrpc":"2.0","id":7,"method":"provider.call","params":{}}"""));
        Assert.Equal(LocalFrame.Response(7), LocalFrame.Classify("""{"jsonrpc":"2.0","id":7,"result":{"ok":true}}"""));
        Assert.Equal(LocalFrame.Response(8), LocalFrame.Classify("""{"jsonrpc":"2.0","id":8}"""));
        Assert.Equal(LocalFrame.Response(9, new LocalRpcError(LocalErrorCode.NotFound, "no session")),
            LocalFrame.Classify("""{"jsonrpc":"2.0","id":9,"error":{"code":"not_found","message":"no session"}}"""));
        Assert.Equal(LocalFrame.Notification("event"), LocalFrame.Classify("""{"jsonrpc":"2.0","method":"event","params":{}}"""));
        Assert.ThrowsAny<Exception>(() => LocalFrame.Classify("""{"jsonrpc":"1.0","id":1,"result":null}"""));
        Assert.ThrowsAny<Exception>(() => LocalFrame.Classify("""{"jsonrpc":"2.0"}"""));
        Assert.ThrowsAny<Exception>(() => LocalFrame.Classify("not json"));
    }

    [Fact]
    public void RpcErrorCodes()
    {
        string[] codes = ["parse_error", "invalid_request", "method_not_found", "invalid_params", "internal", "version_mismatch", "not_found",
            "conflict", "unavailable", "permission_denied"];
        foreach (var code in codes)
        {
            var error = RoundTrip<LocalRpcError>($$"""{"code":"{{code}}","message":"m"}""");
            Assert.NotEqual(LocalErrorCode.Unknown, error.Code);
            Assert.Equal(code, EnumMap<LocalErrorCode>.Instance.Name(error.Code));
        }
        Assert.Equal("s2", RoundTrip<LocalRpcError>("""{"code":"conflict","message":"m","data":{"holder":"s2"}}""").Data?["holder"]?.StringValue);
    }

    [Fact]
    public void OutgoingFramesAreSingleLines()
    {
        var request = LocalFrameEncoder.Request(3, LocalMethod.SessionsSend, new LocalSessionsSendParams("s1", "line one\nline two", LocalDelivery.Steer));
        Assert.DoesNotContain("\n", request);
        Assert.Equal(JsonValue.Parse("""
            {"jsonrpc":"2.0","id":3,"method":"sessions.send","params":{"session_id":"s1","text":"line one\nline two","delivery":"steer"}}
            """), JsonValue.Parse(request));
        Assert.Equal(JsonValue.Parse("""{"jsonrpc":"2.0","id":4,"method":"grants.list"}"""),
            JsonValue.Parse(LocalFrameEncoder.Request<LocalEmpty>(4, "grants.list", null)));
        Assert.Equal(JsonValue.Parse("""{"jsonrpc":"2.0","id":5,"result":{"ok":true,"output":"done"}}"""),
            JsonValue.Parse(LocalFrameEncoder.Response(5, new LocalProviderResult(true, "done"))));
        Assert.Equal(JsonValue.Parse("""{"jsonrpc":"2.0","id":6,"error":{"code":"unavailable","message":"x"}}"""),
            JsonValue.Parse(LocalFrameEncoder.ErrorResponse(6, new LocalRpcError(LocalErrorCode.Unavailable, "x"))));
    }

    // MARK: method.rs

    [Fact]
    public void RequestParamsEncodeLikeSerde()
    {
        Encodes(new LocalHelloParams("2.0.0"), """{"protocol":1,"client":"app","client_version":"2.0.0"}""");
        Encodes(new LocalSessionsListParams(), """{"include_archived":false}""");
        Encodes(new LocalSessionsCreateParams { Cwd = "/x" }, """{"cwd":"/x","preset":"ask","engine":"native"}""");
        Encodes(new LocalSessionsCreateParams { Cwd = "/x", Title = "T", Preset = LocalPermissionPreset.FullAccess, Engine = LocalEngine.Codex, Provider = "p", Model = "m" },
            """{"cwd":"/x","title":"T","preset":"full_access","engine":"codex","provider":"p","model":"m"}""");
        Encodes(new LocalSessionRef("s1"), """{"session_id":"s1"}""");
        Encodes(new LocalSessionsSendParams("s1", "hi"), """{"session_id":"s1","text":"hi","delivery":"queue"}""");
        Encodes(new LocalSessionsUpdateParams("s1", Preset: LocalPermissionPreset.ReadOnly), """{"session_id":"s1","preset":"read_only"}""");
        Encodes(new LocalSessionsUpdateParams("s1", Preset: LocalPermissionPreset.Ask, Plan: false), """{"session_id":"s1","preset":"ask","plan":false}""");
        Encodes(new LocalSessionsUpdateParams("s1", Title: "T", Emoji: "🐛"), """{"session_id":"s1","title":"T","emoji":"🐛"}""");
        Encodes(new LocalEventsSubscribeParams(), """{"after_seq":0}""");
        Encodes(new LocalEventsSubscribeParams("s1", 9), """{"session_id":"s1","after_seq":9}""");
        Encodes(new LocalEventsListParams("s1", 3, 100), """{"session_id":"s1","after_seq":3,"limit":100}""");
        Encodes(new LocalApprovalsRespondParams("s1", "a1", LocalDecision.Reject), """{"session_id":"s1","approval_id":"a1","decision":"reject"}""");
        Encodes(new LocalApprovalsRespondParams("s1", "a1", LocalDecision.Reject, "  Put it in Cart.svelte \n"),
            """{"session_id":"s1","approval_id":"a1","decision":"reject","feedback":"Put it in Cart.svelte"}""");
        Encodes(new LocalApprovalsRespondParams("s1", "a1", LocalDecision.Reject, ""), """{"session_id":"s1","approval_id":"a1","decision":"reject"}""");
        Encodes(new LocalApprovalsRespondParams("s1", "a1", LocalDecision.Reject, " \n\t"), """{"session_id":"s1","approval_id":"a1","decision":"reject"}""");
        Encodes(new LocalApprovalsRespondParams("s1", "a1", LocalDecision.Reject) with { Feedback = "   " }, """{"session_id":"s1","approval_id":"a1","decision":"reject"}""");
        Encodes(new LocalTasksListParams(IncludeFinished: true), """{"include_finished":true}""");
        Encodes(new LocalTasksListParams("s1", LocalTaskKind.Build, LocalTaskState.Failed), """{"session_id":"s1","kind":"build","state":"failed","include_finished":false}""");
        Encodes(new LocalTaskRef("k1"), """{"task_id":"k1"}""");
        Encodes(new LocalTasksTailParams("k1"), """{"task_id":"k1","max_bytes":65536}""");
        Encodes(new LocalTasksTailParams("k1", 120, 10), """{"task_id":"k1","offset":120,"max_bytes":10}""");
        Encodes(new LocalTasksPinParams("k1", true), """{"task_id":"k1","pinned":true}""");
        Encodes(new LocalGrantsRevokeParams("g1"), """{"grant_id":"g1"}""");
        Encodes(new LocalProvidersRegisterParams("simulator", [new LocalToolDescriptor("tap", "Tap a point", JsonValue.Object(("type", "object")))]),
            """{"provider":"simulator","tools":[{"name":"tap","description":"Tap a point","parameters":{"type":"object"},"read_only":false}]}""");
    }

    [Fact]
    public void ResultsDecode()
    {
        Assert.Equal(812, RoundTrip<LocalHelloResult>("""{"protocol":1,"daemon_version":"0.3.0","pid":812}""").Pid);
        var get = Wire.Decode<LocalSessionsGetResult>("""
            {"session":{"id":"s1","title":"t","cwd":"/","state":"running","preset":"ask","engine":"native","model":"m","color":2,"last_seq":3,"created_at":1,"updated_at":2}}
            """);
        Assert.Equal("", get.LiveText);
        var list = RoundTrip<LocalEventsListResult>("{\"events\":[" + Event("\"type\":\"turn_started\",\"turn_id\":\"t1\"") + "],\"has_more\":true}");
        Assert.True(list.HasMore);
        Assert.Single(list.Events);
        Assert.Equal(2048, RoundTrip<LocalTasksTailResult>("""{"text":"ready\n","next_offset":2048}""").NextOffset);
        Assert.Single(RoundTrip<LocalGrantsListResult>("""{"grants":[{"id":"g","cwd":"/","tool":"run","pattern":"*","created_at":1}]}""").Grants);
        Assert.Empty(RoundTrip<LocalSessionsListResult>("""{"sessions":[]}""").Sessions);
        Assert.Empty(RoundTrip<LocalTasksListResult>("""{"tasks":[]}""").Tasks);
        Assert.Equal(true, RoundTrip<LocalProviderCall>("""{"session_id":"s1","tool":"screenshot","arguments":{"full":true}}""").Arguments["full"]?.BoolValue);
        RoundTrip<LocalProviderResult>("""{"ok":false,"output":"denied","image":"iVBORw0KGgo="}""");
        Assert.Null(RoundTrip<LocalProviderResult>("""{"ok":true,"output":"ok"}""").Image);
        Assert.False(Wire.Decode<LocalToolDescriptor>("""{"name":"n","description":"d","parameters":{}}""").ReadOnly);
    }

    [Fact]
    public void ResultEnvelopeForMethodsWithoutResult()
    {
        Assert.Equal(LocalEmpty.Instance, LocalFrameReader.Result<LocalEmpty>("""{"jsonrpc":"2.0","id":1,"result":null}"""));
        Assert.Equal(LocalEmpty.Instance, LocalFrameReader.Result<LocalEmpty>("""{"jsonrpc":"2.0","id":1}"""));
        Assert.ThrowsAny<Exception>(() => LocalFrameReader.Result<LocalHelloResult>("""{"jsonrpc":"2.0","id":1}"""));
    }

    [Fact]
    public void MethodNamesMatchMethodRs()
    {
        Assert.Equal([
            "hello", "sessions.list", "sessions.create", "sessions.get", "sessions.send", "sessions.interrupt", "sessions.archive",
            "sessions.update", "events.subscribe", "events.list", "approvals.respond", "schedules.list", "schedules.save", "schedules.delete", "schedules.run", "tasks.list", "tasks.get", "tasks.stop",
            "tasks.stop_session", "tasks.restart", "tasks.tail", "tasks.pin", "grants.list", "grants.revoke", "providers.register",
            "chrome.status", "chrome.connect",
            // d1v-proto method.rs, in its order, through sessions.rewind and the inbox methods.
            "models.list", "env.status", "env.merge", "account.set_default_env", "account.clear_default_env", "account.status",
            "providers.save", "providers.remove", "providers.test", "files.search", "commands.list", "commands.expand",
            "sessions.fork", "sessions.side", "sessions.compact", "sessions.rewind", "sessions.rewind_preview", "inbox.list", "inbox.cancel", "inbox.promote", "sessions.import_scan",
            "sessions.import",
        ], LocalMethod.All);
        Assert.Equal(LocalMethod.All.Count, LocalMethod.All.Distinct().Count());
        // Every method the demo daemon answers is a known one, so its hello list is a subset of All.
        Assert.Empty(D1V.Core.Demo.DemoLocalDaemon.HandledMethods.Except(LocalMethod.All));
        Assert.Equal(["event", "stream.delta", "session.changed", "task.changed"],
            new[] { LocalNotificationMethod.Event, LocalNotificationMethod.StreamDelta, LocalNotificationMethod.SessionChanged, LocalNotificationMethod.TaskChanged });
        Assert.Equal("provider.call", LocalProviderMethod.Call);
        Assert.Equal(1, LocalProtocolVersion.Version);
    }

    // MARK: inbox.rs

    [Fact]
    public void InboxShapesRoundTrip()
    {
        var entry = RoundTrip<LocalInboxEntry>("""{"id":"inb_1","text":"also check the docs","delivery":"queue","source":{"kind":"user"},"created_at":5}""");
        Assert.Equal(LocalDelivery.Queue, entry.Delivery);
        Assert.True(entry.IsFromUser);
        Assert.True(entry.Extras.IsEmpty);
        var full = RoundTrip<LocalInboxEntry>("""
            {"id":"inb_2","text":"see @src/a.rs","delivery":"steer","source":{"kind":"remote_user"},"created_at":6,
             "attachments":[{"path":"/h/attachments/s1/ab.png","name":"a.png","mime":"image/png","kind":"image","size":12}],
             "mentions":[{"kind":"file","path":"src/a.rs","exists":true}]}
            """);
        Assert.Equal(12, full.Attachments[0].Size);
        Assert.Single(full.Mentions);
        var system = Wire.Decode<LocalInboxEntry>("""{"id":"inb_3","text":"<task-note>","delivery":"queue","source":{"kind":"system"},"created_at":7,"later_field":1}""");
        Assert.False(system.IsFromUser);

        var changed = RoundTrip<LocalInboxChanged>("""{"session_id":"s1","items":[{"id":"inb_1","text":"x","delivery":"queue","source":{"kind":"user"},"created_at":5}]}""");
        Assert.Equal(["inb_1"], changed.Items.Select(i => i.Id));
        RoundTrip<LocalInboxListResult>("""{"items":[]}""");
        Encodes(new LocalInboxItemRef("s1", "inb_1"), """{"session_id":"s1","id":"inb_1"}""");
        Assert.Equal("inb_9", LocalFrameReader.Result<LocalSessionsSendResult>("""{"jsonrpc":"2.0","id":1,"result":{"inbox_id":"inb_9"}}""").InboxId);
        Assert.Null(LocalFrameReader.Result<LocalSessionsSendResult>("""{"jsonrpc":"2.0","id":1,"result":{}}""").InboxId);
        Assert.Null(LocalFrameReader.Result<LocalSessionsSendResult>("""{"jsonrpc":"2.0","id":1,"result":null}""").InboxId);

        Assert.Equal("inbox.list", LocalMethod.InboxList);
        Assert.Equal("inbox.cancel", LocalMethod.InboxCancel);
        Assert.Equal("inbox.promote", LocalMethod.InboxPromote);
        Assert.Equal("inbox.changed", LocalNotificationMethod.InboxChanged);
        const string line = """{"jsonrpc":"2.0","method":"inbox.changed","params":{"session_id":"s1","items":[]}}""";
        var expected = new LocalNotification.InboxChanged(new LocalInboxChanged("s1", []));
        Assert.Equal(expected, LocalClient.DecodeIncoming(line));
        Assert.Equal(expected, LocalClient.DecodeNotification("inbox.changed", line));
    }

    // MARK: Trimming and AOT

    [Fact]
    public void EveryEnumHasAWireMap()
    {
        // The maps are looked up by type at run time; a missing one would only fail when first used.
        foreach (var type in typeof(LocalSessionState).Assembly.GetTypes().Where(t => t.IsEnum && t.Namespace == "D1V.Core.Protocol" && t.IsPublic &&
                     // Tags of unions read by hand, not wire enums.
                     t != typeof(LocalMentionKind) && t != typeof(LocalMessageSourceKind) && t != typeof(LocalWakeKind) && t != typeof(LocalFrameKind)))
            Assert.True(WireEnums.Maps.ContainsKey(type), $"{type.Name} has no wire map");
    }
}
