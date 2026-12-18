using System.Text;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Splits a long answer into several rows of the transcript list.
/// </summary>
/// <remarks>
/// The list is an ItemsRepeater over a StackLayout, which places rows it has not measured from the
/// average height of the ones it has. One answer tens of thousands of pixels tall made that average
/// useless: after a wheel scroll past it, the layout re-anchored on the wrong index and the view
/// jumped back to the long row (and once drew rows out of order while it streamed). Rows of a few
/// thousand characters keep the heights comparable. The split falls between Markdown blocks (a
/// blank line outside a code fence); a block that is itself too long is cut between lines, and a code
/// fence cut that way is closed in one part and opened again in the next, so each part renders on
/// its own. Copy and Read aloud still use the whole answer (the item's text), never a part.
/// </remarks>
public static class AssistantChunks
{
    /// <summary>The size a part grows to before it ends at the next block boundary.</summary>
    public const int PartLength = 6_000;

    /// <summary>Past this, a part ends at the next line even inside a block.</summary>
    public const int HardLength = 2 * PartLength;

    /// <summary>Parts of the answers already split, kept as long as the answer's text is (rows are mapped again on every event).</summary>
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<string, IReadOnlyList<string>> Cache = new();

    /// <summary>The parts of <paramref name="markdown"/>; one part (the text itself) when it is short.</summary>
    /// <remarks>
    /// The rows are mapped again whenever events arrive, and every long answer of the session used to
    /// be split again each time: new copies of all of them per event. The parts of a given text
    /// instance are now made once and shared by every mapping (and dropped with the text).
    /// </remarks>
    public static IReadOnlyList<string> Split(string markdown, int partLength = PartLength)
    {
        if (markdown.Length <= partLength) return [markdown];
        if (partLength != PartLength) return SplitUncached(markdown, partLength);
        return Cache.GetValue(markdown, text => SplitUncached(text, PartLength));
    }

    private static IReadOnlyList<string> SplitUncached(string markdown, int partLength)
    {
        var hard = 2 * partLength;
        var parts = new List<string>();
        var current = new StringBuilder();
        string? openFence = null;        // the line that opened the fence we are in
        string? fenceMarker = null;      // ``` or ~~~ (with its length)
        var lastLineBlank = false;

        var start = 0;
        while (start < markdown.Length)
        {
            var end = markdown.IndexOf('\n', start);
            var line = end < 0 ? markdown[start..] : markdown[start..(end + 1)];
            start = end < 0 ? markdown.Length : end + 1;

            // A block boundary: a blank line outside a fence, with the part already long enough.
            if (openFence is null && lastLineBlank && current.Length >= partLength)
                Flush();
            else if (current.Length >= hard)
            {
                if (openFence is not null)
                {
                    // Close the fence here and open it again in the next part.
                    var reopen = openFence;
                    if (current.Length > 0 && current[^1] != '\n') current.Append('\n');
                    current.Append(fenceMarker).Append('\n');
                    Flush();
                    current.Append(reopen);
                }
                else Flush();
            }

            current.Append(line);
            var trimmed = line.TrimEnd('\n', '\r');
            lastLineBlank = trimmed.Trim().Length == 0;
            if (FenceOf(trimmed) is { } marker)
            {
                if (openFence is null) { openFence = trimmed.EndsWith('\n') ? trimmed : trimmed + "\n"; fenceMarker = marker; }
                else if (trimmed.Trim().StartsWith(fenceMarker!, StringComparison.Ordinal) && trimmed.Trim().Trim(fenceMarker![0]).Length == 0) { openFence = null; fenceMarker = null; }
            }
        }
        if (current.Length > 0 || parts.Count == 0) parts.Add(current.ToString());
        return parts;

        void Flush()
        {
            if (current.Length == 0) return;
            parts.Add(current.ToString());
            current.Clear();
        }
    }

    /// <summary>The fence characters of a line that opens or closes a code fence (``` or ~~~, up to three spaces in), else null.</summary>
    private static string? FenceOf(string line)
    {
        var indent = 0;
        while (indent < line.Length && indent < 4 && line[indent] == ' ') indent++;
        if (indent > 3 || indent >= line.Length) return null;
        var c = line[indent];
        if (c is not ('`' or '~')) return null;
        var run = 0;
        while (indent + run < line.Length && line[indent + run] == c) run++;
        return run >= 3 ? new string(c, run) : null;
    }
}
