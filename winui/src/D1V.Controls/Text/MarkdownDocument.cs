using System.Text;

namespace D1V.Controls.Text;

/// <summary>Column alignment from a table's separator row (<c>:--</c>, <c>:-:</c>, <c>--:</c>).</summary>
public enum MarkdownTableAlignment { Leading, Center, Trailing }

/// <summary>
/// A block of Markdown, parsed just far enough to lay it out natively. Inline formatting
/// (bold, links, inline code) stays in the text and is handled by <see cref="MarkdownInline"/>.
/// Records compare by value, so two parses of the same text are equal.
/// </summary>
public abstract record MarkdownBlock
{
    public sealed record Heading(int Level, string Text) : MarkdownBlock;
    public sealed record Paragraph(string Text) : MarkdownBlock;
    /// <summary><paramref name="Closed"/> is false while a streamed code fence has not been terminated yet.</summary>
    public sealed record Code(string? Language, string Text, bool Closed) : MarkdownBlock;
    public sealed record List(bool Ordered, int Start, EquatableList<MarkdownListItem> Items) : MarkdownBlock;
    public sealed record Quote(EquatableList<MarkdownBlock> Blocks) : MarkdownBlock;
    public sealed record Table(EquatableList<string> Header, EquatableList<EquatableList<string>> Rows,
                               EquatableList<MarkdownTableAlignment> Alignments) : MarkdownBlock;
    /// <summary>A paragraph that is a single image, <c>![alt](source)</c>.</summary>
    public sealed record Image(string Source, string Alt) : MarkdownBlock;
    public sealed record Rule : MarkdownBlock;
}

/// <summary>A list item; <see cref="Checked"/> is null for a normal item, true/false for a task item.</summary>
public sealed record MarkdownListItem(bool? Checked, EquatableList<MarkdownBlock> Blocks);

/// <summary>A read-only list with value equality, so block records compare structurally.</summary>
public sealed class EquatableList<T> : List<T>, IEquatable<EquatableList<T>>
{
    public EquatableList() { }
    public EquatableList(IEnumerable<T> items) : base(items) { }

    public bool Equals(EquatableList<T>? other)
    {
        if (other is null || other.Count != Count) return false;
        var comparer = EqualityComparer<T>.Default;
        for (var i = 0; i < Count; i++)
            if (!comparer.Equals(this[i], other[i])) return false;
        return true;
    }

    public override bool Equals(object? obj) => obj is EquatableList<T> other && Equals(other);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        foreach (var item in this) hash.Add(item);
        return hash.ToHashCode();
    }
}

/// <summary>
/// Line-based Markdown block parser for chat messages, a port of the Mac app's <c>MarkdownDocument</c>.
/// It is tolerant of incomplete input so text can be rendered while it is still streaming: an
/// unterminated code fence becomes an open code block, a half-written table stays a paragraph.
/// </summary>
public static class MarkdownDocument
{
    private const int MaxDepth = 6;

    public static EquatableList<MarkdownBlock> Parse(string text)
    {
        var normalized = text.Replace("\r\n", "\n").Replace("\t", "    ");
        var lines = normalized.Split('\n');
        return Parse(lines, 0, lines.Length, 0);
    }

    private static EquatableList<MarkdownBlock> Parse(string[] lines, int start, int end, int depth)
    {
        var blocks = new EquatableList<MarkdownBlock>();
        var paragraph = new List<string>();
        var index = start;

        void Flush()
        {
            var text = string.Join("\n", paragraph).Trim();
            if (ParseImage(text) is { } image) blocks.Add(image);
            else if (text.Length > 0) blocks.Add(new MarkdownBlock.Paragraph(text));
            paragraph.Clear();
        }

        while (index < end)
        {
            var line = lines[index];
            var trimmed = line.Trim(' ');

            if (trimmed.Length == 0)
            {
                Flush();
                index++;
                continue;
            }

            if (FenceMarker(trimmed) is { } fence)
            {
                Flush();
                var indent = LeadingSpaces(line);
                var body = new List<string>();
                var closed = false;
                index++;
                while (index < end)
                {
                    var candidate = lines[index].Trim(' ');
                    if (candidate.StartsWith(fence.Marker, StringComparison.Ordinal) && AllChars(candidate, fence.Marker[0]))
                    {
                        closed = true;
                        index++;
                        break;
                    }
                    body.Add(RemovingIndent(lines[index], indent));
                    index++;
                }
                blocks.Add(new MarkdownBlock.Code(fence.Language, string.Join("\n", body), closed));
                continue;
            }

            if (ParseHeading(trimmed) is { } heading)
            {
                Flush();
                blocks.Add(new MarkdownBlock.Heading(heading.Level, heading.Text));
                index++;
                continue;
            }

            if (IsRule(trimmed))
            {
                Flush();
                blocks.Add(new MarkdownBlock.Rule());
                index++;
                continue;
            }

            if (trimmed.StartsWith('>') && depth < MaxDepth)
            {
                Flush();
                var inner = new List<string>();
                while (index < end)
                {
                    var candidate = lines[index].Trim(' ');
                    if (!candidate.StartsWith('>')) break;
                    var rest = candidate.Substring(1);
                    if (rest.StartsWith(' ')) rest = rest.Substring(1);
                    inner.Add(rest);
                    index++;
                }
                var innerLines = inner.ToArray();
                blocks.Add(new MarkdownBlock.Quote(Parse(innerLines, 0, innerLines.Length, depth + 1)));
                continue;
            }

            if (ListMarker(line) is { } marker && depth < MaxDepth)
            {
                Flush();
                var (list, next) = ParseList(lines, index, end, marker, depth);
                blocks.Add(list);
                index = next;
                continue;
            }

            if (trimmed.Contains('|') && index + 1 < end && IsTableSeparator(lines[index + 1]))
            {
                var header = TableCells(trimmed);
                var separator = TableCells(lines[index + 1]);
                if (separator.Count == header.Count)
                {
                    Flush();
                    var rows = new EquatableList<EquatableList<string>>();
                    index += 2;
                    while (index < end)
                    {
                        var candidate = lines[index].Trim(' ');
                        if (candidate.Length == 0 || !candidate.Contains('|')) break;
                        var cells = TableCells(candidate);
                        while (cells.Count < header.Count) cells.Add("");
                        rows.Add(new EquatableList<string>(cells.Take(header.Count)));
                        index++;
                    }
                    blocks.Add(new MarkdownBlock.Table(new EquatableList<string>(header), rows, new EquatableList<MarkdownTableAlignment>(separator.Select(Alignment))));
                    continue;
                }
            }

            paragraph.Add(trimmed);
            index++;
        }
        Flush();
        return blocks;
    }

