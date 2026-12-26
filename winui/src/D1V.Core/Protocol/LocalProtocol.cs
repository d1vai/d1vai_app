using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Port of D1V/Core/LocalAgent/LocalProtocol.swift: the wire types of d1v-proto
// (session.rs, task.rs, event.rs, rpc.rs, method.rs). Seqs and millis are long; the daemon's
// u64 values never come near 2^63.

public static class LocalProtocolVersion
{
    /// <summary><c>PROTOCOL_VERSION</c> in d1v-proto/src/lib.rs. Exchanged in <c>hello</c>.</summary>
    public const int Version = 1;
}

// MARK: - rpc.rs

/// <summary>The <c>error</c> member of a JSON-RPC response (<c>RpcError</c>).</summary>
public sealed record LocalRpcError(LocalErrorCode Code, string Message, JsonValue? Data = null) : IWire<LocalRpcError>
{
    /// <summary>The code as the daemon wrote it, when this client does not know it (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalRpcError Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Enum<LocalErrorCode>("code", names), e.Str("message"), e.OptJson("data")) { UnknownEnumNames = names.Build() };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Enum("code", Code, UnknownEnumNames);
        w.WriteString("message", Message);
        w.Opt("data", Data);
        w.WriteEndObject();
    }
}

/// <summary>Raised for an error answer of the daemon.</summary>
public sealed class LocalRpcException(LocalRpcError error) : Exception(error.Message)
{
    public LocalRpcError Error { get; } = error;
}

/// <summary>The line is JSON but not a JSON-RPC 2.0 frame.</summary>
public sealed class NotJsonRpcException() : Exception("not a JSON-RPC 2.0 frame");

public enum LocalFrameKind { Request, Response, Notification }

/// <summary>
/// One line on the pipe, classified the way serde's untagged <c>Frame</c> is: a request has an
/// <c>id</c> and a <c>method</c>, a response an <c>id</c> only, a notification a <c>method</c> only.
/// </summary>
public sealed record LocalFrame(LocalFrameKind Kind, long Id, string? Method, LocalRpcError? Error)
{
    public static LocalFrame Request(long id, string method) => new(LocalFrameKind.Request, id, method, null);
    public static LocalFrame Response(long id, LocalRpcError? error = null) => new(LocalFrameKind.Response, id, null, error);
    public static LocalFrame Notification(string method) => new(LocalFrameKind.Notification, 0, method, null);

    public static LocalFrame Classify(string line)
    {
        using var doc = Wire.Parse(line);
        return Classify(doc.RootElement);
    }

    public static LocalFrame Classify(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object) throw new WireFormatException("a frame is an object");
        if (root.OptStr("jsonrpc") != "2.0") throw new NotJsonRpcException();
        var id = root.OptLong("id");
        var method = root.OptStr("method");
        return (id, method) switch
        {
            ({ } i, { } m) => Request(i, m),
            ({ } i, null) => Response(i, root.Has("error", out var err) ? LocalRpcError.Read(err) : null),
            (null, { } m) => Notification(m),
            _ => throw new NotJsonRpcException(),
        };
    }
}

/// <summary>The result of a method that returns nothing useful; decodes from anything and writes null.</summary>
public sealed record LocalEmpty : IWire<LocalEmpty>
{
    public static readonly LocalEmpty Instance = new();
    public static LocalEmpty Read(JsonElement e) => Instance;
    public void Write(Utf8JsonWriter w) => w.WriteNullValue();
}

/// <summary>Builds outgoing frames. Output never contains a newline, so one frame is one line.</summary>
public static class LocalFrameEncoder
{
    public static string Request(long id, string method, Action<Utf8JsonWriter>? writeParams) => Wire.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("jsonrpc", "2.0");
        w.WriteNumber("id", id);
        w.WriteString("method", method);
        // Omitted params read as Value::Null on the daemon (#[serde(default)]).
        if (writeParams is not null)
        {
            w.WritePropertyName("params");
            writeParams(w);
        }
        w.WriteEndObject();
    });

    public static string Request<P>(long id, string method, P? parameters) where P : class, IWire<P> =>
        Request(id, method, parameters is null ? null : parameters.Write);

    public static string Response(long id, Action<Utf8JsonWriter> writeResult) => Wire.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("jsonrpc", "2.0");
        w.WriteNumber("id", id);
        w.WritePropertyName("result");
        writeResult(w);
        w.WriteEndObject();
    });

    public static string Response<R>(long id, R result) where R : IWire<R> => Response(id, result.Write);

    public static string ErrorResponse(long id, LocalRpcError error) => Wire.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("jsonrpc", "2.0");
        w.WriteNumber("id", id);
        w.Obj("error", error);
        w.WriteEndObject();
    });

    /// <summary>Server-side frames, used by the scripted daemon in demo mode and tests.</summary>
    public static string Notification(string method, Action<Utf8JsonWriter> writeParams) => Wire.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("jsonrpc", "2.0");
        w.WriteString("method", method);
        w.WritePropertyName("params");
        writeParams(w);
        w.WriteEndObject();
    });

    public static string Notification<P>(string method, P parameters) where P : IWire<P> => Notification(method, parameters.Write);
}

/// <summary>Reads the <c>params</c> / <c>result</c> member of a line.</summary>
public static class LocalFrameReader
{
    public static P Params<P>(string line) where P : IWire<P>
    {
        using var doc = Wire.Parse(line);
        return P.Read(doc.RootElement.Member("params"));
    }

    /// <summary>A missing or null result reads as <see cref="LocalEmpty"/> for methods that return nothing; any other type needs it.</summary>
    public static R Result<R>(string line) where R : IWire<R>
    {
        using var doc = Wire.Parse(line);
        return Result<R>(doc.RootElement);
    }

    public static R Result<R>(JsonElement root) where R : IWire<R>
    {
        if (typeof(R) == typeof(LocalEmpty)) return R.Read(default);
        if (root.TryGetProperty("result", out var result) && result.ValueKind != JsonValueKind.Null) return R.Read(result);
        // A result type that decodes from null (e.g. sessions.send's result) still gets its chance.
        return R.Read(default);
    }
}

// MARK: - session.rs

/// <summary><c>SessionInfo</c>.</summary>
public sealed record LocalSessionInfo : IWire<LocalSessionInfo>
{
    public required string Id { get; init; }
    public required string Title { get; init; }
    public required string Cwd { get; init; }
    public string? ParentId { get; init; }
    public required LocalSessionState State { get; init; }
    public LocalPermissionPreset Preset { get; init; } = LocalPermissionPreset.Ask;
    public LocalEngine Engine { get; init; } = LocalEngine.Native;
    public string? Provider { get; init; }
    public required string Model { get; init; }
    public byte Color { get; init; }
    public long LastSeq { get; init; }
    public long CreatedAt { get; init; }
    public long UpdatedAt { get; init; }
    public string? Emoji { get; init; }
    public LocalTitleSource TitleSource { get; init; } = LocalTitleSource.Placeholder;
    public string? ProjectRoot { get; init; }
    public string? Branch { get; init; }
    public LocalEffort? Effort { get; init; }
    public bool Worktree { get; init; }
    public string? ForkedFrom { get; init; }
    public string? SideOf { get; init; }
    public string? ReportTo { get; init; }
    public long? SeededThrough { get; init; }
    /// <summary>Planning: until this is turned off the agent only reads, whatever <see cref="Preset"/> says.</summary>
    public bool Plan { get; init; }
    /// <summary>Enum words this client did not know when it read the session (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    /// <summary>The seq of the system note a fork, side session or linked subtask starts with; null for other sessions.</summary>
    public long? OriginNoteSeq => SeededThrough is { } s ? s + 1 : ReportTo is not null ? 1 : null;

