using System.Text;

namespace D1V.Controls.Text;

/// <summary>Inline styles of a run of text.</summary>
[Flags]
public enum InlineStyle
{
    None = 0,
    Bold = 1,
    Italic = 2,
    Strikethrough = 4,
    Code = 8,
}

/// <summary>A run of inline text: its characters, styles and, for links, the target.</summary>
public readonly record struct InlineRun(string Text, InlineStyle Style, string? Link = null)
{
    public bool IsCode => (Style & InlineStyle.Code) != 0;
}

/// <summary>
/// Inline Markdown (CommonMark subset used in chat answers): <c>`code`</c>, <c>**bold**</c>, <c>*italic*</c>,
/// <c>~~strike~~</c>, <c>[links](url)</c>, <c>&lt;autolinks&gt;</c>, bare http(s) URLs, inline images (shown as
/// links) and backslash escapes. Never fails: unmatched delimiters stay literal text. Line breaks inside a
/// paragraph stay as <c>\n</c> in the run text.
/// </summary>
/// <remarks>
/// The text comes from the agent, so the parser must stay linear whatever it is given: it runs on
/// the UI thread, and a stalled UI thread also stalls approvals. Code spans, brackets, parentheses
/// and autolink ends are matched in single passes up front; emphasis uses CommonMark's delimiter
/// stack with per-character "openers bottom", so no position is searched twice. Text past
/// <see cref="MaxParsedLength"/> in one block is shown as it is.
/// </remarks>
public static class MarkdownInline
{
    /// <summary>Characters of one block that are parsed; the rest of a longer block is plain text.</summary>
    public const int MaxParsedLength = 32 * 1024;

    [ThreadStatic] private static long _work;

    /// <summary>Steps the last <see cref="Parse"/> on this thread took (tests check that it grows linearly).</summary>
    public static long LastWork => _work;

    public static IReadOnlyList<InlineRun> Parse(string markdown)
    {
        _work = 0;
        if (string.IsNullOrEmpty(markdown)) return [];
        var length = Math.Min(markdown.Length, MaxParsedLength);
        // Do not cut a surrogate pair in half.
        if (length < markdown.Length && char.IsHighSurrogate(markdown[length - 1])) length--;
        var parser = new Parser(markdown, length);
        var runs = parser.Run();
        if (length < markdown.Length) runs.Add(new InlineRun(markdown[length..], InlineStyle.None));
        return Merge(runs);
    }

    /// <summary>The text without its Markdown, for accessibility names and copy.</summary>
    public static string PlainText(string markdown)
    {
        var builder = new StringBuilder();
        foreach (var run in Parse(markdown)) builder.Append(run.Text);
        return builder.ToString();
    }

    private sealed class Node(string text, InlineStyle style, string? link)
    {
        public string Text = text;
        public readonly InlineStyle Style = style;
        public readonly string? Link = link;
        public Delimiter? Delimiter;
        // Emphasis that starts (+) or ends (-) at this node.
        public int Bold, Italic, Strike;
    }

    private sealed class Delimiter(int node, char c, int count, bool canOpen, bool canClose)
    {
        public readonly int Node = node;
        public readonly char C = c;
        public int Count = count;
        public readonly bool CanOpen = canOpen;
        public readonly bool CanClose = canClose;
        public Delimiter? Previous, Next;
    }

    private sealed class Parser
    {
        private readonly string _s;
        private readonly int _end;
        private readonly List<Node> _nodes = [];
        private readonly StringBuilder _text = new();
        private Delimiter? _last; // top of the delimiter stack

        // Matched pairs found up front (-1 when unmatched).
        private readonly int[] _bracketClose;
        private readonly int[] _parenClose;
        private readonly int[] _nextGt, _nextLt, _nextSpace, _nextNewline;
        private readonly CodeSpans _codeSpans;

