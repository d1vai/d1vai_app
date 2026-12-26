using System.Globalization;
using System.Text;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

// Port of ComposerLogic.swift: the pure rules of the session composer, kept apart from the views
// so they can be tested: when the `/` and `@` menus open, slash-command parsing and ranking,
// prompt history, and how attachments are classified and limited.
//
// Offsets are UTF-16 code units (C# string indices), as NSString offsets are in the Swift app.

/// <summary>A range of the draft in UTF-16 code units (NSRange).</summary>
public readonly record struct ComposerTextRange(int Location, int Length)
{
    public int End => Location + Length;
    public bool IsEmpty => Length == 0;

    public static ComposerTextRange Caret(int location) => new(location, 0);

    public bool Contains(int index) => index >= Location && index < End;
}

// MARK: - Triggers

public enum ComposerTriggerKind { Slash, Mention }

/// <summary>An open <c>/</c> or <c>@</c> menu: the trigger character and what was typed after it, up to the caret.</summary>
/// <param name="Location">UTF-16 offset of the <c>/</c> or <c>@</c>.</param>
/// <param name="Query">The text after the trigger character, up to the caret.</param>
public sealed record ComposerTrigger(ComposerTriggerKind Kind, int Location, string Query)
{
    /// <summary>The trigger character and the query: what accepting an item replaces.</summary>
    public ComposerTextRange Range => new(Location, 1 + Query.Length);
}

public static class ComposerTriggerParser
{
    /// <summary>
    /// The trigger the caret is in, if any. The caret's word (back to whitespace or the start)
    /// must begin with the trigger:
    /// <list type="bullet">
    /// <item><c>@</c> opens anywhere a word starts (<c>mail@example.com</c> does not open it);</item>
    /// <item><c>/</c> opens only at the start of the message, after nothing but whitespace, and its
    /// query cannot contain another <c>/</c> (<c>/Users/…</c> is a path, not a command).</item>
    /// </list>
    /// A selection (not a bare caret) never opens a menu.
    /// </summary>
    public static ComposerTrigger? Detect(string text, ComposerTextRange selection)
    {
        if (selection.Length != 0 || selection.Location < 0 || selection.Location > text.Length) return null;
        var caret = selection.Location;
        var start = caret;
        while (start > 0 && !IsSeparator(text[start - 1])) start--;
        if (start >= caret) return null;
        var first = text[start];
        var query = text.Substring(start + 1, caret - start - 1);
        switch (first)
        {
            case '@':
                return new ComposerTrigger(ComposerTriggerKind.Mention, start, query);
            case '/':
                if (query.Contains('/')) return null;
                for (var i = 0; i < start; i++)
                    if (!char.IsWhiteSpace(text[i])) return null;
                return new ComposerTrigger(ComposerTriggerKind.Slash, start, query);
            default:
                return null;
        }
    }

    public static ComposerTrigger? Detect(string text, int caret) => Detect(text, ComposerTextRange.Caret(caret));

    private static bool IsSeparator(char unit) => char.IsWhiteSpace(unit);
}

/// <summary>
/// Follows the trigger as the user types, and remembers one the user dismissed with Esc so it
/// does not open again until that trigger is gone.
/// </summary>
public sealed class ComposerTriggerTracker
{
    /// <summary>Location of a trigger the user closed; it stays closed while it lasts.</summary>
    private int? _dismissedAt;

    public ComposerTrigger? Current { get; private set; }

    /// <summary>
    /// Updates from the text and selection. While an input method is composing (marked text),
    /// nothing changes: the half-typed syllables are not a query yet, and Return belongs to the
    /// input method.
    /// </summary>
    public ComposerTrigger? Update(string text, ComposerTextRange selection, bool isComposing)
    {
        if (isComposing) return Current;
        var detected = ComposerTriggerParser.Detect(text, selection);
        if (_dismissedAt is { } dismissed)
        {
            if (detected?.Location == dismissed)
            {
                Current = null;
                return null;
            }
            _dismissedAt = null;
        }
        Current = detected;
        return detected;
    }

    /// <summary>Esc: closes the menu and keeps it closed for this trigger.</summary>
    public void Dismiss()
    {
        _dismissedAt = Current?.Location;
        Current = null;
    }

    /// <summary>Forgets everything (the field was cleared or replaced).</summary>
    public void Reset()
    {
        Current = null;
        _dismissedAt = null;
    }
}

// MARK: - Slash commands