    /// <summary>True for a side question's session (<c>/btw</c>), which only shows in its parent's side panel.</summary>
    public bool IsSide => SideOf is not null;

    /// <summary>The folder the session is grouped under in the sidebar: the project root, else cwd.</summary>
    public string Folder => ProjectRoot ?? Cwd;

    public static LocalSessionInfo Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new()
    {
        Id = e.Str("id"),
        Title = e.Str("title"),
        Cwd = e.Str("cwd"),
        ParentId = e.OptStr("parent_id"),
        State = e.Enum<LocalSessionState>("state", names),
        Preset = e.Enum<LocalPermissionPreset>("preset", names),
        Engine = e.Enum<LocalEngine>("engine", names),
        Provider = e.OptStr("provider"),
        Model = e.Str("model"),
        Color = (byte)e.Long("color"),
        LastSeq = e.Long("last_seq"),
        CreatedAt = e.Long("created_at"),
        UpdatedAt = e.Long("updated_at"),
        // Added later, all #[serde(default)]: an older daemon leaves them out.
        Emoji = e.OptStr("emoji"),
        TitleSource = e.EnumOr("title_source", LocalTitleSource.Placeholder, names),
        ProjectRoot = e.OptStr("project_root"),
        Branch = e.OptStr("branch"),
        Effort = e.OptEnum<LocalEffort>("effort", names),
        Worktree = e.BoolOr("worktree", false),
        ForkedFrom = e.OptStr("forked_from"),
        SideOf = e.OptStr("side_of"),
        ReportTo = e.OptStr("report_to"),
        SeededThrough = e.OptLong("seeded_through"),
        Plan = e.BoolOr("plan", false),
        UnknownEnumNames = names.Build(),
    };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.WriteString("title", Title);
        w.WriteString("cwd", Cwd);
        w.Opt("parent_id", ParentId);
        w.Enum("state", State, UnknownEnumNames);
        w.Enum("preset", Preset, UnknownEnumNames);
        w.Enum("engine", Engine, UnknownEnumNames);
        w.Opt("provider", Provider);
        w.WriteString("model", Model);
        w.WriteNumber("color", Color);
        w.WriteNumber("last_seq", LastSeq);
        w.WriteNumber("created_at", CreatedAt);
        w.WriteNumber("updated_at", UpdatedAt);
        w.Opt("emoji", Emoji);
        w.Enum("title_source", TitleSource, UnknownEnumNames);
        w.Opt("project_root", ProjectRoot);
        w.Opt("branch", Branch);
        w.OptEnum("effort", Effort, UnknownEnumNames);
        w.WriteBoolean("worktree", Worktree);
        w.Opt("forked_from", ForkedFrom);
        w.Opt("side_of", SideOf);
        w.Opt("report_to", ReportTo);
        w.Opt("seeded_through", SeededThrough);
        if (Plan) w.WriteBoolean("plan", true);
        w.WriteEndObject();
    }
}

public enum LocalMessageSourceKind { User, RemoteUser, Session, System, Unknown }