        public Parser(string s, int end)
        {
            _s = s;
            _end = end;
            _codeSpans = new CodeSpans(s, end);
            _bracketClose = new int[end];
            _parenClose = new int[end];
            _nextGt = new int[end + 1];
            _nextLt = new int[end + 1];
            _nextSpace = new int[end + 1];
            _nextNewline = new int[end + 1];
            Prepare();
        }

        /// <summary>One pass each: what closes every '[' and '(' (skipping escapes and code spans), and where the next '&gt;', '&lt;', whitespace and line break are.</summary>
        private void Prepare()
        {
            Array.Fill(_bracketClose, -1);
            Array.Fill(_parenClose, -1);
            var brackets = new Stack<int>();
            var parens = new Stack<int>();
            var spans = new CodeSpans(_s, _end);
            for (var i = 0; i < _end; i++)
            {
                _work++;
                var c = _s[i];
                if (c == '(') parens.Push(i);
                else if (c == ')' && parens.Count > 0) _parenClose[parens.Pop()] = i;
                if (c == '\\') { i++; continue; }
                if (c == '`')
                {
                    var run = CountRun(i, '`');
                    var close = spans.Closer(i, run);
                    // Parentheses inside a code span still count for link targets (as before).
                    var skipTo = close >= 0 ? close + run : i + run;
                    for (var j = i + 1; j < skipTo; j++)
                    {
                        _work++;
                        if (_s[j] == '(') parens.Push(j);
                        else if (_s[j] == ')' && parens.Count > 0) _parenClose[parens.Pop()] = j;
                    }
                    i = skipTo - 1;
                    continue;
                }
                if (c == '[') brackets.Push(i);
                else if (c == ']' && brackets.Count > 0) _bracketClose[brackets.Pop()] = i;
            }
            _nextGt[_end] = _nextLt[_end] = _nextSpace[_end] = _nextNewline[_end] = _end;
            for (var i = _end - 1; i >= 0; i--)
            {
                _work++;
                var c = _s[i];
                _nextGt[i] = c == '>' ? i : _nextGt[i + 1];
                _nextLt[i] = c == '<' ? i : _nextLt[i + 1];
                _nextSpace[i] = char.IsWhiteSpace(c) ? i : _nextSpace[i + 1];
                _nextNewline[i] = c == '\n' ? i : _nextNewline[i + 1];
            }
        }