    // MARK: Lists

    private sealed record ListMarkerInfo(int Indent, bool Ordered, int Number, int ContentColumn, string Content);

    private static ListMarkerInfo? ListMarker(string line)
    {
        var indent = LeadingSpaces(line);
        if (indent >= line.Length) return null;
        var first = line[indent];

        if (first is '-' or '*' or '+')
        {
            if (indent + 1 >= line.Length || line[indent + 1] != ' ') return null;
            var content = line.Substring(indent + 1).TrimStart(' ');
            // "* * *" and "- - -" are rules, handled before lists; an empty bullet is not a list.
            if (content.Length == 0) return null;
            return new ListMarkerInfo(indent, false, 1, indent + 2, content);
        }

        var cursor = indent;
        while (cursor < line.Length && char.IsAsciiDigit(line[cursor])) cursor++;
        var digits = cursor - indent;
        if (digits == 0 || digits > 9) return null;
        if (cursor >= line.Length || (line[cursor] != '.' && line[cursor] != ')')) return null;
        if (cursor + 1 >= line.Length || line[cursor + 1] != ' ') return null;
        var rest = line.Substring(cursor + 1).TrimStart(' ');
        if (rest.Length == 0) return null;
        var number = int.TryParse(line.AsSpan(indent, digits), out var n) ? n : 1;
        return new ListMarkerInfo(indent, true, number, indent + digits + 2, rest);
    }

    private static (MarkdownBlock, int) ParseList(string[] lines, int start, int end, ListMarkerInfo first, int depth)
    {
        var items = new EquatableList<MarkdownListItem>();
        var index = start;
        var current = new List<string>();
        var column = first.ContentColumn;

        void FinishItem()
        {
            if (current.Count == 0) return;
            var body = current.ToArray();
            bool? isChecked = null;
            foreach (var (prefix, value) in new[] { ("[ ] ", false), ("[x] ", true), ("[X] ", true) })
            {
                if (body[0].StartsWith(prefix, StringComparison.Ordinal))
                {
                    isChecked = value;
                    body[0] = body[0].Substring(prefix.Length);
                }
            }
            items.Add(new MarkdownListItem(isChecked, Parse(body, 0, body.Length, depth + 1)));
            current.Clear();
        }

        while (index < end)
        {
            var line = lines[index];
            if (line.Trim(' ').Length == 0)
            {
                // A blank line stays in the item only when indented content or another item follows.
                var next = index + 1;
                while (next < end && lines[next].Trim(' ').Length == 0) next++;
                if (next >= end) break;
                var nextIndent = LeadingSpaces(lines[next]);
                var continuesItem = nextIndent >= column;
                var nextMarker = ListMarker(lines[next]);
                var nextItem = nextMarker is not null && nextMarker.Indent == first.Indent && nextMarker.Ordered == first.Ordered;
                if (!continuesItem && !nextItem) break;
                if (continuesItem) current.Add("");
                index++;
                continue;
            }

            var indent = LeadingSpaces(line);
            var marker = ListMarker(line);
            if (marker is not null && marker.Indent <= first.Indent + 1)
            {
                if (marker.Indent < first.Indent - 1 || marker.Ordered != first.Ordered) break;
                FinishItem();
                column = marker.ContentColumn;
                current.Add(marker.Content);
            }
            else if (indent >= Math.Min(column, first.Indent + 2) || (current.Count > 0 && IsLazyContinuation(line)))
            {
                current.Add(RemovingIndent(line, column));
            }
            else
            {
                break;
            }
            index++;
        }
        FinishItem();
        return (new MarkdownBlock.List(first.Ordered, first.Number, items), index);
    }