/// <summary>Who wrote a message (tagged by <c>kind</c>).</summary>
public sealed record LocalMessageSource(LocalMessageSourceKind Kind, string? SessionId = null, string? Title = null, string? UnknownKind = null)
    : IWire<LocalMessageSource>
{
    public static readonly LocalMessageSource User = new(LocalMessageSourceKind.User);
    public static readonly LocalMessageSource RemoteUser = new(LocalMessageSourceKind.RemoteUser);
    public static readonly LocalMessageSource System = new(LocalMessageSourceKind.System);
    public static LocalMessageSource Session(string sessionId, string? title = null) => new(LocalMessageSourceKind.Session, sessionId, title);
    public static LocalMessageSource Unknown(string kind) => new(LocalMessageSourceKind.Unknown, UnknownKind: kind);

    /// <summary>Only a person (here or on another device) can answer an approval.</summary>
    public bool CanAuthorize => Kind is LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser;

    public static LocalMessageSource Read(JsonElement e)
    {
        var kind = e.Str("kind");
        return kind switch
        {
            "user" => User,
            "remote_user" => RemoteUser,
            "session" => Session(e.Str("session_id"), e.OptStr("title")),
            "system" => System,
            _ => Unknown(kind),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        switch (Kind)
        {
            case LocalMessageSourceKind.User: w.WriteString("kind", "user"); break;
            case LocalMessageSourceKind.RemoteUser: w.WriteString("kind", "remote_user"); break;
            case LocalMessageSourceKind.System: w.WriteString("kind", "system"); break;
            case LocalMessageSourceKind.Session:
                w.WriteString("kind", "session");
                w.WriteString("session_id", SessionId ?? "");
                w.Opt("title", Title);
                break;
            default: w.WriteString("kind", UnknownKind ?? "unknown"); break;
        }
        w.WriteEndObject();
    }
}

/// <summary>A remembered "allow always" answer (<c>Grant</c>).</summary>
public sealed record LocalGrant(string Id, string? SessionId, string Cwd, string Tool, string Pattern, long CreatedAt) : IWire<LocalGrant>
{
    public static LocalGrant Read(JsonElement e) =>
        new(e.Str("id"), e.OptStr("session_id"), e.Str("cwd"), e.Str("tool"), e.Str("pattern"), e.Long("created_at"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.Opt("session_id", SessionId);
        w.WriteString("cwd", Cwd);
        w.WriteString("tool", Tool);
        w.WriteString("pattern", Pattern);
        w.WriteNumber("created_at", CreatedAt);
        w.WriteEndObject();
    }
}

// MARK: - task.rs

public sealed record LocalOrigin : IWire<LocalOrigin>
{
    public required string SessionId { get; init; }
    public string? TurnId { get; init; }
    public ValueList<string> AgentPath { get; init; } = ["main"];

    public LocalOrigin() { }

    [System.Diagnostics.CodeAnalysis.SetsRequiredMembers]
    public LocalOrigin(string sessionId, string? turnId = null, ValueList<string>? agentPath = null)
    {
        SessionId = sessionId;
        TurnId = turnId;
        AgentPath = agentPath ?? ["main"];
    }

    public static LocalOrigin Read(JsonElement e) =>
        new(e.Str("session_id"), e.OptStr("turn_id"), e.Has("agent_path", out _) ? e.Strings("agent_path") : null);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.Opt("turn_id", TurnId);
        w.Strings("agent_path", AgentPath);
        w.WriteEndObject();
    }
}

public enum LocalWakeKind { Origin, Session, None, Unknown }

/// <summary>Who is woken when a task ends (tagged by <c>kind</c>).</summary>
public sealed record LocalWake(LocalWakeKind Kind, string? SessionId = null, string? UnknownKind = null) : IWire<LocalWake>
{
    public static readonly LocalWake Origin = new(LocalWakeKind.Origin);
    public static readonly LocalWake None = new(LocalWakeKind.None);
    public static LocalWake Session(string sessionId) => new(LocalWakeKind.Session, sessionId);
    public static LocalWake Unknown(string kind) => new(LocalWakeKind.Unknown, UnknownKind: kind);

    public static LocalWake Read(JsonElement e)
    {
        var kind = e.Str("kind");
        return kind switch
        {
            "origin" => Origin,
            "session" => Session(e.Str("session_id")),
            "none" => None,
            _ => Unknown(kind),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        switch (Kind)
        {
            case LocalWakeKind.Origin: w.WriteString("kind", "origin"); break;
            case LocalWakeKind.None: w.WriteString("kind", "none"); break;
            case LocalWakeKind.Session:
                w.WriteString("kind", "session");
                w.WriteString("session_id", SessionId ?? "");
                break;
            default: w.WriteString("kind", UnknownKind ?? "unknown"); break;
        }
        w.WriteEndObject();
    }
}

/// <summary><c>TaskInfo</c>: a background process, subagent or other long-running piece of work.</summary>
public sealed record LocalTaskInfo : IWire<LocalTaskInfo>
{
    public required string Id { get; init; }
    public required LocalTaskKind Kind { get; init; }
    public required string Title { get; init; }
    public required LocalOrigin Origin { get; init; }
    public string? Command { get; init; }
    public string? Cwd { get; init; }
    public required LocalTaskState State { get; init; }
    public int? ExitCode { get; init; }
    public int? Pid { get; init; }
    public ValueList<int> Ports { get; init; } = ValueList<int>.Empty;
    public double Cpu { get; init; }
    public long Rss { get; init; }
    public LocalWake Wake { get; init; } = LocalWake.Origin;
    public LocalLifetime Lifetime { get; init; } = LocalLifetime.Turn;
    public long CreatedAt { get; init; }
    public long? StartedAt { get; init; }
    public long? EndedAt { get; init; }
    /// <summary>Enum words this client did not know when it read the task (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalTaskInfo Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new()
    {
        Id = e.Str("id"),
        Kind = e.Enum<LocalTaskKind>("kind", names),
        Title = e.Str("title"),
        Origin = e.Obj<LocalOrigin>("origin"),
        Command = e.OptStr("command"),
        Cwd = e.OptStr("cwd"),
        State = e.Enum<LocalTaskState>("state", names),
        ExitCode = (int?)e.OptLong("exit_code"),
        Pid = (int?)e.OptLong("pid"),
        Ports = e.ListOr("ports", v => (int)Wire.AsLong(v, "ports")),
        Cpu = e.DoubleOr("cpu", 0),
        Rss = e.LongOr("rss", 0),
        Wake = e.Obj<LocalWake>("wake"),
        Lifetime = e.Enum<LocalLifetime>("lifetime", names),
        CreatedAt = e.Long("created_at"),
        StartedAt = e.OptLong("started_at"),
        EndedAt = e.OptLong("ended_at"),
        UnknownEnumNames = names.Build(),
    };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.Enum("kind", Kind, UnknownEnumNames);
        w.WriteString("title", Title);
        w.Obj("origin", Origin);
        w.Opt("command", Command);
        w.Opt("cwd", Cwd);
        w.Enum("state", State, UnknownEnumNames);
        w.Opt("exit_code", ExitCode);
        w.Opt("pid", Pid);
        w.WritePropertyName("ports");
        w.WriteStartArray();
        foreach (var p in Ports) w.WriteNumberValue(p);
        w.WriteEndArray();
        w.WriteNumber("cpu", Cpu);
        w.WriteNumber("rss", Rss);
        w.Obj("wake", Wake);
        w.Enum("lifetime", Lifetime, UnknownEnumNames);
        w.WriteNumber("created_at", CreatedAt);
        w.Opt("started_at", StartedAt);
        w.Opt("ended_at", EndedAt);
        w.WriteEndObject();
    }
}

/// <summary>One environment variable of a task spec; on the wire a <c>[name, value]</c> pair.</summary>
public sealed record LocalEnvironmentVariable(string Name, string Value) : IWire<LocalEnvironmentVariable>
{
    public static LocalEnvironmentVariable Read(JsonElement e)
    {
        if (e.ValueKind != JsonValueKind.Array || e.GetArrayLength() != 2) throw new WireFormatException("an env entry is [name, value]");
        return new(Wire.ReadString(e[0]), Wire.ReadString(e[1]));
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartArray();
        w.WriteStringValue(Name);
        w.WriteStringValue(Value);
        w.WriteEndArray();
    }
}

/// <summary>
/// <c>TaskSpec</c>: how a task is started. Rust's <c>split_stderr</c> is not modelled: no client path sends or
/// reads a spec today (tasks are started by the daemon), so there is nothing to write back.
/// </summary>
public sealed record LocalTaskSpec(LocalTaskKind Kind, string Title, LocalOrigin Origin, string Command, string Cwd,
    ValueList<LocalEnvironmentVariable> Env, LocalWake Wake, LocalLifetime Lifetime) : IWire<LocalTaskSpec>
{
    /// <summary>Enum words this client did not know when it read the spec (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalTaskSpec Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Enum<LocalTaskKind>("kind", names), e.Str("title"), e.Obj<LocalOrigin>("origin"),
            e.Str("command"), e.Str("cwd"), e.ListOr("env", LocalEnvironmentVariable.Read), e.Obj<LocalWake>("wake"), e.Enum<LocalLifetime>("lifetime", names))
        {
            UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Enum("kind", Kind, UnknownEnumNames);
        w.WriteString("title", Title);
        w.Obj("origin", Origin);
        w.WriteString("command", Command);
        w.WriteString("cwd", Cwd);
        w.List("env", Env);
        w.Obj("wake", Wake);
        w.Enum("lifetime", Lifetime, UnknownEnumNames);
        w.WriteEndObject();
    }
}

// MARK: - event.rs

/// <summary>One entry of a session's append-only log. The body is flattened into the event object.</summary>
public sealed record LocalEvent(string SessionId, long Seq, long At, ValueList<string> AgentPath, LocalEventBody Body) : IWire<LocalEvent>
{
    public static readonly ValueList<string> MainPath = ["main"];

    public LocalEvent(string sessionId, long seq, long at, LocalEventBody body) : this(sessionId, seq, at, MainPath, body) { }

    /// <summary>The agent that wrote the event: the last element of its path.</summary>
    public string AgentLabel => AgentPath.Count > 0 ? AgentPath[^1] : "main";

    public bool IsFromSubagent => AgentPath.Count > 1;