        public List<InlineRun> Run()
        {
            string? link = null;
            var labelEnd = -1;
            var linkNext = -1;
            Delimiter? linkBottom = null;
            var i = 0;
            while (i < _end)
            {
                _work++;
                if (i == labelEnd)
                {
                    // The end of a link's label: emphasis inside it is settled on its own.
                    FlushText(link);
                    ProcessEmphasis(linkBottom);
                    RemoveDelimitersAbove(linkBottom);
                    link = null;
                    labelEnd = -1;
                    i = linkNext;
                    continue;
                }
                var c = _s[i];
                var limit = labelEnd >= 0 ? labelEnd : _end;

                // Backslash escape of ASCII punctuation.
                if (c == '\\' && i + 1 < limit && !char.IsAsciiLetterOrDigit(_s[i + 1]) && _s[i + 1] > ' ' && _s[i + 1] < 127)
                {
                    _text.Append(_s[i + 1]);
                    i += 2;
                    continue;
                }

                // Code span: a run of N backticks closed by the same run.
                if (c == '`')
                {
                    var run = CountRun(i, '`', limit);
                    var close = _codeSpans.Closer(i, run);
                    if (close >= 0 && close + run <= limit)
                    {
                        FlushText(link);
                        var code = _s.Substring(i + run, close - i - run).Replace('\n', ' ');
                        // One leading and trailing space are stripped when both are there (CommonMark).
                        if (code.Length >= 2 && code[0] == ' ' && code[^1] == ' ' && code.Trim(' ').Length > 0) code = code[1..^1];
                        _nodes.Add(new Node(code, InlineStyle.Code, link));
                        i = close + run;
                        continue;
                    }
                    _text.Append(_s, i, run);
                    i += run;
                    continue;
                }

                // Images inside text become links with the alt text.
                if (c == '!' && link is null && i + 1 < _end && _s[i + 1] == '[' && TryLink(i + 1, out var altEnd, out var imageUrl, out var imageNext))
                {
                    FlushText(link);
                    var alt = _s.Substring(i + 2, altEnd - i - 2);
                    _nodes.Add(new Node(alt.Length == 0 ? imageUrl : alt, InlineStyle.None, imageUrl));
                    i = imageNext;
                    continue;
                }

                if (c == '[' && link is null && TryLink(i, out var end, out var url, out var next))
                {
                    FlushText(link);
                    link = url;
                    labelEnd = end;
                    linkNext = next;
                    linkBottom = _last;
                    i++;
                    continue;
                }

                // <https://autolink>
                if (c == '<' && link is null)
                {
                    var close = _nextGt[i + 1 <= _end ? i + 1 : _end];
                    // No whitespace and no other '<' inside: candidates never overlap, so each character is read once.
                    if (close < _end && close > i + 1 && _nextSpace[i + 1] > close && _nextLt[i + 1] > close)
                    {
                        var candidate = _s.Substring(i + 1, close - i - 1);
                        if (LinkSafety.HasScheme(candidate) || candidate.Contains('@'))
                        {
                            FlushText(link);
                            var target = candidate.Contains("://", StringComparison.Ordinal) || candidate.StartsWith("mailto:", StringComparison.OrdinalIgnoreCase)
                                ? candidate
                                : "mailto:" + candidate;
                            _nodes.Add(new Node(candidate, InlineStyle.None, target));
                            i = close + 1;
                            continue;
                        }
                    }
                }

                // Bare http(s) URLs.
                if ((c == 'h' || c == 'H') && link is null && (i == 0 || !char.IsLetterOrDigit(_s[i - 1])) && StartsWithUrl(i))
                {
                    var stop = Math.Min(_nextSpace[i], _nextLt[i]);
                    var open = 0;
                    var closed = 0;
                    for (var j = i; j < stop; j++)
                    {
                        _work++;
                        if (_s[j] == '(') open++;
                        else if (_s[j] == ')') closed++;
                    }
                    // Trailing punctuation is not part of the URL; a ')' closing a '(' in it is.
                    while (stop > i && ".,:;!?)]}'\"*_~".Contains(_s[stop - 1]))
                    {
                        _work++;
                        if (_s[stop - 1] == ')')
                        {
                            if (open >= closed) break;
                            closed--;
                        }
                        stop--;
                    }
                    FlushText(link);
                    var urlText = _s.Substring(i, stop - i);
                    _nodes.Add(new Node(urlText, InlineStyle.None, urlText));
                    i = stop;
                    continue;
                }

                // Emphasis delimiters: * _ ~~ (paired up later).
                if (c is '*' or '_' or '~')
                {
                    var run = CountRun(i, c, limit);
                    if (c == '~' && run < 2)
                    {
                        _text.Append(c);
                        i++;
                        continue;
                    }
                    var before = i > 0 ? _s[i - 1] : '\n';
                    var after = i + run < _end ? _s[i + run] : '\n';
                    var left = !char.IsWhiteSpace(after) && (!IsPunctuation(after) || char.IsWhiteSpace(before) || IsPunctuation(before));
                    var right = !char.IsWhiteSpace(before) && (!IsPunctuation(before) || char.IsWhiteSpace(after) || IsPunctuation(after));
                    bool canOpen, canClose;
                    if (c == '_')
                    {
                        canOpen = left && (!right || IsPunctuation(before));
                        canClose = right && (!left || IsPunctuation(after));
                    }
                    else
                    {
                        canOpen = left;
                        canClose = right;
                    }
                    FlushText(link);
                    var node = new Node(_s.Substring(i, run), InlineStyle.None, link);
                    _nodes.Add(node);
                    if (canOpen || canClose)
                    {
                        var delimiter = new Delimiter(_nodes.Count - 1, c, run, canOpen, canClose) { Previous = _last };
                        if (_last is not null) _last.Next = delimiter;
                        _last = delimiter;
                        node.Delimiter = delimiter;
                    }
                    i += run;
                    continue;
                }

                _text.Append(c);
                i++;
            }
            FlushText(link);
            ProcessEmphasis(null);
            return Build();
        }