/// <summary>A typed <c>/name arguments</c> message.</summary>
public sealed record ComposerCommandLine(string Name, string Arguments)
{
    /// <summary>
    /// Parses a message that starts with <c>/name</c>. Names are letters, digits and <c>-_:.</c>;
    /// a message like <c>/Users/me/file</c> or <c>/ hello</c> is not a command.
    /// </summary>
    public static ComposerCommandLine? Parse(string text)
    {
        var start = 0;
        while (start < text.Length && char.IsWhiteSpace(text[start])) start++;
        if (start >= text.Length || text[start] != '/') return null;
        var bodyStart = start + 1;
        var end = bodyStart;
        while (end < text.Length && !char.IsWhiteSpace(text[end])) end++;
        if (end == bodyStart) return null;
        var name = text[bodyStart..end];
        foreach (var rune in name.EnumerateRunes())
            if (!IsNameCharacter(rune)) return null;
        return new ComposerCommandLine(name, text[end..].Trim());
    }

    private static bool IsNameCharacter(Rune rune) =>
        Rune.IsLetter(rune) || Rune.IsNumber(rune) || rune.Value is '-' or '_' or ':' or '.';
}

/// <summary>The commands built into the app.</summary>
public enum ComposerBuiltin { Btw, Plan, Fork, Subtask, New, Compact, Model, Effort, Mode, Tasks, Changes, Terminal, Rename, Copy, Export, Interrupt, Archive }

public static class ComposerBuiltins
{
    /// <summary>Every built-in, in menu order (Swift's <c>allCases</c>).</summary>
    public static readonly IReadOnlyList<ComposerBuiltin> All = Enum.GetValues<ComposerBuiltin>();

    /// <summary>The name typed after <c>/</c> (the Swift raw value).</summary>
    public static string Name(this ComposerBuiltin builtin) => builtin.ToString().ToLowerInvariant();

    /// <summary>The built-in called <paramref name="name"/> (case-sensitive, as the raw value).</summary>
    public static ComposerBuiltin? FromName(string name)
    {
        foreach (var builtin in All)
            if (builtin.Name() == name) return builtin;
        return null;
    }

    /// <summary>Commands that need text after the name; picking one from the menu waits for it.</summary>
    public static bool TakesArguments(this ComposerBuiltin builtin) =>
        builtin is ComposerBuiltin.Btw or ComposerBuiltin.Subtask or ComposerBuiltin.Rename;

    public static string? ArgumentHint(this ComposerBuiltin builtin) => builtin switch
    {
        ComposerBuiltin.Btw => L.T("<question>"),
        ComposerBuiltin.Plan => L.T("[task]"),
        ComposerBuiltin.Subtask => L.T("<prompt>"),
        ComposerBuiltin.Rename => L.T("<title>"),
        _ => null,
    };

    public static string Summary(this ComposerBuiltin builtin) => builtin switch
    {
        ComposerBuiltin.Btw => L.T("Ask a side question without adding it to this session"),
        ComposerBuiltin.Plan => L.T("Have a plan to approve before any work is done"),
        ComposerBuiltin.Fork => L.T("Continue in a copy of this session"),
        ComposerBuiltin.Subtask => L.T("Start a linked session that reports back here"),
        ComposerBuiltin.New => L.T("Start a new session in this folder"),
        ComposerBuiltin.Compact => L.T("Summarize the history to free up context"),
        ComposerBuiltin.Model => L.T("Change the model"),
        ComposerBuiltin.Effort => L.T("Change the reasoning effort"),
        ComposerBuiltin.Mode => L.T("Change the permission mode"),
        ComposerBuiltin.Tasks => L.T("Show this session's tasks"),
        ComposerBuiltin.Changes => L.T("Show the files this session changed"),
        ComposerBuiltin.Terminal => L.T("Show the terminal"),
        ComposerBuiltin.Rename => L.T("Rename this session"),
        ComposerBuiltin.Copy => L.T("Copy the last reply"),
        ComposerBuiltin.Export => L.T("Save the conversation as Markdown"),
        ComposerBuiltin.Interrupt => L.T("Stop the running turn"),
        ComposerBuiltin.Archive => L.T("Archive this session"),
        _ => "",
    };