    /// <summary>
    /// Reads an event. Only the envelope (<c>session_id</c>, <c>seq</c>, <c>at</c>, <c>type</c>) must be well formed:
    /// a body this client cannot decode becomes <see cref="LocalEventBody.Unknown"/> (marked
    /// <see cref="LocalEventBody.Unknown.Undecodable"/>), so the session's seq still advances past it
    /// instead of every later event waiting behind the hole.
    /// </summary>
    public static LocalEvent Read(JsonElement e)
    {
        var sessionId = e.Str("session_id");
        var seq = e.Long("seq");
        var at = e.Long("at");
        var type = e.Str("type");
        ValueList<string> path;
        try { path = e.Has("agent_path", out _) ? e.Strings("agent_path") : MainPath; }
        catch (WireFormatException) { path = MainPath; }
        LocalEventBody body;
        try
        {
            body = LocalEventBody.Read(e);
        }
        catch (Exception error) when (LocalWireErrors.IsDecodeError(error))
        {
            LocalProtocolDiagnostics.UndecodableEvent(type, sessionId, seq, error);
            body = new LocalEventBody.Unknown(type) { Undecodable = true };
        }
        return new(sessionId, seq, at, path, body);
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        WriteMembers(w);
        w.WriteEndObject();
    }

    internal void WriteMembers(Utf8JsonWriter w)
    {
        w.WriteString("session_id", SessionId);
        w.WriteNumber("seq", Seq);
        w.WriteNumber("at", At);
        w.Strings("agent_path", AgentPath);
        Body.WriteMembers(w);
    }
}

/// <summary>The files and mentions sent with a message.</summary>
public sealed record LocalMessageExtras(ValueList<LocalAttachment> Attachments, ValueList<LocalMention> Mentions)
{
    public static readonly LocalMessageExtras None = new(ValueList<LocalAttachment>.Empty, ValueList<LocalMention>.Empty);

    public LocalMessageExtras() : this(ValueList<LocalAttachment>.Empty, ValueList<LocalMention>.Empty) { }

    public bool IsEmpty => Attachments.IsEmpty && Mentions.IsEmpty;
}

/// <summary>The body of an event, tagged by <c>type</c>. An unknown type is kept so seqs stay contiguous.</summary>
public abstract record LocalEventBody
{
    public abstract string Type { get; }

    /// <summary>Enum words this client did not know when it read the body (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    /// <summary>The turn the body belongs to, for the bodies that carry one.</summary>
    public virtual string? TurnId => null;

    internal abstract void WriteFields(Utf8JsonWriter w);

    internal void WriteMembers(Utf8JsonWriter w)
    {
        w.WriteString("type", Type);
        WriteFields(w);
    }

    public sealed record Message(LocalMessageSource Source, string Text, LocalMessageExtras Extras) : LocalEventBody
    {
        public Message(LocalMessageSource source, string text) : this(source, text, LocalMessageExtras.None) { }
        public override string Type => "message";
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.Obj("source", Source);
            w.WriteString("text", Text);
            // Both are omitted when empty, as the daemon does.
            w.NonEmptyList("attachments", Extras.Attachments);
            w.NonEmptyList("mentions", Extras.Mentions);
        }
    }

    public sealed record TurnStarted(string Turn) : LocalEventBody
    {
        public override string Type => "turn_started";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) => w.WriteString("turn_id", Turn);
    }

    /// <summary>Complete assistant text of one step. Live deltas are not events.</summary>
    public sealed record AssistantText(string Turn, string Text) : LocalEventBody
    {
        public override string Type => "assistant_text";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("turn_id", Turn); w.WriteString("text", Text); }
    }

    /// <remarks>
    /// The daemon's <c>field</c> and <c>replay</c> (the provider field and opaque blocks it replays to the
    /// model) are not read: clients are told to ignore them, and this client never writes an event back to
    /// the daemon, so keeping <c>replay</c> (large thinking blocks) would only cost memory.
    /// </remarks>
    public sealed record Reasoning(string Turn, string Text) : LocalEventBody
    {
        public override string Type => "reasoning";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("turn_id", Turn); w.WriteString("text", Text); }
    }

    public sealed record ToolCall(string Turn, string CallId, string Name, JsonValue Arguments) : LocalEventBody
    {
        public override string Type => "tool_call";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.WriteString("turn_id", Turn);
            w.WriteString("call_id", CallId);
            w.WriteString("name", Name);
            w.Json("arguments", Arguments);
        }
    }

    /// <summary><c>Output</c> is what the model sees; <c>Detail</c> holds structured extras for clients (a diff, a task id).</summary>
    public sealed record ToolResult(string Turn, string CallId, LocalToolStatus Status, string Output, JsonValue? Detail) : LocalEventBody
    {
        public override string Type => "tool_result";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.WriteString("turn_id", Turn);
            w.WriteString("call_id", CallId);
            w.Enum("status", Status, UnknownEnumNames);
            w.WriteString("output", Output);
            w.Opt("detail", Detail);
        }
    }

    public sealed record ToolStarted(string Turn, string CallId) : LocalEventBody
    {
        public override string Type => "tool_started";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("turn_id", Turn); w.WriteString("call_id", CallId); }
    }

    public sealed record ApprovalRequested(string Turn, LocalApproval Approval) : LocalEventBody
    {
        public override string Type => "approval_requested";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("turn_id", Turn); w.Obj("approval", Approval); }
    }

    public sealed record ApprovalResolved(string ApprovalId, LocalDecision Decision, LocalMessageSource? By) : LocalEventBody
    {
        /// <summary>What the person wrote when rejecting; the model receives it as the tool result. Null when none.</summary>
        public string? Feedback { get; init; }
        public override string Type => "approval_resolved";
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.WriteString("approval_id", ApprovalId);
            w.Enum("decision", Decision, UnknownEnumNames);
            // `by` has no skip_serializing_if: serde writes null for None.
            w.WritePropertyName("by");
            if (By is null) w.WriteNullValue(); else By.Write(w);
            w.Opt("feedback", Feedback);
        }
    }

    /// <summary>The pinned task list of the running turn; each update replaces the previous one.</summary>
    public sealed record Todo(string Turn, ValueList<LocalTodoItem> Items) : LocalEventBody
    {
        public override string Type => "todo";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("turn_id", Turn); w.List("items", Items); }
    }

    /// <summary>History before <c>ThroughSeq</c> was replaced, for the model, by <c>Summary</c>.</summary>
    public sealed record Compacted(long ThroughSeq, string Summary) : LocalEventBody
    {
        public override string Type => "compacted";
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteNumber("through_seq", ThroughSeq); w.WriteString("summary", Summary); }
    }

    /// <summary><c>sessions.rewind</c>: every event after <c>ThroughSeq</c> and before this one is no longer in effect.</summary>
    public sealed record Rewound(long ThroughSeq) : LocalEventBody
    {
        public override string Type => "rewound";
        internal override void WriteFields(Utf8JsonWriter w) => w.WriteNumber("through_seq", ThroughSeq);
    }

    /// <summary>Files went back with a rewind; written after the files, so the report says what really happened.</summary>
    public sealed record FilesRestored(LocalFilesRestored Restored) : LocalEventBody
    {
        public override string Type => "files_restored";
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.WriteString("restore_id", Restored.RestoreId);
            w.WriteNumber("through_seq", Restored.ThroughSeq);
            w.WriteBoolean("conversation", Restored.Conversation);
            w.Obj("report", Restored.Report);
        }
    }

    public sealed record TaskNote(string TaskId, string Text) : LocalEventBody
    {
        public override string Type => "task_note";
        internal override void WriteFields(Utf8JsonWriter w) { w.WriteString("task_id", TaskId); w.WriteString("text", Text); }
    }

    public sealed record TurnFinished(string Turn, LocalTurnOutcome Outcome, LocalWrapUp? WrapUp, LocalUsage Usage) : LocalEventBody
    {
        public override string Type => "turn_finished";
        public override string? TurnId => Turn;
        internal override void WriteFields(Utf8JsonWriter w)
        {
            w.WriteString("turn_id", Turn);
            w.Enum("outcome", Outcome, UnknownEnumNames);
            w.OptObj("wrap_up", WrapUp);
            w.Obj("usage", Usage);
        }
    }

    public sealed record Error(string MessageText) : LocalEventBody
    {
        public override string Type => "error";
        internal override void WriteFields(Utf8JsonWriter w) => w.WriteString("message", MessageText);
    }

    /// <summary>An event type this client does not know, or a known type whose body could not be decoded.</summary>
    public sealed record Unknown(string UnknownType) : LocalEventBody
    {
        /// <summary>True when the type is known but its body was malformed (see <see cref="LocalEvent.Read"/>).</summary>
        public bool Undecodable { get; init; }
        public override string Type => UnknownType;
        internal override void WriteFields(Utf8JsonWriter w) { }
    }

    public static LocalEventBody Read(JsonElement e)
    {
        var type = e.Str("type");
        var names = new WireEnumNames.Builder();
        LocalEventBody body = type switch
        {
            "message" => new Message(e.Obj<LocalMessageSource>("source"), e.Str("text"),
                new LocalMessageExtras(e.ListOr("attachments", LocalAttachment.Read), e.ListOr("mentions", LocalMention.Read))),
            "turn_started" => new TurnStarted(e.Str("turn_id")),
            "assistant_text" => new AssistantText(e.Str("turn_id"), e.Str("text")),
            "reasoning" => new Reasoning(e.Str("turn_id"), e.Str("text")),
            "tool_call" => new ToolCall(e.Str("turn_id"), e.Str("call_id"), e.Str("name"), e.OptJson("arguments") ?? JsonValue.Null),
            "tool_result" => new ToolResult(e.Str("turn_id"), e.Str("call_id"), e.Enum<LocalToolStatus>("status", names), e.Str("output"), e.OptJson("detail")),
            "tool_started" => new ToolStarted(e.Str("turn_id"), e.Str("call_id")),
            "approval_requested" => new ApprovalRequested(e.Str("turn_id"), e.Obj<LocalApproval>("approval")),
            "approval_resolved" => new ApprovalResolved(e.Str("approval_id"), e.Enum<LocalDecision>("decision", names), e.OptObj<LocalMessageSource>("by"))
            {
                Feedback = e.OptStr("feedback"),
            },
            "todo" => new Todo(e.Str("turn_id"), e.List("items", LocalTodoItem.Read)),
            "compacted" => new Compacted(e.Long("through_seq"), e.Str("summary")),
            "rewound" => new Rewound(e.Long("through_seq")),
            "files_restored" => new FilesRestored(new LocalFilesRestored(e.Str("restore_id"), e.Long("through_seq"), e.BoolOr("conversation", false),
                e.Obj<LocalFileRestoreReport>("report"))),
            "task_note" => new TaskNote(e.Str("task_id"), e.Str("text")),
            "turn_finished" => new TurnFinished(e.Str("turn_id"), e.Enum<LocalTurnOutcome>("outcome", names), e.OptObj<LocalWrapUp>("wrap_up"), e.Obj<LocalUsage>("usage")),
            "error" => new Error(e.Str("message")),
            _ => new Unknown(type),
        };
        return names.Build() is { } unknown ? body with { UnknownEnumNames = unknown } : body;
    }
}