        private void FlushText(string? link)
        {
            if (_text.Length == 0) return;
            _nodes.Add(new Node(_text.ToString(), InlineStyle.None, link));
            _text.Clear();
        }

        /// <summary>CommonMark's "process emphasis" over the delimiters above <paramref name="bottom"/>.</summary>
        private void ProcessEmphasis(Delimiter? bottom)
        {
            // Below these, no opener for the character exists (a closer already looked).
            Delimiter? starBottom = bottom, underscoreBottom = bottom, tildeBottom = bottom;
            var current = bottom is null ? First() : bottom.Next;
            while (current is not null)
            {
                _work++;
                if (!current.CanClose)
                {
                    current = current.Next;
                    continue;
                }
                var c = current.C;
                var floor = c == '*' ? starBottom : c == '_' ? underscoreBottom : tildeBottom;
                var opener = current.Previous;
                while (opener is not null && opener != floor && opener != bottom)
                {
                    _work++;
                    if (opener.C == c && opener.CanOpen && (c != '~' || (opener.Count >= 2 && current.Count >= 2))) break;
                    opener = opener.Previous;
                }
                if (opener is not null && opener != floor && opener != bottom)
                {
                    var use = c == '~' ? 2 : opener.Count >= 2 && current.Count >= 2 ? 2 : 1;
                    var start = _nodes[opener.Node + 1];
                    var stop = _nodes[current.Node];
                    if (c == '~') { start.Strike++; stop.Strike--; }
                    else if (use == 2) { start.Bold++; stop.Bold--; }
                    else { start.Italic++; stop.Italic--; }
                    opener.Count -= use;
                    current.Count -= use;
                    // Used delimiters leave the text: the opener's innermost, the closer's first.
                    var openerNode = _nodes[opener.Node];
                    openerNode.Text = openerNode.Text[..opener.Count];
                    stop.Text = stop.Text[use..];
                    // Delimiters between the pair can no longer match anything.
                    opener.Next = current;
                    current.Previous = opener;
                    if (opener.Count == 0) Remove(opener);
                    if (current.Count == 0)
                    {
                        var next = current.Next;
                        Remove(current);
                        current = next;
                    }
                    continue;
                }
                var previous = current.Previous;
                if (c == '*') starBottom = previous;
                else if (c == '_') underscoreBottom = previous;
                else tildeBottom = previous;
                var after = current.Next;
                if (!current.CanOpen) Remove(current);
                current = after;
            }
        }

        private Delimiter? First()
        {
            var first = _last;
            while (first?.Previous is not null) first = first.Previous;
            return first;
        }

        private void RemoveDelimitersAbove(Delimiter? bottom)
        {
            _last = bottom;
            if (bottom is not null) bottom.Next = null;
        }

        private void Remove(Delimiter delimiter)
        {
            if (delimiter.Previous is not null) delimiter.Previous.Next = delimiter.Next;
            if (delimiter.Next is not null) delimiter.Next.Previous = delimiter.Previous;
            if (_last == delimiter) _last = delimiter.Previous;
            delimiter.Previous = delimiter.Next = null;
        }

