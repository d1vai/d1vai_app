namespace D1V.Controls.Text;

public enum DiffLineKind
{
    /// <summary>An unchanged line inside a hunk.</summary>
    Context,
    Added,
    Removed,
    /// <summary>A <c>@@ -a,b +c,d @@</c> hunk header.</summary>
    Hunk,
    /// <summary>File headers (<c>diff --git</c>, <c>index</c>, <c>---</c>, <c>+++</c>) and other metadata.</summary>
    Header,
    /// <summary><c>\ No newline at end of file</c>.</summary>
    NoNewline,
}

/// <summary>A changed character range inside an added or removed line (intra-line highlight).</summary>
public readonly record struct DiffSpan(int Start, int Length);

/// <summary>
/// One line of a unified diff. <see cref="Text"/> is the line without its <c>+</c>/<c>-</c>/space prefix
/// (header lines keep their full text). Line numbers are 1-based and null where they do not apply.
/// </summary>
public sealed record DiffLine(DiffLineKind Kind, string Text, int? OldNumber, int? NewNumber)
{
    /// <summary>Changed ranges for intra-line highlighting; empty when the whole line counts.</summary>
    public IReadOnlyList<DiffSpan> Highlights { get; set; } = Array.Empty<DiffSpan>();

    /// <summary>The line as it appears in the diff text.</summary>
    public string RawText => Kind switch
    {
        DiffLineKind.Added => "+" + Text,
        DiffLineKind.Removed => "-" + Text,
        DiffLineKind.Context => " " + Text,
        _ => Text,
    };
}

/// <summary>A parsed unified diff with per-file counts.</summary>
public sealed class UnifiedDiff
{
    public required IReadOnlyList<DiffLine> Lines { get; init; }
    public int Additions { get; init; }
    public int Deletions { get; init; }
    /// <summary>Length of the longest line, for sizing a horizontally scrolling view without measuring every row.</summary>
    public int MaxLineLength { get; init; }
    public int MaxLineNumber { get; init; }

    /// <summary>Lines longer than this are not compared for intra-line highlights.</summary>
    public const int IntraLineLimit = 1_000;

    public static UnifiedDiff Parse(string? text, bool intraLine = true)
    {
        var lines = new List<DiffLine>();
        int additions = 0, deletions = 0, maxLength = 0, maxNumber = 0;
        if (string.IsNullOrEmpty(text)) return new UnifiedDiff { Lines = lines };

        int oldLine = 0, newLine = 0;
        var inHunk = false;
        var start = 0;
        var source = text.AsSpan();
        while (start <= source.Length)
        {
            var newline = source.Slice(start).IndexOf('\n');
            var end = newline < 0 ? source.Length : start + newline;
            if (newline < 0 && start == source.Length) break;
            var raw = source.Slice(start, end - start);
            if (raw.EndsWith("\r")) raw = raw.Slice(0, raw.Length - 1);
            start = end + 1;

            DiffLine line;
            if (raw.StartsWith("@@"))
            {
                inHunk = TryHunkHeader(raw, out oldLine, out newLine);
                line = new DiffLine(DiffLineKind.Hunk, raw.ToString(), null, null);
            }
            else if (!inHunk || raw.StartsWith("diff ") || (raw.StartsWith("--- ") && LooksLikeFileHeader(source, start, "+++ ")))
            {
                inHunk = inHunk && !raw.StartsWith("diff ") && !raw.StartsWith("--- ");
                line = new DiffLine(DiffLineKind.Header, raw.ToString(), null, null);
            }
            else if (raw.StartsWith("+"))
            {
                line = new DiffLine(DiffLineKind.Added, raw.Slice(1).ToString(), null, newLine++);
                additions++;
            }
            else if (raw.StartsWith("-"))
            {
                line = new DiffLine(DiffLineKind.Removed, raw.Slice(1).ToString(), oldLine++, null);
                deletions++;
            }
            else if (raw.StartsWith("\\"))
            {
                line = new DiffLine(DiffLineKind.NoNewline, raw.ToString(), null, null);
            }
            else
            {
                // A context line; an empty line inside a hunk is a context line whose space was trimmed.
                var body = raw.Length > 0 && raw[0] == ' ' ? raw.Slice(1) : raw;
                line = new DiffLine(DiffLineKind.Context, body.ToString(), oldLine++, newLine++);
            }
            maxLength = Math.Max(maxLength, line.RawText.Length);
            maxNumber = Math.Max(maxNumber, Math.Max(line.OldNumber ?? 0, line.NewNumber ?? 0));
            lines.Add(line);
            if (newline < 0) break;
        }
        if (intraLine) AddIntraLineHighlights(lines);
        return new UnifiedDiff { Lines = lines, Additions = additions, Deletions = deletions, MaxLineLength = maxLength, MaxLineNumber = maxNumber };
    }

