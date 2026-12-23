using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Port of LocalComposerProtocol.swift: attachments and mentions, files.search, custom commands,
// sessions.fork / side / compact / rewind and the inbox. Everything is additive: a daemon that
// predates a method answers method_not_found and the composer hides the feature.

/// <summary>A file sent with a message. Only the path crosses the pipe: app and daemon share the machine.</summary>
public sealed record LocalAttachment(string Path, string Name, string? Mime = null, LocalAttachmentKind Kind = LocalAttachmentKind.File, long? Size = null)
    : IWire<LocalAttachment>
{
    /// <summary>At most this many attachments per message.</summary>
    public const int MaxCount = 10;
    /// <summary>Largest image or PDF the daemon accepts, after its copy.</summary>
    public const long MaxInlineBytes = 10 * 1024 * 1024;
    /// <summary>The image types the daemon gives to the model.</summary>
    public static readonly IReadOnlySet<string> ImageMimes = new HashSet<string> { "image/png", "image/jpeg", "image/gif", "image/webp" };

    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalAttachment Read(JsonElement e)
    {
        var path = e.Str("path");
        var names = new WireEnumNames.Builder();
        return new(path, e.OptStr("name") ?? PathText.LastComponent(path), e.OptStr("mime"), e.EnumOr("kind", LocalAttachmentKind.File, names), e.OptLong("size"))
        {
            UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("path", Path);
        w.WriteString("name", Name);
        w.Opt("mime", Mime);
        w.Enum("kind", Kind, UnknownEnumNames);
        w.Opt("size", Size);
        w.WriteEndObject();
    }
}

public enum LocalMentionKind { File, Session, Unknown }

/// <summary>
/// A file or session named with <c>@</c> in a message (tagged by <c>kind</c>). In a message event
/// the daemon adds what it resolved: a file's absolute path and whether it exists, a session's state.
/// </summary>
public sealed record LocalMention(LocalMentionKind Kind, string Value, string? Title = null, string? ResolvedPath = null, bool? Exists = null,
    LocalSessionState? State = null) : IWire<LocalMention>
{
    /// <summary>Relative to the session's folder, or absolute. Folders end with <c>/</c>.</summary>
    public static LocalMention File(string path, string? resolvedPath = null, bool? exists = null) =>
        new(LocalMentionKind.File, path, ResolvedPath: resolvedPath, Exists: exists);

    public static LocalMention Session(string sessionId, string? title = null, LocalSessionState? state = null) =>
        new(LocalMentionKind.Session, sessionId, title, State: state);

    public static LocalMention Unknown(string kind) => new(LocalMentionKind.Unknown, kind);

    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public string? FilePath => Kind == LocalMentionKind.File ? Value : null;
    public string? SessionId => Kind == LocalMentionKind.Session ? Value : null;

    /// <summary>The text the message holds for this mention, without the <c>@</c>.</summary>
    public string Label => Kind == LocalMentionKind.Session ? Title ?? Value : Value;

    public static LocalMention Read(JsonElement e)
    {
        var kind = e.Str("kind");
        return kind switch
        {
            "file" => File(e.Str("path"), e.OptStr("resolved_path"), e.OptBool("exists")),
            "session" => SessionMention(e),
            _ => Unknown(kind),
        };
    }

    private static LocalMention SessionMention(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return Session(e.Str("session_id"), e.OptStr("title"), e.OptEnum<LocalSessionState>("state", names)) with { UnknownEnumNames = names.Build() };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        switch (Kind)
        {
            case LocalMentionKind.File:
                w.WriteString("kind", "file");
                w.WriteString("path", Value);
                // Only the daemon fills these in; a client sends the path alone.
                w.Opt("resolved_path", ResolvedPath);
                w.Opt("exists", Exists);
                break;
            case LocalMentionKind.Session:
                w.WriteString("kind", "session");
                w.WriteString("session_id", Value);
                w.Opt("title", Title);
                w.OptEnum("state", State, UnknownEnumNames);
                break;
            default:
                w.WriteString("kind", Value);
                break;
        }
        w.WriteEndObject();
    }
}

// MARK: - files.search

/// <summary>An empty query lists the folder's top level; a query ending in <c>/</c> lists inside that folder.</summary>
public sealed record LocalFilesSearchParams(string Cwd, string Query, int? Limit = 50) : IWire<LocalFilesSearchParams>
{
    public static LocalFilesSearchParams Read(JsonElement e) => new(e.Str("cwd"), e.StrOr("query", ""), (int?)e.OptLong("limit"));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("cwd", Cwd);
        w.WriteString("query", Query);
        w.Opt("limit", Limit);
        w.WriteEndObject();
    }
}

/// <summary>One files.search hit: relative to the folder, <c>/</c>-separated, folders end with <c>/</c>.</summary>
public sealed record LocalFileHit(string Path, LocalFileHitKind Kind) : IWire<LocalFileHit>
{
    public string Id => Path;
    public bool IsDirectory => Kind == LocalFileHitKind.Dir || Path.EndsWith('/');