/// <summary>A tool call waiting for the person's answer.</summary>
public sealed record LocalApproval(string Id, string CallId, string Tool, string Summary, string Subject,
    string? Diff = null, string? GrantPattern = null, bool LocalOnly = false) : IWire<LocalApproval>
{
    /// <summary>
    /// The call runs without a sandbox (shell commands on Windows), so it is approved each time and
    /// never granted. Additive on the wire: absent when false.
    /// </summary>
    public bool Unsandboxed { get; init; }

    public static LocalApproval Read(JsonElement e) => new(e.Str("id"), e.Str("call_id"), e.Str("tool"), e.Str("summary"), e.Str("subject"),
        e.OptStr("diff"), e.OptStr("grant_pattern"), e.BoolOr("local_only", false)) { Unsandboxed = e.BoolOr("unsandboxed", false) };

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.WriteString("call_id", CallId);
        w.WriteString("tool", Tool);
        w.WriteString("summary", Summary);
        w.WriteString("subject", Subject);
        w.Opt("diff", Diff);
        w.Opt("grant_pattern", GrantPattern);
        w.WriteBoolean("local_only", LocalOnly);
        if (Unsandboxed) w.WriteBoolean("unsandboxed", true);
        w.WriteEndObject();
    }
}

public sealed record LocalTodoItem(string Content, LocalTodoStatus Status) : IWire<LocalTodoItem>
{
    /// <summary>Enum words this client did not know when it read the item (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalTodoItem Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Str("content"), e.Enum<LocalTodoStatus>("status", names)) { UnknownEnumNames = names.Build() };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("content", Content);
        w.Enum("status", Status, UnknownEnumNames);
        w.WriteEndObject();
    }
}

/// <summary>What a finished turn leaves for the person: a recap, an optional question and suggested replies.</summary>
public sealed record LocalWrapUp(string Recap, string? Ask, ValueList<string> Actions) : IWire<LocalWrapUp>
{
    public LocalWrapUp(string recap, string? ask = null) : this(recap, ask, ValueList<string>.Empty) { }

    public static LocalWrapUp Read(JsonElement e) => new(e.Str("recap"), e.OptStr("ask"), e.StringsOr("actions"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("recap", Recap);
        w.Opt("ask", Ask);
        w.Strings("actions", Actions);
        w.WriteEndObject();
    }
}

public sealed record LocalUsage(long InputTokens = 0, long OutputTokens = 0, long CachedTokens = 0) : IWire<LocalUsage>
{
    public static LocalUsage Read(JsonElement e) => new(e.LongOr("input_tokens", 0), e.LongOr("output_tokens", 0), e.LongOr("cached_tokens", 0));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteNumber("input_tokens", InputTokens);
        w.WriteNumber("output_tokens", OutputTokens);
        w.WriteNumber("cached_tokens", CachedTokens);
        w.WriteEndObject();
    }
}