        private List<InlineRun> Build()
        {
            var runs = new List<InlineRun>(_nodes.Count);
            int bold = 0, italic = 0, strike = 0;
            foreach (var node in _nodes)
            {
                _work++;
                bold += node.Bold;
                italic += node.Italic;
                strike += node.Strike;
                if (node.Text.Length == 0) continue;
                var style = node.Style;
                if (bold > 0) style |= InlineStyle.Bold;
                if (italic > 0) style |= InlineStyle.Italic;
                if (strike > 0) style |= InlineStyle.Strikethrough;
                runs.Add(new InlineRun(node.Text, style, node.Link));
            }
            return runs;
        }

        private bool StartsWithUrl(int i)
        {
            bool Has(string prefix) => _end - i > prefix.Length && string.Compare(_s, i, prefix, 0, prefix.Length, StringComparison.OrdinalIgnoreCase) == 0;
            return Has("https://") || Has("http://");
        }

        private int CountRun(int i, char c, int? limit = null)
        {
            var end = limit ?? _end;
            var n = 0;
            while (i + n < end && _s[i + n] == c) { n++; _work++; }
            return n;
        }

        /// <summary><c>[label](url "title")</c> starting at <paramref name="open"/>, from the matches found up front.</summary>
        private bool TryLink(int open, out int labelEnd, out string url, out int next)
        {
            url = "";
            next = open;
            labelEnd = _bracketClose[open];
            if (labelEnd < 0 || labelEnd + 1 >= _end || _s[labelEnd + 1] != '(') return false;
            var urlEnd = _parenClose[labelEnd + 1];
            if (urlEnd < 0 || _nextNewline[labelEnd + 1] < urlEnd) return false;
            var target = _s.Substring(labelEnd + 2, urlEnd - labelEnd - 2).Trim();
            var space = target.IndexOf(' ');
            if (space >= 0) target = target[..space];
            if (target.StartsWith('<') && target.EndsWith('>') && target.Length >= 2) target = target[1..^1];
            url = target;
            next = urlEnd + 1;
            return true;
        }

        private static bool IsPunctuation(char c) => char.IsPunctuation(c) || char.IsSymbol(c);
    }

    /// <summary>
    /// Finds the run of backticks that closes a code span: the next run of exactly the same length.
    /// Questions come in increasing position, so one pointer per length only moves forward.
    /// </summary>
    private sealed class CodeSpans
    {
        private readonly Dictionary<int, List<int>> _runsByLength = [];
        private readonly Dictionary<int, int> _cursor = [];

        public CodeSpans(string s, int end)
        {
            var i = 0;
            while (i < end)
            {
                _work++;
                if (s[i] != '`') { i++; continue; }
                var n = 0;
                while (i + n < end && s[i + n] == '`') n++;
                if (!_runsByLength.TryGetValue(n, out var list)) _runsByLength[n] = list = [];
                list.Add(i);
                i += n;
            }
        }

        /// <summary>Start of the closing run for an opening run of <paramref name="length"/> at <paramref name="at"/>, or -1.</summary>
        public int Closer(int at, int length)
        {
            if (!_runsByLength.TryGetValue(length, out var runs)) return -1;
            var cursor = _cursor.GetValueOrDefault(length);
            while (cursor < runs.Count && runs[cursor] < at + length) { cursor++; _work++; }
            _cursor[length] = cursor;
            return cursor < runs.Count ? runs[cursor] : -1;
        }
    }

    /// <summary>Joins neighbouring runs with the same style and link.</summary>
    private static List<InlineRun> Merge(List<InlineRun> runs)
    {
        var merged = new List<InlineRun>(runs.Count);
        var text = new StringBuilder();
        InlineRun? pending = null;
        void Flush()
        {
            if (pending is { } run) merged.Add(run with { Text = text.ToString() });
            pending = null;
            text.Clear();
        }
        foreach (var run in runs)
        {
            if (run.Text.Length == 0) continue;
            if (pending is { } p && p.Style == run.Style && p.Link == run.Link && !run.IsCode && !p.IsCode)
            {
                text.Append(run.Text);
                continue;
            }
            Flush();
            pending = run;
            text.Append(run.Text);
        }
        Flush();
        return merged;
    }
}
