using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Mirrors d1v-proto/src/rewind.rs: `sessions.rewind` with files and `sessions.rewind_preview`. A
// daemon that predates them does not know the preview method and ignores `restore`.

/// <summary>What a rewind takes back.</summary>
public enum LocalRewindScope { Conversation, Files, Both, Unknown }

/// <summary><see cref="Delete"/>: the session created the file after the point, it goes to D1V's trash folder. <see cref="Recreate"/>: the session deleted it, it is written again.</summary>
public enum LocalFileRestoreAction { Restore, Delete, Recreate, Unknown }

/// <summary>Why a file is left as it is.</summary>
public enum LocalFileSkipReason { ChangedSince, ChangedBetween, SplitTurn, ContentMissing, OutsideRoot, Symlink, NotAFile, InUse, Failed, Unknown }

public static class LocalRewindScopes
{
    public static readonly IReadOnlyList<LocalRewindScope> All = [LocalRewindScope.Conversation, LocalRewindScope.Files, LocalRewindScope.Both];

    public static bool IncludesConversation(this LocalRewindScope scope) => scope != LocalRewindScope.Files;
    public static bool IncludesFiles(this LocalRewindScope scope) => scope is LocalRewindScope.Files or LocalRewindScope.Both;
}

public sealed record LocalSessionsRewindPreviewParams(string SessionId, long ThroughSeq) : IWire<LocalSessionsRewindPreviewParams>
{
    public static LocalSessionsRewindPreviewParams Read(JsonElement e) => new(e.Str("session_id"), e.Long("through_seq"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("session_id", SessionId);
        w.WriteNumber("through_seq", ThroughSeq);
        w.WriteEndObject();
    }
}

public sealed record LocalFileRestore(string Path, LocalFileRestoreAction Action) : IWire<LocalFileRestore>
{
    public static LocalFileRestore Read(JsonElement e) => new(e.Str("path"), e.Enum<LocalFileRestoreAction>("action"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("path", Path); w.Enum("action", Action); w.WriteEndObject(); }
}

/// <param name="Message">The system's error text, for <see cref="LocalFileSkipReason.Failed"/>.</param>
public sealed record LocalFileSkip(string Path, LocalFileSkipReason Reason, string? Message = null) : IWire<LocalFileSkip>
{
    public static LocalFileSkip Read(JsonElement e) => new(e.Str("path"), e.Enum<LocalFileSkipReason>("reason"), e.OptStr("message"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("path", Path);
        w.Enum("reason", Reason);
        w.Opt("message", Message);
        w.WriteEndObject();
    }
}

/// <summary>
/// What restoring files would do or did. The counts are of what ran after the point and can have
/// changed files without a record; those changes are never taken back.
/// </summary>
public sealed record LocalFileRestoreReport(ValueList<LocalFileRestore> Files, ValueList<LocalFileSkip> Skipped, int ShellCommands = 0,
    int BackgroundTasks = 0, int OtherTools = 0) : IWire<LocalFileRestoreReport>
{
    public static readonly LocalFileRestoreReport Empty = new(ValueList<LocalFileRestore>.Empty, ValueList<LocalFileSkip>.Empty);

    public int Count(LocalFileRestoreAction action) => Files.Count(f => f.Action == action);

    /// <summary>Nothing goes back and nothing is left alone: there is nothing to ask about.</summary>
    public bool TouchesNothing => Files.IsEmpty && Skipped.IsEmpty;

    public static LocalFileRestoreReport Read(JsonElement e) => new(e.ListOr("files", LocalFileRestore.Read), e.ListOr("skipped", LocalFileSkip.Read),
        (int)e.LongOr("shell_commands", 0), (int)e.LongOr("background_tasks", 0), (int)e.LongOr("other_tools", 0));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.List("files", Files);
        w.List("skipped", Skipped);
        w.WriteNumber("shell_commands", ShellCommands);
        w.WriteNumber("background_tasks", BackgroundTasks);
        w.WriteNumber("other_tools", OtherTools);
        w.WriteEndObject();
    }
}

/// <param name="Conversation">Whether the conversation has anything to rewind after the point.</param>
public sealed record LocalSessionsRewindPreview(long ThroughSeq, bool Conversation, LocalFileRestoreReport Files) : IWire<LocalSessionsRewindPreview>
{
    public static LocalSessionsRewindPreview Read(JsonElement e) =>
        new(e.Long("through_seq"), e.BoolOr("conversation", true), e.OptObj<LocalFileRestoreReport>("files") ?? LocalFileRestoreReport.Empty);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteNumber("through_seq", ThroughSeq);
        w.WriteBoolean("conversation", Conversation);
        w.Obj("files", Files);
        w.WriteEndObject();
    }
}

/// <summary><c>sessions.rewind</c>'s answer: the appended event's members, plus <c>files</c> when files were asked for.</summary>
/// <param name="Files">Null from a rewind of the conversation only, and from a daemon that ignored <c>restore</c>.</param>
public sealed record LocalSessionsRewindResult(LocalEvent Event, LocalFileRestoreReport? Files = null) : IWire<LocalSessionsRewindResult>
{
    public static LocalSessionsRewindResult Read(JsonElement e) => new(LocalEvent.Read(e), e.OptObj<LocalFileRestoreReport>("files"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        Event.WriteMembers(w);
        w.OptObj("files", Files);
        w.WriteEndObject();
    }
}

/// <summary>The <c>files_restored</c> event: files went back to how they were right after <see cref="ThroughSeq"/>.</summary>
/// <param name="Conversation">The conversation was rewound in the same step.</param>
public sealed record LocalFilesRestored(string RestoreId, long ThroughSeq, bool Conversation, LocalFileRestoreReport Report);