/// <summary>Live text of a running step (<c>stream.delta</c>). Not an event: never stored.</summary>
public sealed record LocalStreamDelta(string SessionId, string TurnId, ValueList<string> AgentPath, LocalStreamChannel Channel, string Text)
    : IWire<LocalStreamDelta>
{
    public LocalStreamDelta(string sessionId, string turnId, string text, LocalStreamChannel channel = LocalStreamChannel.Text)
        : this(sessionId, turnId, LocalEvent.MainPath, channel, text) { }

    /// <summary>Enum words this client did not know when it read the delta (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalStreamDelta Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Str("session_id"), e.Str("turn_id"),
            e.Has("agent_path", out _) ? e.Strings("agent_path") : LocalEvent.MainPath, e.EnumOr("channel", LocalStreamChannel.Text, names), e.Str("text"))
        {
            UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteString("turn_id", TurnId);
        w.Strings("agent_path", AgentPath);
        w.Enum("channel", Channel, UnknownEnumNames);
        w.WriteString("text", Text);
        w.WriteEndObject();
    }
}

// MARK: - method.rs

public static class LocalMethod
{
    public const string Hello = "hello";
    public const string SessionsList = "sessions.list";
    public const string SessionsCreate = "sessions.create";
    public const string SessionsGet = "sessions.get";
    public const string SessionsSend = "sessions.send";
    public const string SessionsInterrupt = "sessions.interrupt";
    public const string SessionsArchive = "sessions.archive";
    public const string SessionsUpdate = "sessions.update";
    public const string EventsSubscribe = "events.subscribe";
    public const string EventsList = "events.list";
    public const string ApprovalsRespond = "approvals.respond";
    public const string ChromeStatus = "chrome.status";
    public const string ChromeConnect = "chrome.connect";
    public const string TasksList = "tasks.list";
    public const string TasksGet = "tasks.get";
    public const string TasksStop = "tasks.stop";
    public const string TasksStopSession = "tasks.stop_session";
    public const string TasksRestart = "tasks.restart";
    public const string TasksTail = "tasks.tail";
    public const string TasksPin = "tasks.pin";
    public const string GrantsList = "grants.list";
    public const string GrantsRevoke = "grants.revoke";
    public const string ProvidersRegister = "providers.register";

    // Composer protocol (docs/local-daemon/composer-protocol.md).
    public const string FilesSearch = "files.search";
    public const string CommandsList = "commands.list";
    public const string CommandsExpand = "commands.expand";
    public const string SessionsFork = "sessions.fork";
    public const string SessionsSide = "sessions.side";
    public const string SessionsCompact = "sessions.compact";
    public const string SessionsRewind = "sessions.rewind";
    public const string InboxList = "inbox.list";
    public const string InboxCancel = "inbox.cancel";
    public const string InboxPromote = "inbox.promote";

    // Rewinding files, importing conversations and scheduled tasks.
    public const string SessionsRewindPreview = "sessions.rewind_preview";
    public const string SessionsImportScan = "sessions.import_scan";
    public const string SessionsImport = "sessions.import";
    public const string SchedulesList = "schedules.list";
    public const string SchedulesSave = "schedules.save";
    public const string SchedulesDelete = "schedules.delete";
    public const string SchedulesRun = "schedules.run";

    // Session options, environments, accounts and model providers.
    public const string ModelsList = "models.list";
    public const string EnvStatus = "env.status";
    public const string EnvMerge = "env.merge";
    public const string AccountStatus = "account.status";
    public const string AccountSetDefaultEnv = "account.set_default_env";
    public const string AccountClearDefaultEnv = "account.clear_default_env";
    public const string ProvidersSave = "providers.save";
    public const string ProvidersRemove = "providers.remove";
    public const string ProvidersTest = "providers.test";

    /// <summary>
    /// Every client → daemon method of d1v-proto's method.rs, in its order (the list a current d1vd sends,
    /// sorted, as <c>hello.methods</c>). Kept complete so a test can compare it with the daemon's list.
    /// </summary>
    public static readonly IReadOnlyList<string> All =
    [
        Hello, SessionsList, SessionsCreate, SessionsGet, SessionsSend, SessionsInterrupt, SessionsArchive, SessionsUpdate,
        EventsSubscribe, EventsList, ApprovalsRespond, SchedulesList, SchedulesSave, SchedulesDelete, SchedulesRun, TasksList, TasksGet, TasksStop, TasksStopSession, TasksRestart, TasksTail,
        TasksPin, GrantsList, GrantsRevoke, ProvidersRegister, ChromeStatus, ChromeConnect, ModelsList, EnvStatus, EnvMerge, AccountSetDefaultEnv,
        AccountClearDefaultEnv, AccountStatus, ProvidersSave, ProvidersRemove, ProvidersTest, FilesSearch, CommandsList,
        CommandsExpand, SessionsFork, SessionsSide, SessionsCompact, SessionsRewind, SessionsRewindPreview, InboxList, InboxCancel, InboxPromote, SessionsImportScan, SessionsImport,
            ];
}

public static class LocalNotificationMethod
{
    public const string Event = "event";
    public const string StreamDelta = "stream.delta";
    public const string SessionChanged = "session.changed";
    public const string TaskChanged = "task.changed";
    public const string InboxChanged = "inbox.changed";
    public const string SchedulesChanged = "schedules.changed";
}

public static class LocalProviderMethod
{
    /// <summary>Daemon → client request: run a tool of a registered provider.</summary>
    public const string Call = "provider.call";
}

public sealed record LocalHelloParams(string ClientVersion, int Protocol = LocalProtocolVersion.Version, string Client = "app") : IWire<LocalHelloParams>
{
    public static LocalHelloParams Read(JsonElement e) => new(e.Str("client_version"), (int)e.Long("protocol"), e.Str("client"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteNumber("protocol", Protocol);
        w.WriteString("client", Client);
        w.WriteString("client_version", ClientVersion);
        w.WriteEndObject();
    }
}

/// <param name="Methods">
/// Every method the daemon dispatches, sorted (d1v-proto <c>HelloResult.methods</c>). Null when the daemon
/// predates the field, or sent something that is not a list of strings: then only <c>method_not_found</c>
/// tells what is missing.
/// </param>
public sealed record LocalHelloResult(int Protocol, string DaemonVersion, long Pid, ValueList<string>? Methods = null) : IWire<LocalHelloResult>
{
    public static LocalHelloResult Read(JsonElement e) =>
        new((int)e.Long("protocol"), e.Str("daemon_version"), e.Long("pid"), ReadMethods(e));

    /// <summary>Tolerant: a malformed list never fails the handshake, it reads as absent.</summary>
    private static ValueList<string>? ReadMethods(JsonElement e)
    {
        if (!e.Has("methods", out var v) || v.ValueKind != JsonValueKind.Array) return null;
        var names = new List<string>(v.GetArrayLength());
        foreach (var item in v.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String) return null;
            names.Add(item.GetString()!);
        }
        return names.ToValueList();
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteNumber("protocol", Protocol);
        w.WriteString("daemon_version", DaemonVersion);
        w.WriteNumber("pid", Pid);
        if (Methods is not null)
        {
            w.WritePropertyName("methods");
            w.WriteStartArray();
            foreach (var name in Methods) w.WriteStringValue(name);
            w.WriteEndArray();
        }
        w.WriteEndObject();
    }
}