    /// <summary>The last path component, without a folder's trailing <c>/</c>.</summary>
    public string Name => PathText.LastComponent(Path.EndsWith('/') ? Path[..^1] : Path);

    /// <summary>The folder the hit is in ("" at the top level), with a trailing <c>/</c>.</summary>
    public string Parent
    {
        get
        {
            var trimmed = Path.EndsWith('/') ? Path[..^1] : Path;
            var parent = PathText.DeletingLastComponent(trimmed);
            return parent.Length == 0 ? "" : parent + "/";
        }
    }

    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalFileHit Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Str("path"), e.EnumOr("kind", LocalFileHitKind.File, names)) { UnknownEnumNames = names.Build() };
    }

    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("path", Path); w.Enum("kind", Kind, UnknownEnumNames); w.WriteEndObject(); }
}

public sealed record LocalFilesSearchResult(ValueList<LocalFileHit> Items, bool Truncated = false) : IWire<LocalFilesSearchResult>
{
    public static LocalFilesSearchResult Read(JsonElement e) => new(e.ListOr("items", LocalFileHit.Read), e.BoolOr("truncated", false));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("items", Items); w.WriteBoolean("truncated", Truncated); w.WriteEndObject(); }
}

// MARK: - Custom commands

public sealed record LocalCommandsListParams(string Cwd) : IWire<LocalCommandsListParams>
{
    public static LocalCommandsListParams Read(JsonElement e) => new(e.Str("cwd"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("cwd", Cwd); w.WriteEndObject(); }
}

/// <summary>A custom slash command from a Markdown file (<c>.d1v/commands</c>, <c>.claude/commands</c>, ...).</summary>
public sealed record LocalCustomCommand(string Name, string Description = "", string? ArgumentHint = null,
    LocalCommandSource Source = LocalCommandSource.Project, string? Path = null) : IWire<LocalCustomCommand>
{
    public string Id => Name;

    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalCustomCommand Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new(e.Str("name"), e.StrOr("description", ""), e.OptStr("argument_hint"),
            e.EnumOr("source", LocalCommandSource.Unknown, names), e.OptStr("path")) { UnknownEnumNames = names.Build() };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("name", Name);
        w.WriteString("description", Description);
        w.Opt("argument_hint", ArgumentHint);
        w.Enum("source", Source, UnknownEnumNames);
        w.Opt("path", Path);
        w.WriteEndObject();
    }
}

public sealed record LocalCommandsListResult(ValueList<LocalCustomCommand> Commands) : IWire<LocalCommandsListResult>
{
    public static LocalCommandsListResult Read(JsonElement e) => new(e.ListOr("commands", LocalCustomCommand.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("commands", Commands); w.WriteEndObject(); }
}

public sealed record LocalCommandsExpandParams(string Cwd, string Name, string Arguments) : IWire<LocalCommandsExpandParams>
{
    public static LocalCommandsExpandParams Read(JsonElement e) => new(e.Str("cwd"), e.Str("name"), e.StrOr("arguments", ""));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("cwd", Cwd);
        w.WriteString("name", Name);
        w.WriteString("arguments", Arguments);
        w.WriteEndObject();
    }
}

public sealed record LocalCommandsExpandResult(string Text) : IWire<LocalCommandsExpandResult>
{
    public static LocalCommandsExpandResult Read(JsonElement e) => new(e.Str("text"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("text", Text); w.WriteEndObject(); }
}

// MARK: - Fork, side questions, rewind

/// <summary>A new session in the same folder with the source's history; up to <c>ThroughSeq</c> when set.</summary>
public sealed record LocalSessionsForkParams(string SessionId, string? Title = null, long? ThroughSeq = null) : IWire<LocalSessionsForkParams>
{
    public static LocalSessionsForkParams Read(JsonElement e) => new(e.Str("session_id"), e.OptStr("title"), e.OptLong("through_seq"));
    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.Opt("title", Title);
        w.Opt("through_seq", ThroughSeq);
        w.WriteEndObject();
    }
}

/// <summary>A read-only side session seeded with the parent's context, which answers <c>Text</c>.</summary>
public sealed record LocalSessionsSideParams(string SessionId, string Text) : IWire<LocalSessionsSideParams>
{
    public static LocalSessionsSideParams Read(JsonElement e) => new(e.Str("session_id"), e.StrOr("text", ""));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("session_id", SessionId); w.WriteString("text", Text); w.WriteEndObject(); }
}

/// <summary>The conversation goes back to the state right after event <c>ThroughSeq</c>.</summary>
/// <param name="Restore">What goes back; null is the conversation only, the shape every daemon knows.</param>
public sealed record LocalSessionsRewindParams(string SessionId, long ThroughSeq, LocalRewindScope? Restore = null) : IWire<LocalSessionsRewindParams>
{
    public static LocalSessionsRewindParams Read(JsonElement e) => new(e.Str("session_id"), e.Long("through_seq"), e.OptEnum<LocalRewindScope>("restore"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteNumber("through_seq", ThroughSeq);
        w.OptEnum("restore", Restore);
        w.WriteEndObject();
    }
}

/// <summary>
/// What sessions.create / fork / side answer: the session, <c>{"session": …}</c>, or only
/// <c>{"session_id": …}</c> (the client then asks sessions.get).
/// </summary>
public sealed record LocalCreatedSession(LocalSessionInfo? Session, string? Reference) : IWire<LocalCreatedSession>
{
    public static LocalCreatedSession Read(JsonElement e)
    {
        if (e.Has("session", out var nested) && nested.ValueKind == JsonValueKind.Object) return new(LocalSessionInfo.Read(nested), null);
        if (e.Has("id", out _)) return new(LocalSessionInfo.Read(e), null);
        if (e.OptStr("session_id") is { } id) return new(null, id);
        throw new WireFormatException("expected a session or a session_id");
    }