    /// <summary>The icon key (an SF Symbol name in the Swift app; the WinUI layer maps it to a glyph).</summary>
    public static string SystemImage(this ComposerBuiltin builtin) => builtin switch
    {
        ComposerBuiltin.Btw => "bubble.left.and.text.bubble.right",
        ComposerBuiltin.Plan => "list.bullet.clipboard",
        ComposerBuiltin.Fork => "arrow.triangle.branch",
        ComposerBuiltin.Subtask => "arrow.turn.down.right",
        ComposerBuiltin.New => "plus.bubble",
        ComposerBuiltin.Compact => "rectangle.compress.vertical",
        ComposerBuiltin.Model => "cpu",
        ComposerBuiltin.Effort => "gauge.with.dots.needle.50percent",
        ComposerBuiltin.Mode => "hand.raised",
        ComposerBuiltin.Tasks => "list.bullet.rectangle",
        ComposerBuiltin.Changes => "doc.badge.plus",
        ComposerBuiltin.Terminal => "terminal",
        ComposerBuiltin.Rename => "pencil",
        ComposerBuiltin.Copy => "doc.on.doc",
        ComposerBuiltin.Export => "square.and.arrow.down",
        ComposerBuiltin.Interrupt => "stop.circle",
        ComposerBuiltin.Archive => "archivebox",
        _ => "",
    };
}

/// <summary>
/// Fuzzy matching for the menus: prefix matches first, then substrings, then subsequences
/// (letters in order), tighter ones higher. Lengths and offsets count user-perceived characters
/// (text elements), as Swift's <c>Character</c> counts do.
/// </summary>
public static class ComposerFuzzy
{
    /// <summary>A score (higher is better), or null when <paramref name="query"/> does not match <paramref name="candidate"/>.</summary>
    public static int? Score(string query, string candidate)
    {
        var needle = query.ToLowerInvariant();
        if (needle.Length == 0) return 0;
        var hay = candidate.ToLowerInvariant();
        var hayCount = new StringInfo(hay).LengthInTextElements;
        if (hay.StartsWith(needle, StringComparison.Ordinal)) return 3000 - Math.Min(hayCount, 999);
        var found = hay.IndexOf(needle, StringComparison.Ordinal);
        if (found >= 0)
        {
            var offset = new StringInfo(hay[..found]).LengthInTextElements;
            // A match at a word start (after `-`, `_`, `:`, `/`, `.` or a space) ranks above one inside a word.
            var boundary = found > 0 && " -_:/.".Contains(hay[found - 1]);
            return (boundary ? 2500 : 2000) - Math.Min(offset, 999);
        }
        var hayElements = Elements(hay);
        var gaps = 0;
        var index = 0;
        var started = false;
        foreach (var character in Elements(needle))
        {
            var at = -1;
            for (var i = index; i < hayElements.Count; i++)
                if (hayElements[i] == character) { at = i; break; }
            if (at < 0) return null;
            if (started) gaps += at - index;
            started = true;
            index = at + 1;
        }
        return 1000 - Math.Min(gaps * 10 + hayCount, 999);
    }

    /// <summary>The elements that match, best first; ties keep their order.</summary>
    public static IReadOnlyList<TItem> Rank<TItem>(IEnumerable<TItem> elements, string query, Func<TItem, IReadOnlyList<string>> keys)
    {
        var list = elements as IReadOnlyList<TItem> ?? elements.ToList();
        if (query.Length == 0) return list;
        var scored = new List<(int Score, int Offset, TItem Element)>();
        for (var offset = 0; offset < list.Count; offset++)
        {
            var element = list[offset];
            // The first key (the name) counts fully; later ones (a description) only as a fallback.
            int? best = null;
            var position = 0;
            foreach (var key in keys(element))
            {
                if (Score(query, key) is { } score)
                {
                    var weighted = position == 0 ? score : score / 10;
                    best = Math.Max(best ?? weighted, weighted);
                }
                position++;
            }
            if (best is { } b) scored.Add((b, offset, element));
        }
        return scored.OrderByDescending(s => s.Score).ThenBy(s => s.Offset).Select(s => s.Element).ToList();
    }

    private static List<string> Elements(string text)
    {
        var result = new List<string>(text.Length);
        var enumerator = StringInfo.GetTextElementEnumerator(text);
        while (enumerator.MoveNext()) result.Add(enumerator.GetTextElement());
        return result;
    }
}

// MARK: - Prompt history

/// <summary>
/// Up and Down through the messages sent in a session, like a shell. The text being written is
/// kept aside and comes back after the newest entry.
/// </summary>
public sealed class ComposerHistory
{
    private string _stash = "";

    /// <summary>Index into the entries while browsing; null while editing the draft.</summary>
    public int? Index { get; private set; }

    public bool IsBrowsing => Index is not null;

