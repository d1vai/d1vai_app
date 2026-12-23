using System.Text.Json;
using D1V.Core.Client;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Importing conversations from other coding agents on this computer (`sessions.import_scan`,
// `sessions.import`). A daemon that predates them answers `method_not_found`.

/// <summary>Another coding agent whose conversations the daemon can import.</summary>
public enum LocalImportSource { ClaudeCode, Codex, OpenCode, GeminiCli, CopilotCli, Pi, OhMyPi, ZCode, Unknown }

public enum LocalImportStatus { Created, Updated, Unchanged, Failed, Unknown }

public static class LocalImportSources
{
    /// <summary>
    /// The order they are shown in. A daemon that knows fewer answers an error for the rest, which
    /// the import dialog reads as "not installed".
    /// </summary>
    public static readonly IReadOnlyList<LocalImportSource> All =
    [
        LocalImportSource.ClaudeCode, LocalImportSource.Codex, LocalImportSource.OpenCode, LocalImportSource.GeminiCli,
        LocalImportSource.CopilotCli, LocalImportSource.Pi, LocalImportSource.OhMyPi, LocalImportSource.ZCode,
    ];

    /// <summary>The product's name (not translated).</summary>
    public static string Name(this LocalImportSource source) => source switch
    {
        LocalImportSource.ClaudeCode => "Claude Code",
        LocalImportSource.Codex => "Codex",
        LocalImportSource.OpenCode => "OpenCode",
        LocalImportSource.GeminiCli => "Gemini CLI",
        LocalImportSource.CopilotCli => "Copilot CLI",
        LocalImportSource.Pi => "Pi",
        LocalImportSource.OhMyPi => "Oh My Pi",
        LocalImportSource.ZCode => "ZCode",
        _ => "?",
    };
}

public sealed record LocalImportScanParams(LocalImportSource Source) : IWire<LocalImportScanParams>
{
    public static LocalImportScanParams Read(JsonElement e) => new(e.Enum<LocalImportSource>("source"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.Enum("source", Source); w.WriteEndObject(); }
}

public sealed record LocalImportScanResult(ValueList<LocalImportCandidate> Candidates) : IWire<LocalImportScanResult>
{
    public static LocalImportScanResult Read(JsonElement e) => new(e.List("candidates", LocalImportCandidate.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("candidates", Candidates); w.WriteEndObject(); }
}

/// <summary>One conversation of the source.</summary>
/// <param name="SessionId">The session an earlier import went into, while it exists.</param>
/// <param name="NewMessages">For an imported conversation: messages written at the source since (0: nothing new).</param>
public sealed record LocalImportCandidate(string SourceId, string Title, string Cwd, long UpdatedAt, string? SessionId = null, long? NewMessages = null)
    : IWire<LocalImportCandidate>
{
    public bool IsImported => SessionId is not null;
    public bool HasNew => NewMessages > 0;
    /// <summary>Not imported yet, or imported with something new since.</summary>
    public bool WantsImport => !IsImported || HasNew;

    public static LocalImportCandidate Read(JsonElement e) =>
        new(e.Str("source_id"), e.Str("title"), e.Str("cwd"), e.Long("updated_at"), e.OptStr("session_id"), e.OptLong("new_messages"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("source_id", SourceId);
        w.WriteString("title", Title);
        w.WriteString("cwd", Cwd);
        w.WriteNumber("updated_at", UpdatedAt);
        w.Opt("session_id", SessionId);
        if (NewMessages is { } n) w.WriteNumber("new_messages", n);
        w.WriteEndObject();
    }
}

public sealed record LocalSessionsImportParams(LocalImportSource Source, ValueList<string> SourceIds, string? Provider = null, string? Model = null,
    LocalEffort? Effort = null) : IWire<LocalSessionsImportParams>
{
    public static LocalSessionsImportParams Read(JsonElement e) =>
        new(e.Enum<LocalImportSource>("source"), e.Strings("source_ids"), e.OptStr("provider"), e.OptStr("model"), e.OptEnum<LocalEffort>("effort"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.Enum("source", Source);
        w.Strings("source_ids", SourceIds);
        w.Opt("provider", Provider);
        w.Opt("model", Model);
        w.OptEnum("effort", Effort);
        w.WriteEndObject();
    }
}

public sealed record LocalSessionsImportResult(ValueList<LocalImportOutcome> Results) : IWire<LocalSessionsImportResult>
{
    public static LocalSessionsImportResult Read(JsonElement e) => new(e.List("results", LocalImportOutcome.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("results", Results); w.WriteEndObject(); }
}

public sealed record LocalImportOutcome(string SourceId, LocalImportStatus Status, string? SessionId = null, long Messages = 0, string? Error = null)
    : IWire<LocalImportOutcome>
{
    public static LocalImportOutcome Read(JsonElement e) =>
        new(e.Str("source_id"), e.Enum<LocalImportStatus>("status"), e.OptStr("session_id"), e.LongOr("messages", 0), e.OptStr("error"));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("source_id", SourceId);
        w.Enum("status", Status);
        w.Opt("session_id", SessionId);
        w.WriteNumber("messages", Messages);
        w.Opt("error", Error);
        w.WriteEndObject();
    }
}

public static class LocalImportClient
{
    /// <summary>Listing reads hundreds of files: it gets longer than an ordinary call.</summary>
    public static async Task<ValueList<LocalImportCandidate>> ScanImportsAsync(this LocalClient client, LocalImportSource source) =>
        (await client.CallAsync<LocalImportScanParams, LocalImportScanResult>(LocalMethod.SessionsImportScan, new LocalImportScanParams(source),
            TimeSpan.FromSeconds(120)).ConfigureAwait(false)).Candidates;

    public static async Task<ValueList<LocalImportOutcome>> ImportSessionsAsync(this LocalClient client, LocalSessionsImportParams parameters) =>
        (await client.CallAsync<LocalSessionsImportParams, LocalSessionsImportResult>(LocalMethod.SessionsImport, parameters,
            TimeSpan.FromSeconds(300)).ConfigureAwait(false)).Results;
}
