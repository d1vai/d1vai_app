namespace D1V.Controls.Text;

/// <summary>
/// Finds where streaming Markdown can be cut so <c>Parse(prefix) + Parse(rest)</c> equals
/// <c>Parse(prefix + rest)</c>: at the start of a line that follows a blank line, outside a code fence,
/// not indented and not a list item, with something other than blank lines before it. After a blank
/// line, a paragraph, quote or table has ended, and a list only goes on with an indented line or
/// another item. Scans each complete line once, as text is appended (port of the Mac app's splitter).
/// Offsets are UTF-16 indexes into the text.
/// </summary>
public sealed class LiveMarkdownSplitter
{
    /// <summary>
    /// Unsettled text shorter than this is re-parsed as a whole rather than moving the cut, so
    /// the cut moves in steps and each step settles a sizeable chunk.
    /// </summary>
    public int MinimumTail { get; init; } = 2_048;

    private int _scanned;
    private char _fenceChar;
    private int _fenceCount;
    private bool _blankBefore;
    private bool _sawContent;
    private int _candidate;
    /// <summary>Carriage returns and tabs are rewritten by the parser; such text is never cut.</summary>
    private bool _disabled;

    public bool IsDisabled => _disabled;

    public void Reset()
    {
        _scanned = 0;
        _fenceChar = '\0';
        _fenceCount = 0;
        _blankBefore = false;
        _sawContent = false;
        _candidate = 0;
        _disabled = false;
    }

    /// <summary>
    /// Classifies the lines <paramref name="text"/> completed since the last call. Returns a new
    /// settled length when the cut should move forward past <paramref name="settled"/>, else null.
    /// </summary>
    public int? Advance(string text, int settled) => Advance(text.AsSpan(), settled);

    /// <inheritdoc cref="Advance(string, int)"/>
    public int? Advance(ReadOnlySpan<char> text, int settled)
    {
        if (_disabled) return null;
        var start = _scanned;
        for (var index = _scanned; index < text.Length; index++)
        {
            if (text[index] != '\n') continue;
            var line = text.Slice(start, index - start);
            _scanned = index + 1;
            if (line.Contains('\r') || line.Contains('\t'))
            {
                _disabled = true;
                return null;
            }
            Classify(line, start);
            if (_disabled) return null;
            start = index + 1;
        }
        if (_candidate <= settled || text.Length - settled <= MinimumTail) return null;
        return _candidate;
    }

    private void Classify(ReadOnlySpan<char> line, int offset)
    {
        var trimmed = line.Trim(' ');
        if (_fenceCount > 0)
        {
            if (trimmed.Length >= _fenceCount && AllChars(trimmed, _fenceChar)) _fenceCount = 0;
            _blankBefore = false;
            return;
        }
        if (trimmed.Length == 0)
        {
            _blankBefore = true;
            return;
        }
        if (_blankBefore && _sawContent && line[0] != ' ' && !IsListItem(line))
            _candidate = offset;
        _blankBefore = false;
        _sawContent = true;
        if (FenceOpening(trimmed, out var c, out var n))
        {
            _fenceChar = c;
            _fenceCount = n;
            // An indented fence may belong to a list item, which the parser can end before the
            // fence closes; this scanner does not follow that, so it stops cutting.
            if (line[0] == ' ') _disabled = true;
        }
    }

    private static bool AllChars(ReadOnlySpan<char> text, char c)
    {
        foreach (var ch in text) if (ch != c) return false;
        return true;
    }

    private static bool FenceOpening(ReadOnlySpan<char> trimmed, out char character, out int count)
    {
        foreach (var c in new[] { '`', '~' })
        {
            var run = 0;
            while (run < trimmed.Length && trimmed[run] == c) run++;
            if (run < 3) continue;
            if (c == '`' && trimmed.Slice(run).Contains('`')) break;
            character = c;
            count = run;
            return true;
        }
        character = '\0';
        count = 0;
        return false;
    }

    /// <summary><c>-</c>, <c>*</c> or <c>+</c> and a space, or digits, <c>.</c> or <c>)</c> and a space, at the line start.</summary>
    private static bool IsListItem(ReadOnlySpan<char> line)
    {
        if (line.Length == 0) return false;
        if (line[0] is '-' or '*' or '+') return line.Length > 1 && line[1] == ' ';
        var digits = 0;
        while (digits < line.Length && char.IsAsciiDigit(line[digits])) digits++;
        if (digits == 0 || digits + 1 >= line.Length) return false;
        return (line[digits] == '.' || line[digits] == ')') && line[digits + 1] == ' ';
    }
}