    /// <summary>The previous (older) entry, or null when there is none.</summary>
    public string? Previous(IReadOnlyList<string> entries, string current)
    {
        if (entries.Count == 0) return null;
        int next;
        if (Index is { } index)
        {
            if (index <= 0) return null;
            next = index - 1;
        }
        else
        {
            _stash = current;
            next = entries.Count - 1;
        }
        Index = next;
        return entries[next];
    }

    /// <summary>The next (newer) entry, then the stashed draft; null when not browsing.</summary>
    public string? Next(IReadOnlyList<string> entries)
    {
        if (Index is not { } index) return null;
        if (index + 1 < entries.Count)
        {
            Index = index + 1;
            return entries[index + 1];
        }
        Index = null;
        return _stash;
    }

    /// <summary>Back to editing (the user typed, or sent).</summary>
    public void Reset()
    {
        Index = null;
        _stash = "";
    }

    /// <summary>
    /// The entries to browse: the user's messages in the transcript, then any sent from here
    /// that have not come back yet, without repeating the same message twice in a row.
    /// </summary>
    public static IReadOnlyList<string> Entries(IReadOnlyList<string> transcript, IReadOnlyList<string> sent)
    {
        var recent = transcript.Skip(Math.Max(0, transcript.Count - (sent.Count + 5))).ToHashSet(StringComparer.Ordinal);
        var pending = sent.Where(s => !recent.Contains(s));
        var result = new List<string>();
        foreach (var text in transcript.Concat(pending))
        {
            var trimmed = text.Trim();
            if (trimmed.Length == 0 || (result.Count > 0 && result[^1] == trimmed)) continue;
            result.Add(trimmed);
        }
        return result;
    }
}

// MARK: - Attachments

/// <summary>What an attachment is, from its file name.</summary>
public sealed record ComposerFileKind(LocalAttachmentKind Kind, string? Mime)
{
    private static readonly Dictionary<string, string> ImageTypes = new(StringComparer.Ordinal)
    {
        ["png"] = "image/png", ["jpg"] = "image/jpeg", ["jpeg"] = "image/jpeg", ["jpe"] = "image/jpeg", ["gif"] = "image/gif",
        ["webp"] = "image/webp", ["heic"] = "image/heic", ["heif"] = "image/heif", ["tif"] = "image/tiff", ["tiff"] = "image/tiff",
        ["bmp"] = "image/bmp", ["ico"] = "image/vnd.microsoft.icon", ["svg"] = "image/svg+xml", ["avif"] = "image/avif",
    };

    private static readonly Dictionary<string, string> FileTypes = new(StringComparer.Ordinal)
    {
        ["txt"] = "text/plain", ["text"] = "text/plain", ["log"] = "text/plain", ["md"] = "text/markdown", ["markdown"] = "text/markdown",
        ["csv"] = "text/csv", ["tsv"] = "text/tab-separated-values", ["json"] = "application/json", ["xml"] = "application/xml",
        ["html"] = "text/html", ["htm"] = "text/html", ["css"] = "text/css", ["js"] = "text/javascript", ["mjs"] = "text/javascript",
        ["yaml"] = "application/x-yaml", ["yml"] = "application/x-yaml", ["rtf"] = "text/rtf", ["zip"] = "application/zip",
        ["gz"] = "application/gzip", ["tar"] = "application/x-tar", ["doc"] = "application/msword",
        ["docx"] = "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ["xls"] = "application/vnd.ms-excel", ["xlsx"] = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ["ppt"] = "application/vnd.ms-powerpoint", ["pptx"] = "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        ["mp3"] = "audio/mpeg", ["wav"] = "audio/wav", ["mp4"] = "video/mp4", ["mov"] = "video/quicktime",
    };

    /// <summary>Classifies a path. A folder (a trailing separator, or <paramref name="isDirectory"/>) is a plain file.</summary>
    public static ComposerFileKind Classify(string path, bool isDirectory = false)
    {
        if (isDirectory || path.EndsWith('/') || path.EndsWith('\\')) return new(LocalAttachmentKind.File, null);
        var extension = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        if (extension.Length == 0) return new(LocalAttachmentKind.File, null);
        if (extension == "pdf") return new(LocalAttachmentKind.Pdf, "application/pdf");
        if (ImageTypes.TryGetValue(extension, out var image)) return new(LocalAttachmentKind.Image, image);
        return new(LocalAttachmentKind.File, FileTypes.GetValueOrDefault(extension));
    }

