using System.Text.RegularExpressions;

namespace D1V.Core.Transcript;

/// <summary>
/// A background task's result handed to the session that started it: a message whose text is a
/// <c>&lt;background-result&gt;…&lt;/background-result&gt;</c> envelope (port of LocalBackgroundResult.swift).
/// Parsing is lenient: name, task id and status come from the opening tag's attributes or child
/// elements; the body is the <c>&lt;result&gt;</c> / <c>&lt;output&gt;</c> element, else the rest.
/// </summary>
public sealed record LocalBackgroundResult(string? Name, string? TaskId, string? Status, string Body)
{
    internal const string Tag = "background-result";
    private static readonly string[] NameKeys = ["agent", "subagent", "agent_name", "name", "task_name", "title", "description"];
    private static readonly string[] TaskIdKeys = ["task_id", "task", "id"];
    private static readonly string[] StatusKeys = ["status", "state", "outcome"];
    private static readonly string[] BodyKeys = ["result", "output", "content", "body"];

    public LocalBackgroundResult(string body) : this(null, null, null, body) { }

    /// <summary>True when the text is an envelope (leading whitespace allowed).</summary>
    public static bool IsEnvelope(string text)
    {
        var trimmed = text.AsSpan().TrimStart();
        if (!trimmed.StartsWith("<" + Tag, StringComparison.Ordinal)) return false;
        if (trimmed.Length == Tag.Length + 1) return false;
        var next = trimmed[Tag.Length + 1];
        return next == '>' || next == '/' || char.IsWhiteSpace(next);
    }

    /// <summary>Parses an envelope; null when the text is not one.</summary>
    public static LocalBackgroundResult? Parse(string text)
    {
        if (!IsEnvelope(text)) return null;
        var trimmed = text.Trim();
        var openEnd = trimmed.IndexOf('>');
        if (openEnd < 0) return new LocalBackgroundResult("");
        var openTag = trimmed[1..openEnd];
        var attributes = Attributes(openTag[Tag.Length..]);
        var inner = trimmed[(openEnd + 1)..];
        var close = inner.LastIndexOf("</" + Tag + ">", StringComparison.Ordinal);
        if (close >= 0) inner = inner[..close];
        // A body element is taken out first, so markup inside it is not read as metadata.
        string? body = null;
        foreach (var key in BodyKeys)
        {
            if (Element(key, inner) is { } found)
            {
                body = found.Value;
                inner = inner.Remove(found.Start, found.Length);
                break;
            }
        }
        // Child elements fill in what the attributes did not say; what is left is the body.
        foreach (var key in NameKeys.Concat(TaskIdKeys).Concat(StatusKeys))
        {
            if (Element(key, inner) is { } found)
            {
                attributes.TryAdd(key, found.Value);
                inner = inner.Remove(found.Start, found.Length);
            }
        }
        return new LocalBackgroundResult(First(NameKeys, attributes), First(TaskIdKeys, attributes), First(StatusKeys, attributes),
            Unescape(body ?? inner).Trim());
    }

    private static string? First(string[] keys, Dictionary<string, string> values)
    {
        foreach (var key in keys)
            if (values.TryGetValue(key, out var value) && value.Trim() is { Length: > 0 } trimmed) return trimmed;
        return null;
    }

    /// <summary><c>key="value"</c> and <c>key='value'</c> pairs, keys lowercased with <c>-</c> read as <c>_</c>.</summary>
    internal static Dictionary<string, string> Attributes(string text)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        var rest = text;
        int equals;
        while ((equals = rest.IndexOf('=')) >= 0)
        {
            var key = rest[..equals].Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).LastOrDefault() ?? "";
            var after = rest[(equals + 1)..].TrimStart();
            if (after.Length == 0 || (after[0] != '"' && after[0] != '\''))
            {
                // An unquoted value runs to the next space.
                var length = 0;
                while (length < after.Length && !char.IsWhiteSpace(after[length]) && after[length] != '/') length++;
                if (key.Length > 0) result[NormalizedKey(key)] = Unescape(after[..length]);
                rest = after[length..];
                continue;
            }
            var quote = after[0];
            after = after[1..];
            var end = after.IndexOf(quote);
            if (end < 0) break;
            if (key.Length > 0) result[NormalizedKey(key)] = Unescape(after[..end]);
            rest = after[(end + 1)..];
        }
        return result;
    }

    /// <summary>The first <c>&lt;key …&gt;value&lt;/key&gt;</c> element (any case, <c>-</c> or <c>_</c>), and where it is.</summary>
    private static (string Value, int Start, int Length)? Element(string key, string text)
    {
        foreach (var spelling in new[] { key, key.Replace('_', '-') }.Distinct())
        {
            var open = text.IndexOf("<" + spelling, StringComparison.OrdinalIgnoreCase);
            if (open < 0) continue;
            var afterName = open + spelling.Length + 1;
            if (afterName >= text.Length || !(text[afterName] == '>' || char.IsWhiteSpace(text[afterName]))) continue;
            var openEnd = text.IndexOf('>', afterName);
            if (openEnd < 0) continue;
            var close = text.IndexOf("</" + spelling + ">", openEnd + 1, StringComparison.OrdinalIgnoreCase);
            if (close < 0) continue;
            var end = close + spelling.Length + 3;
            return (text[(openEnd + 1)..close], open, end - open);
        }
        return null;
    }

    private static string NormalizedKey(string key) => key.ToLowerInvariant().Replace('-', '_');

    internal static string Unescape(string text)
    {
        if (!text.Contains('&')) return text;
        return text.Replace("&lt;", "<").Replace("&gt;", ">").Replace("&quot;", "\"").Replace("&apos;", "'").Replace("&amp;", "&");
    }
}