public sealed record LocalSessionsListParams(bool IncludeArchived = false) : IWire<LocalSessionsListParams>
{
    public static LocalSessionsListParams Read(JsonElement e) => new(e.BoolOr("include_archived", false));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteBoolean("include_archived", IncludeArchived); w.WriteEndObject(); }
}

public sealed record LocalSessionsListResult(ValueList<LocalSessionInfo> Sessions) : IWire<LocalSessionsListResult>
{
    public static LocalSessionsListResult Read(JsonElement e) => new(e.List("sessions", LocalSessionInfo.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("sessions", Sessions); w.WriteEndObject(); }
}

public sealed record LocalSessionsCreateParams : IWire<LocalSessionsCreateParams>
{
    public required string Cwd { get; init; }
    public string? Title { get; init; }
    public LocalPermissionPreset Preset { get; init; } = LocalPermissionPreset.Ask;
    public LocalEngine Engine { get; init; } = LocalEngine.Native;
    public string? Provider { get; init; }
    public string? Model { get; init; }
    public LocalEffort? Effort { get; init; }
    /// <summary>Sent only when true, so an older daemon sees the same request as before.</summary>
    public bool? Worktree { get; init; }
    public string? ReportTo { get; init; }

    public static LocalSessionsCreateParams Read(JsonElement e) => new()
    {
        Cwd = e.Str("cwd"),
        Title = e.OptStr("title"),
        Preset = e.EnumOr("preset", LocalPermissionPreset.Ask),
        Engine = e.EnumOr("engine", LocalEngine.Native),
        Provider = e.OptStr("provider"),
        Model = e.OptStr("model"),
        Effort = e.OptEnum<LocalEffort>("effort"),
        Worktree = e.OptBool("worktree"),
        ReportTo = e.OptStr("report_to"),
    };

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("cwd", Cwd);
        w.Opt("title", Title);
        w.Enum("preset", Preset);
        w.Enum("engine", Engine);
        w.Opt("provider", Provider);
        w.Opt("model", Model);
        w.OptEnum("effort", Effort);
        if (Worktree == true) w.WriteBoolean("worktree", true);
        w.Opt("report_to", ReportTo);
        w.WriteEndObject();
    }
}

public sealed record LocalSessionRef(string SessionId) : IWire<LocalSessionRef>
{
    public static LocalSessionRef Read(JsonElement e) => new(e.Str("session_id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("session_id", SessionId); w.WriteEndObject(); }
}

public sealed record LocalSessionsGetResult(LocalSessionInfo Session, string LiveText = "") : IWire<LocalSessionsGetResult>
{
    public static LocalSessionsGetResult Read(JsonElement e) => new(e.Obj<LocalSessionInfo>("session"), e.StrOr("live_text", ""));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Obj("session", Session); w.WriteString("live_text", LiveText); w.WriteEndObject(); }
}

public sealed record LocalSessionsSendParams : IWire<LocalSessionsSendParams>
{
    public LocalModelDefault? Target { get; init; }
    public required string SessionId { get; init; }
    public string Text { get; init; } = "";
    public LocalDelivery Delivery { get; init; } = LocalDelivery.Queue;
    public ValueList<LocalAttachment> Attachments { get; init; } = ValueList<LocalAttachment>.Empty;
    public ValueList<LocalMention> Mentions { get; init; } = ValueList<LocalMention>.Empty;

    public LocalSessionsSendParams() { }

    [System.Diagnostics.CodeAnalysis.SetsRequiredMembers]
    public LocalSessionsSendParams(string sessionId, string text, LocalDelivery delivery = LocalDelivery.Queue,
        ValueList<LocalAttachment>? attachments = null, ValueList<LocalMention>? mentions = null)
    {
        SessionId = sessionId;
        Text = text;
        Delivery = delivery;
        Attachments = attachments ?? ValueList<LocalAttachment>.Empty;
        Mentions = mentions ?? ValueList<LocalMention>.Empty;
    }

    public static LocalSessionsSendParams Read(JsonElement e) => new(e.Str("session_id"), e.StrOr("text", ""),
        e.EnumOr("delivery", LocalDelivery.Queue), e.ListOr("attachments", LocalAttachment.Read), e.ListOr("mentions", LocalMention.Read))
        { Target = e.OptObj<LocalModelDefault>("target") };

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteString("text", Text);
        w.Enum("delivery", Delivery);
        w.OptObj("target", Target);
        // Omitted when empty, so an older daemon sees the same request as before.
        w.NonEmptyList("attachments", Attachments);
        w.NonEmptyList("mentions", Mentions);
        w.WriteEndObject();
    }
}

/// <summary>Only the set fields are sent. <c>Provider = ""</c> goes back to D1V PAI.</summary>
public sealed record LocalSessionsUpdateParams(string SessionId, string? Title = null, LocalPermissionPreset? Preset = null, string? Provider = null,
    string? Model = null, string? Emoji = null, LocalEffort? Effort = null, bool? Plan = null) : IWire<LocalSessionsUpdateParams>
{
    public static LocalSessionsUpdateParams Read(JsonElement e) => new(e.Str("session_id"), e.OptStr("title"), e.OptEnum<LocalPermissionPreset>("preset"),
        e.OptStr("provider"), e.OptStr("model"), e.OptStr("emoji"), e.OptEnum<LocalEffort>("effort"),
        e.TryGetProperty("plan", out var plan) && plan.ValueKind is JsonValueKind.True or JsonValueKind.False ? plan.GetBoolean() : null);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.Opt("title", Title);
        w.OptEnum("preset", Preset);
        w.Opt("provider", Provider);
        w.Opt("model", Model);
        w.Opt("emoji", Emoji);
        w.OptEnum("effort", Effort);
        if (Plan is { } plan) w.WriteBoolean("plan", plan);
        w.WriteEndObject();
    }
}

public sealed record LocalEventsSubscribeParams(string? SessionId = null, long AfterSeq = 0) : IWire<LocalEventsSubscribeParams>
{
    public static LocalEventsSubscribeParams Read(JsonElement e) => new(e.OptStr("session_id"), e.LongOr("after_seq", 0));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Opt("session_id", SessionId); w.WriteNumber("after_seq", AfterSeq); w.WriteEndObject(); }
}

public sealed record LocalEventsListParams(string SessionId, long AfterSeq = 0, int Limit = 500, long? BeforeSeq = null) : IWire<LocalEventsListParams>
{
    public static LocalEventsListParams Read(JsonElement e) => new(e.Str("session_id"), e.LongOr("after_seq", 0), (int)e.LongOr("limit", 500),
        e.TryGetProperty("before_seq", out var before) && before.ValueKind == JsonValueKind.Number ? before.GetInt64() : null);
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteNumber("after_seq", AfterSeq);
        // Instead of after_seq: the latest events before this seq, from the start of a turn.
        if (BeforeSeq is { } before) w.WriteNumber("before_seq", before);
        w.WriteNumber("limit", Limit);
        w.WriteEndObject();
    }
}