    /// <summary>True when an image can go as it is: a type the model reads, small enough, not too large in pixels.</summary>
    public static bool ImageIsSendableAsIs(string? mime, long bytes, int longSide)
    {
        if (mime is null || !LocalAttachment.ImageMimes.Contains(mime)) return false;
        return bytes <= ComposerImageRules.KeepOriginalBytes && longSide <= ComposerImageRules.MaxLongSide;
    }
}

public static class ComposerImageRules
{
    /// <summary>Images are scaled so their long side is at most this many pixels.</summary>
    public const int MaxLongSide = 2048;
    /// <summary>A PNG (screenshots, transparency) is kept as PNG when it stays under this; else it becomes JPEG.</summary>
    public const long MaxPngBytes = 2 * 1024 * 1024;
    /// <summary>An image file in a sendable format is passed as it is when it is this small and not too large.</summary>
    public const long KeepOriginalBytes = 5 * 1024 * 1024;
    public const double JpegQuality = 0.85;
}

/// <summary>Why a set of attachments cannot be sent, as a sentence for the composer.</summary>
public static class ComposerAttachmentLimits
{
    /// <summary>How many of <paramref name="incoming"/> fit next to <paramref name="existing"/> attachments.</summary>
    public static int Accepted(int existing, int incoming) => Math.Max(0, Math.Min(incoming, LocalAttachment.MaxCount - existing));

    /// <summary>The error for an image or PDF of <paramref name="bytes"/>, or null when it is within the limit.</summary>
    public static string? SizeError(string name, LocalAttachmentKind kind, long bytes)
    {
        if (kind is not (LocalAttachmentKind.Image or LocalAttachmentKind.Pdf) || bytes <= LocalAttachment.MaxInlineBytes) return null;
        return L.T("{0} is {1}; images and PDFs can be at most 10 MB.", name, ComposerByteCount.Format(bytes));
    }

    public static string TooManyError => L.T("A message can have at most {0} attachments.", LocalAttachment.MaxCount);
}

/// <summary>A file size as Foundation's <c>ByteCountFormatter</c> (<c>.file</c> style) writes it: decimal units.</summary>
public static class ComposerByteCount
{
    public static string Format(long bytes)
    {
        if (bytes == 1) return L.T("1 byte");
        if (bytes < 1000) return L.T("{0} bytes", bytes);
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        double value = bytes;
        var unit = -1;
        do
        {
            value /= 1000;
            unit++;
        } while (value >= 999.5 && unit < units.Length - 1);
        // KB without decimals, MB with one, larger units with two (ByteCountFormatter's adaptive style).
        var format = unit == 0 ? "0" : unit == 1 ? "0.#" : "0.##";
        return value.ToString(format, CultureInfo.InvariantCulture) + " " + units[unit];
    }
}

/// <summary>Rules for text pasted into the field.</summary>
public static class ComposerPaste
{
    /// <summary>Pasted text longer than this many characters becomes a pasted-text card (a <c>.txt</c> attachment).</summary>
    public const int LongPasteLimit = 1_000;
    /// <summary>... and so does pasted text of more lines than this.</summary>
    public const int LongPasteLineLimit = 20;

    /// <summary>Whether a paste is long enough to go as a card instead of into the field (characters are text elements).</summary>
    public static bool IsLongPaste(string text)
    {
        if (new StringInfo(text).LengthInTextElements > LongPasteLimit) return true;
        var lines = 1;
        foreach (var c in text)
            if (c == '\n') lines++;
        return lines > LongPasteLineLimit;
    }
}

/// <summary>The keys the composer handles beyond plain editing.</summary>
public enum ComposerKey
{
    /// <summary>Return.</summary>
    Submit,
    /// <summary>Ctrl+Return (Cmd+Return on the Mac): always sends, even with a menu open.</summary>
    ForceSubmit,
    /// <summary>Up arrow; <c>atBoundary</c> is true when the caret is on the first line.</summary>
    Up,
    /// <summary>Down arrow; <c>atBoundary</c> is true when the caret is on the last line.</summary>
    Down,
    Tab,
    /// <summary>Shift+Tab.</summary>
    Backtab,
    /// <summary>Esc.</summary>
    Cancel,
}

/// <summary>
/// Tells a pointer that moved from one that rests while the rows under it change: the first
/// position seen only sets the reference, and a position equal to the last one is no move.
/// </summary>
public sealed class ComposerHoverGate
{
    private (double X, double Y)? _last;

    /// <summary>True when the location (window coordinates) differs from the last one seen.</summary>
    public bool PointerMoved(double x, double y)
    {
        var last = _last;
        _last = (x, y);
        return last is { } l && (l.X != x || l.Y != y);
    }
}