    public void Write(Utf8JsonWriter w)
    {
        if (Session is not null) { Session.Write(w); return; }
        w.WriteStartObject();
        w.WriteString("session_id", Reference ?? "");
        w.WriteEndObject();
    }
}

// MARK: - Pending messages (inbox)

/// <summary>A message a session has not taken yet. Once a turn takes it, it arrives as a message event.</summary>
public sealed record LocalInboxEntry : IWire<LocalInboxEntry>
{
    public required string Id { get; init; }
    public string Text { get; init; } = "";
    public LocalDelivery Delivery { get; init; } = LocalDelivery.Queue;
    public LocalMessageSource Source { get; init; } = LocalMessageSource.User;
    public long CreatedAt { get; init; }
    public ValueList<LocalAttachment> Attachments { get; init; } = ValueList<LocalAttachment>.Empty;
    public ValueList<LocalMention> Mentions { get; init; } = ValueList<LocalMention>.Empty;

    public LocalMessageExtras Extras => new(Attachments, Mentions);

    /// <summary>Written by the person here or on another device, so shown and editable as theirs.</summary>
    public bool IsFromUser => Source.CanAuthorize;

    /// <summary>Enum words this client did not know when it read the value (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalInboxEntry Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new()
        {
            Id = e.Str("id"),
            Text = e.StrOr("text", ""),
            Delivery = e.EnumOr("delivery", LocalDelivery.Queue, names),
            Source = e.OptObj<LocalMessageSource>("source") ?? LocalMessageSource.User,
            CreatedAt = e.LongOr("created_at", 0),
            Attachments = e.ListOr("attachments", LocalAttachment.Read),
            Mentions = e.ListOr("mentions", LocalMention.Read),
            UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.WriteString("text", Text);
        w.Enum("delivery", Delivery, UnknownEnumNames);
        w.Obj("source", Source);
        w.WriteNumber("created_at", CreatedAt);
        w.NonEmptyList("attachments", Attachments);
        w.NonEmptyList("mentions", Mentions);
        w.WriteEndObject();
    }
}

public sealed record LocalInboxListResult(ValueList<LocalInboxEntry> Items) : IWire<LocalInboxListResult>
{
    public static LocalInboxListResult Read(JsonElement e) => new(e.ListOr("items", LocalInboxEntry.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("items", Items); w.WriteEndObject(); }
}

public sealed record LocalInboxItemRef(string SessionId, string Id) : IWire<LocalInboxItemRef>
{
    public static LocalInboxItemRef Read(JsonElement e) => new(e.Str("session_id"), e.Str("id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("session_id", SessionId); w.WriteString("id", Id); w.WriteEndObject(); }
}

/// <summary><c>inbox.changed</c>: a session's whole pending list after an item was added, taken, cancelled or promoted.</summary>
public sealed record LocalInboxChanged(string SessionId, ValueList<LocalInboxEntry> Items) : IWire<LocalInboxChanged>
{
    public static LocalInboxChanged Read(JsonElement e) => new(e.Str("session_id"), e.ListOr("items", LocalInboxEntry.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("session_id", SessionId); w.List("items", Items); w.WriteEndObject(); }
}

/// <summary>sessions.send result. Any reply counts as sent: <c>{}</c>, <c>null</c> or one with the id.</summary>
public sealed record LocalSessionsSendResult(string? InboxId = null) : IWire<LocalSessionsSendResult>
{
    public static LocalSessionsSendResult Read(JsonElement e) =>
        new(e.ValueKind == JsonValueKind.Object && e.Has("inbox_id", out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null);

    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Opt("inbox_id", InboxId); w.WriteEndObject(); }
}

/// <summary>Path helpers with the semantics of NSString's path methods, for <c>/</c>-separated paths.</summary>
public static class PathText
{
    public static string LastComponent(string path)
    {
        var trimmed = path.Length > 1 ? path.TrimEnd('/') : path;
        if (trimmed.Length == 0) return path.Length > 0 ? "/" : "";
        var index = trimmed.LastIndexOf('/');
        return index < 0 ? trimmed : trimmed[(index + 1)..] is { Length: > 0 } last ? last : "/";
    }

    public static string DeletingLastComponent(string path)
    {
        var trimmed = path.Length > 1 ? path.TrimEnd('/') : path;
        var index = trimmed.LastIndexOf('/');
        if (index < 0) return "";
        if (index == 0) return "/";
        return trimmed[..index];
    }
}