    /// <summary>Plain text right under an item belongs to it, unless it starts a block of its own.</summary>
    private static bool IsLazyContinuation(string line)
    {
        var trimmed = line.Trim(' ');
        return FenceMarker(trimmed) is null && ParseHeading(trimmed) is null && !IsRule(trimmed) && !trimmed.StartsWith('>')
               && !trimmed.Contains('|') && LeadingSpaces(line) > 0;
    }

    // MARK: Line classifiers

    internal static int LeadingSpaces(string line)
    {
        var count = 0;
        while (count < line.Length && line[count] == ' ') count++;
        return count;
    }

    private static string RemovingIndent(string line, int count) => line.Substring(Math.Min(count, LeadingSpaces(line)));

    private static bool AllChars(string text, char c)
    {
        foreach (var ch in text) if (ch != c) return false;
        return true;
    }

    private sealed record Fence(string Marker, string? Language);

    private static Fence? FenceMarker(string trimmed)
    {
        foreach (var character in new[] { '`', '~' })
        {
            var run = 0;
            while (run < trimmed.Length && trimmed[run] == character) run++;
            if (run < 3) continue;
            var info = trimmed.Substring(run).Trim(' ');
            // An inline "```code```" on one line is not a fence.
            if (character == '`' && info.Contains('`')) return null;
            var language = info.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
            return new Fence(new string(character, run), string.IsNullOrEmpty(language) ? null : language);
        }
        return null;
    }

    private static (int Level, string Text)? ParseHeading(string trimmed)
    {
        var hashes = 0;
        while (hashes < trimmed.Length && trimmed[hashes] == '#') hashes++;
        if (hashes is < 1 or > 6) return null;
        if (hashes >= trimmed.Length || trimmed[hashes] != ' ') return null;
        var text = trimmed.Substring(hashes).Trim(' ');
        text = text.TrimEnd('#').Trim(' ');
        return text.Length == 0 ? null : (hashes, text);
    }

    private static bool IsRule(string trimmed)
    {
        var compact = trimmed.Replace(" ", "");
        if (compact.Length < 3) return false;
        var first = compact[0];
        if (first is not ('-' or '*' or '_')) return false;
        return AllChars(compact, first);
    }

    private static MarkdownTableAlignment Alignment(string cell) => (cell.StartsWith(':'), cell.EndsWith(':')) switch
    {
        (true, true) => MarkdownTableAlignment.Center,
        (false, true) => MarkdownTableAlignment.Trailing,
        _ => MarkdownTableAlignment.Leading,
    };

    /// <summary><c>![alt](source)</c> alone on its paragraph, with an optional <c>"title"</c>.</summary>
    private static MarkdownBlock? ParseImage(string text)
    {
        if (!text.StartsWith("![", StringComparison.Ordinal) || !text.EndsWith(')') || text.Contains('\n')) return null;
        var close = text.IndexOf("](", StringComparison.Ordinal);
        if (close < 0 || text.IndexOf(']') != close) return null;
        var alt = text.Substring(2, close - 2);
        var source = text.Substring(close + 2, text.Length - close - 3).Trim(' ');
        var space = source.IndexOf(' ');
        if (space >= 0) source = source.Substring(0, space);
        if (source.StartsWith('<') && source.EndsWith('>') && source.Length >= 2) source = source.Substring(1, source.Length - 2);
        if (source.Length == 0 || source.Contains(')') || source.Contains('(')) return null;
        return new MarkdownBlock.Image(source, alt);
    }

    private static bool IsTableSeparator(string line)
    {
        var cells = TableCells(line);
        if (cells.Count == 0 || !line.Contains('-')) return false;
        return cells.All(cell =>
        {
            var core = cell.Trim(':');
            return core.Length > 0 && AllChars(core, '-');
        });
    }

    internal static List<string> TableCells(string line)
    {
        var trimmed = line.Trim(' ');
        if (trimmed.StartsWith('|')) trimmed = trimmed.Substring(1);
        if (trimmed.EndsWith('|') && !trimmed.EndsWith("\\|", StringComparison.Ordinal)) trimmed = trimmed.Substring(0, trimmed.Length - 1);

        var cells = new List<string>();
        var current = new StringBuilder();
        var escaped = false;
        var inCode = false;
        foreach (var character in trimmed)
        {
            if (escaped)
            {
                current.Append(character);
                escaped = false;
            }
            else if (character == '\\')
            {
                escaped = true;
                current.Append(character);
            }
            else if (character == '`')
            {
                inCode = !inCode;
                current.Append(character);
            }
            else if (character == '|' && !inCode)
            {
                cells.Add(current.ToString().Trim(' ').Replace("\\|", "|"));
                current.Clear();
            }
            else
            {
                current.Append(character);
            }
        }
        cells.Add(current.ToString().Trim(' ').Replace("\\|", "|"));
        return cells;
    }
}