    private static bool LooksLikeFileHeader(ReadOnlySpan<char> source, int nextStart, string prefix)
    {
        if (nextStart >= source.Length) return false;
        return source.Slice(nextStart).StartsWith(prefix);
    }

    /// <summary>Reads <c>@@ -a[,b] +c[,d] @@</c>.</summary>
    public static bool TryHunkHeader(ReadOnlySpan<char> line, out int oldStart, out int newStart)
    {
        oldStart = newStart = 0;
        var minus = line.IndexOf('-');
        var plus = line.IndexOf('+');
        if (minus < 0 || plus < 0 || plus < minus) return false;
        return TryNumber(line.Slice(minus + 1), out oldStart) && TryNumber(line.Slice(plus + 1), out newStart);

        static bool TryNumber(ReadOnlySpan<char> text, out int value)
        {
            var n = 0;
            while (n < text.Length && char.IsAsciiDigit(text[n])) n++;
            return int.TryParse(text.Slice(0, n), out value);
        }
    }

    /// <summary>
    /// Pairs each run of removed lines with the run of added lines after it and marks, per pair,
    /// the middle part that differs (common prefix and suffix trimmed). Cheap: one pass, no LCS.
    /// </summary>
    private static void AddIntraLineHighlights(List<DiffLine> lines)
    {
        var i = 0;
        while (i < lines.Count)
        {
            if (lines[i].Kind != DiffLineKind.Removed) { i++; continue; }
            var removedStart = i;
            while (i < lines.Count && lines[i].Kind == DiffLineKind.Removed) i++;
            var addedStart = i;
            while (i < lines.Count && lines[i].Kind == DiffLineKind.Added) i++;
            var pairs = Math.Min(addedStart - removedStart, i - addedStart);
            for (var p = 0; p < pairs; p++)
            {
                var (removed, added) = ChangedSpans(lines[removedStart + p].Text, lines[addedStart + p].Text);
                lines[removedStart + p].Highlights = removed;
                lines[addedStart + p].Highlights = added;
            }
        }
    }

    /// <summary>The differing middle of two lines, or no spans when they share too little to be worth it.</summary>
    public static (DiffSpan[] Old, DiffSpan[] New) ChangedSpans(string oldText, string newText)
    {
        if (oldText.Length > IntraLineLimit || newText.Length > IntraLineLimit) return ([], []);
        var prefix = 0;
        var max = Math.Min(oldText.Length, newText.Length);
        while (prefix < max && oldText[prefix] == newText[prefix]) prefix++;
        var suffix = 0;
        while (suffix < max - prefix && oldText[oldText.Length - 1 - suffix] == newText[newText.Length - 1 - suffix]) suffix++;
        // Mostly rewritten lines: highlighting nearly everything adds nothing.
        var shared = prefix + suffix;
        if (shared == 0 || shared * 4 < Math.Max(oldText.Length, newText.Length)) return ([], []);
        // Whole words read better than fragments ("false" → "true", not "fals" → "tru").
        while (prefix > 0 && IsWord(oldText[prefix - 1]) && (prefix < oldText.Length && IsWord(oldText[prefix]) || prefix < newText.Length && IsWord(newText[prefix]))) prefix--;
        while (suffix > 0 && IsWord(oldText[oldText.Length - suffix]) && (oldText.Length - suffix - 1 >= prefix && IsWord(oldText[oldText.Length - suffix - 1]) || newText.Length - suffix - 1 >= prefix && IsWord(newText[newText.Length - suffix - 1]))) suffix--;
        var oldLength = oldText.Length - prefix - suffix;
        var newLength = newText.Length - prefix - suffix;
        return (oldLength > 0 ? [new DiffSpan(prefix, oldLength)] : [],
                newLength > 0 ? [new DiffSpan(prefix, newLength)] : []);
    }

    private static bool IsWord(char c) => char.IsLetterOrDigit(c) || c == '_';
}