public sealed record LocalEventsListResult(ValueList<LocalEvent> Events, bool HasMore) : IWire<LocalEventsListResult>
{
    /// <summary>
    /// Each event is read on its own: one with a malformed body reads as <see cref="LocalEventBody.Unknown"/>, and
    /// one whose envelope is unreadable (no seq) is left out, so one bad event never fails the whole page.
    /// </summary>
    public static LocalEventsListResult Read(JsonElement e)
    {
        var events = e.Member("events");
        if (events.ValueKind != JsonValueKind.Array) throw new WireFormatException("\"events\" is not an array");
        var list = new List<LocalEvent>(events.GetArrayLength());
        foreach (var item in events.EnumerateArray())
        {
            try { list.Add(LocalEvent.Read(item)); }
            catch (Exception error) when (LocalWireErrors.IsDecodeError(error))
            {
                LocalProtocolDiagnostics.UndecodableEvent(null, null, null, error);
            }
        }
        return new(list.ToValueList(), e.BoolOr("has_more", false));
    }
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("events", Events); w.WriteBoolean("has_more", HasMore); w.WriteEndObject(); }
}

/// <summary>The feedback goes with a rejection; it is trimmed and left out when blank.</summary>
public sealed record LocalApprovalsRespondParams(string SessionId, string ApprovalId, LocalDecision Decision, string? Feedback = null)
    : IWire<LocalApprovalsRespondParams>
{
    public string? TrimmedFeedback => Feedback?.Trim() is { Length: > 0 } t ? t : null;

    public static LocalApprovalsRespondParams Read(JsonElement e) =>
        new(e.Str("session_id"), e.Str("approval_id"), e.Enum<LocalDecision>("decision"), e.OptStr("feedback")?.Trim() is { Length: > 0 } f ? f : null);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteString("approval_id", ApprovalId);
        w.Enum("decision", Decision);
        w.Opt("feedback", TrimmedFeedback);
        w.WriteEndObject();
    }
}

public sealed record LocalTasksListParams(string? SessionId = null, LocalTaskKind? Kind = null, LocalTaskState? State = null, bool IncludeFinished = false)
    : IWire<LocalTasksListParams>
{
    public static LocalTasksListParams Read(JsonElement e) => new(e.OptStr("session_id"), e.OptEnum<LocalTaskKind>("kind"),
        e.OptEnum<LocalTaskState>("state"), e.BoolOr("include_finished", false));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Opt("session_id", SessionId);
        w.OptEnum("kind", Kind);
        w.OptEnum("state", State);
        w.WriteBoolean("include_finished", IncludeFinished);
        w.WriteEndObject();
    }
}

public sealed record LocalTasksListResult(ValueList<LocalTaskInfo> Tasks) : IWire<LocalTasksListResult>
{
    public static LocalTasksListResult Read(JsonElement e) => new(e.List("tasks", LocalTaskInfo.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("tasks", Tasks); w.WriteEndObject(); }
}

public sealed record LocalTaskRef(string TaskId) : IWire<LocalTaskRef>
{
    public static LocalTaskRef Read(JsonElement e) => new(e.Str("task_id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("task_id", TaskId); w.WriteEndObject(); }
}

public sealed record LocalTasksTailParams(string TaskId, long? Offset = null, int MaxBytes = 64 * 1024) : IWire<LocalTasksTailParams>
{
    public static LocalTasksTailParams Read(JsonElement e) => new(e.Str("task_id"), e.OptLong("offset"), (int)e.LongOr("max_bytes", 64 * 1024));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("task_id", TaskId);
        w.Opt("offset", Offset);
        w.WriteNumber("max_bytes", MaxBytes);
        w.WriteEndObject();
    }
}

public sealed record LocalTasksTailResult(string Text, long NextOffset) : IWire<LocalTasksTailResult>
{
    public static LocalTasksTailResult Read(JsonElement e) => new(e.Str("text"), e.Long("next_offset"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("text", Text); w.WriteNumber("next_offset", NextOffset); w.WriteEndObject(); }
}

public sealed record LocalTasksPinParams(string TaskId, bool Pinned) : IWire<LocalTasksPinParams>
{
    public static LocalTasksPinParams Read(JsonElement e) => new(e.Str("task_id"), e.Bool("pinned"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("task_id", TaskId); w.WriteBoolean("pinned", Pinned); w.WriteEndObject(); }
}

public sealed record LocalGrantsListResult(ValueList<LocalGrant> Grants) : IWire<LocalGrantsListResult>
{
    public static LocalGrantsListResult Read(JsonElement e) => new(e.List("grants", LocalGrant.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("grants", Grants); w.WriteEndObject(); }
}

public sealed record LocalGrantsRevokeParams(string GrantId) : IWire<LocalGrantsRevokeParams>
{
    public static LocalGrantsRevokeParams Read(JsonElement e) => new(e.Str("grant_id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("grant_id", GrantId); w.WriteEndObject(); }
}

public sealed record LocalToolDescriptor(string Name, string Description, JsonValue Parameters, bool ReadOnly = false) : IWire<LocalToolDescriptor>
{
    public static LocalToolDescriptor Read(JsonElement e) =>
        new(e.Str("name"), e.Str("description"), e.OptJson("parameters") ?? JsonValue.Null, e.BoolOr("read_only", false));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("name", Name);
        w.WriteString("description", Description);
        w.Json("parameters", Parameters);
        w.WriteBoolean("read_only", ReadOnly);
        w.WriteEndObject();
    }
}

/// <summary>Registers tools the app runs for the daemon (a capability provider).</summary>
public sealed record LocalProvidersRegisterParams(string Provider, ValueList<LocalToolDescriptor> Tools) : IWire<LocalProvidersRegisterParams>
{
    public static LocalProvidersRegisterParams Read(JsonElement e) => new(e.Str("provider"), e.List("tools", LocalToolDescriptor.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("provider", Provider); w.List("tools", Tools); w.WriteEndObject(); }
}

public sealed record LocalProviderCall(string SessionId, string Tool, JsonValue Arguments) : IWire<LocalProviderCall>
{
    public static LocalProviderCall Read(JsonElement e) => new(e.Str("session_id"), e.Str("tool"), e.OptJson("arguments") ?? JsonValue.Null);
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteString("tool", Tool);
        w.Json("arguments", Arguments);
        w.WriteEndObject();
    }
}

public sealed record LocalProviderResult(bool Ok, string Output, string? Image = null, string? ImageMime = null) : IWire<LocalProviderResult>
{
    public static LocalProviderResult Read(JsonElement e) => new(e.Bool("ok"), e.Str("output"), e.OptStr("image"), e.OptStr("image_mime"));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteBoolean("ok", Ok);
        w.WriteString("output", Output);
        w.Opt("image", Image);
        w.Opt("image_mime", ImageMime);
        w.WriteEndObject();
    }
}