public enum LocalSessionIdleState { Idle, Deleted }

/// <summary>
/// The notice a session gets after asking <c>session_send</c> to tell it when another session goes
/// idle: a system message <c>&lt;session-idle session="…" title="…" state="idle|deleted" outcome="…"&gt;</c>.
/// </summary>
public sealed record LocalSessionIdleNotice(string SessionId, string? Title, LocalSessionIdleState State, string? Outcome = null)
{
    private const string Tag = "session-idle";

    /// <summary>Parses a notice; null when the text is not one or names no session.</summary>
    public static LocalSessionIdleNotice? Parse(string text)
    {
        var trimmed = text.TrimStart();
        if (!trimmed.StartsWith("<" + Tag, StringComparison.Ordinal) || trimmed.Length == Tag.Length + 1) return null;
        var next = trimmed[Tag.Length + 1];
        var openEnd = trimmed.IndexOf('>');
        if (!(next == '>' || char.IsWhiteSpace(next)) || openEnd < 0) return null;
        var attributes = LocalBackgroundResult.Attributes(trimmed[(Tag.Length + 1)..openEnd]);
        if (!attributes.TryGetValue("session", out var sessionId) || sessionId.Length == 0) return null;
        var title = attributes.TryGetValue("title", out var t) && t.Length > 0 ? t : null;
        var state = attributes.GetValueOrDefault("state") switch
        {
            "deleted" => LocalSessionIdleState.Deleted,
            _ => LocalSessionIdleState.Idle,
        };
        return new LocalSessionIdleNotice(sessionId, title, state, state == LocalSessionIdleState.Idle ? attributes.GetValueOrDefault("outcome") : null);
    }
}

/// <summary>The answer of one finished turn: which rows belong to it and what it said (LocalTurnAnswer.swift).</summary>
public static class LocalTurnAnswer
{
    /// <summary>
    /// For each row, the seq of the TurnFinished row that ends its turn; null for the user's own
    /// messages, rows of a turn still running and rows outside any turn.
    /// </summary>
    public static long?[] EndSeqs(IReadOnlyList<LocalTranscriptItem> items)
    {
        var result = new long?[items.Count];
        long? end = null;
        for (var index = items.Count - 1; index >= 0; index--)
        {
            switch (items[index].Kind)
            {
                case LocalTranscriptKind.TurnFinished:
                    end = items[index].Seq;
                    result[index] = end;
                    break;
                case LocalTranscriptKind.Message m when m.Source.Kind != Protocol.LocalMessageSourceKind.System:
                    end = null;
                    break;
                case LocalTranscriptKind.Compacted:
                case LocalTranscriptKind.FilesRestored:
                    end = null;
                    break;
                default:
                    result[index] = end;
                    break;
            }
        }
        return result;
    }

    /// <summary>The TurnFinished row of the turn the message at <paramref name="seq"/> started; null while that turn runs.</summary>
    public static long? EndSeq(long afterMessageSeq, IReadOnlyList<LocalTranscriptItem> items)
    {
        var index = -1;
        for (var i = 0; i < items.Count; i++) if (items[i].Seq == afterMessageSeq) { index = i; break; }
        if (index < 0) return null;
        for (var i = index + 1; i < items.Count; i++)
            if (items[i].Kind is LocalTranscriptKind.TurnFinished && !items[i].IsFromSubagent) return items[i].Seq;
        return null;
    }

    /// <summary>What the main agent wrote in the turn that ends at <paramref name="endSeq"/>, paragraphs in order.</summary>
    public static string Text(long endSeq, IReadOnlyList<LocalTranscriptItem> items)
    {
        var endIndex = -1;
        for (var i = 0; i < items.Count; i++) if (items[i].Seq == endSeq) { endIndex = i; break; }
        if (endIndex < 0 || items[endIndex].Kind is not LocalTranscriptKind.TurnFinished finished) return "";
        var parts = new List<string>();
        for (var i = 0; i < endIndex; i++)
        {
            if (items[i].IsFromSubagent || items[i].Kind is not LocalTranscriptKind.Assistant a || a.TurnId != finished.TurnId) continue;
            var trimmed = LocalProposedPlan.Plain(a.Text).Trim();
            if (trimmed.Length > 0) parts.Add(trimmed);
        }
        return string.Join("\n\n", parts);
    }

    private static readonly Regex LinkPattern = new(@"\[([^\]]+)\]\([^)]*\)", RegexOptions.CultureInvariant);
    private static readonly Regex MarkPattern = new(@"^(#{1,6}|>|[-*+])\s+", RegexOptions.Multiline | RegexOptions.CultureInvariant);
    private static readonly Regex EmphasisPattern = new(@"[*_`~|]+", RegexOptions.CultureInvariant);
    private static readonly Regex SpacesPattern = new(@"[ \t]{2,}", RegexOptions.CultureInvariant);

    /// <summary>The text without Markdown marks, for reading aloud.</summary>
    public static string Spoken(string text)
    {
        var lines = new List<string>();
        var inCode = false;
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim(' ', '\t');
            if (line.StartsWith("```", StringComparison.Ordinal)) { inCode = !inCode; continue; }
            if (inCode) continue;
            // A table's rule line.
            if (line.Length > 0 && line.All(c => "|-: ".Contains(c))) continue;
            lines.Add(line);
        }
        var output = string.Join("\n", lines);
        output = LinkPattern.Replace(output, "$1");
        output = MarkPattern.Replace(output, "");
        output = EmphasisPattern.Replace(output, " ");
        output = SpacesPattern.Replace(output, " ");
        return output.Trim();
    }
}
