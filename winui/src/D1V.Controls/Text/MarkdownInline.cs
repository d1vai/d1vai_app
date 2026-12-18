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
public static class MarkdownInline
{
    public static IReadOnlyList<InlineRun> Parse(string markdown)
    {
        var runs = new List<InlineRun>();
        if (string.IsNullOrEmpty(markdown)) return runs;
        Parse(markdown, 0, markdown.Length, InlineStyle.None, null, runs);
        return Merge(runs);
    }

    /// <summary>The text without its Markdown, for accessibility names and copy.</summary>
    public static string PlainText(string markdown)
    {
        var builder = new StringBuilder();
        foreach (var run in Parse(markdown)) builder.Append(run.Text);
        return builder.ToString();
    }

    private static void Parse(string s, int start, int end, InlineStyle style, string? link, List<InlineRun> runs)
    {
        var text = new StringBuilder();
        void FlushText()
        {
            if (text.Length == 0) return;
            runs.Add(new InlineRun(text.ToString(), style, link));
            text.Clear();
        }

        var i = start;
        while (i < end)
        {
            var c = s[i];

            // Backslash escape of ASCII punctuation.
            if (c == '\\' && i + 1 < end && char.IsAsciiLetterOrDigit(s[i + 1]) == false && s[i + 1] > ' ' && s[i + 1] < 127)
            {
                text.Append(s[i + 1]);
                i += 2;
                continue;
            }

            // Code span: a run of N backticks closed by the same run.
            if (c == '`')
            {
                var run = CountRun(s, i, end, '`');
                var close = FindRun(s, i + run, end, '`', run);
                if (close >= 0)
                {
                    FlushText();
                    var code = s.Substring(i + run, close - i - run).Replace('\n', ' ');
                    // One leading and trailing space are stripped when both are there (CommonMark).
                    if (code.Length >= 2 && code[0] == ' ' && code[^1] == ' ' && code.Trim(' ').Length > 0) code = code.Substring(1, code.Length - 2);
                    runs.Add(new InlineRun(code, style | InlineStyle.Code, link));
                    i = close + run;
                    continue;
                }
                text.Append(s, i, run);
                i += run;
                continue;
            }

            // Images inside text become links with the alt text.
            if (c == '!' && i + 1 < end && s[i + 1] == '[' && link is null && TryLink(s, i + 1, end, out var altEnd, out var imageUrl, out var imageNext))
            {
                FlushText();
                var alt = s.Substring(i + 2, altEnd - i - 2);
                runs.Add(new InlineRun(alt.Length == 0 ? imageUrl : alt, style, imageUrl));
                i = imageNext;
                continue;
            }

            if (c == '[' && link is null && TryLink(s, i, end, out var labelEnd, out var url, out var next))
            {
                FlushText();
                Parse(s, i + 1, labelEnd, style, url, runs);
                i = next;
                continue;
            }

            // <https://autolink>
            if (c == '<' && link is null)
            {
                var close = s.IndexOf('>', i + 1, end - i - 1);
                if (close > i + 1)
                {
                    var candidate = s.Substring(i + 1, close - i - 1);
                    if (!candidate.Contains(' ') && (LinkSafety.HasScheme(candidate) || candidate.Contains('@')))
                    {
                        FlushText();
                        var target = candidate.Contains("://", StringComparison.Ordinal) || candidate.StartsWith("mailto:", StringComparison.OrdinalIgnoreCase)
                            ? candidate
                            : "mailto:" + candidate;
                        runs.Add(new InlineRun(candidate, style, target));
                        i = close + 1;
                        continue;
                    }
                }
            }

            // Bare http(s) URLs.
            if ((c == 'h' || c == 'H') && link is null && (i == start || !char.IsLetterOrDigit(s[i - 1])) && StartsWithUrl(s, i, end))
            {
                var stop = i;
                while (stop < end && !char.IsWhiteSpace(s[stop]) && s[stop] != '<') stop++;
                // Trailing punctuation is not part of the URL.
                while (stop > i && ".,:;!?)]}'\"*_~".Contains(s[stop - 1]))
                {
                    if (s[stop - 1] == ')' && s.AsSpan(i, stop - i).Count('(') >= s.AsSpan(i, stop - i).Count(')')) break;
                    stop--;
                }
                FlushText();
                var urlText = s.Substring(i, stop - i);
                runs.Add(new InlineRun(urlText, style, urlText));
                i = stop;
                continue;
            }

            // Emphasis: ** __ * _ ~~
            if (c is '*' or '_' or '~')
            {
                var run = CountRun(s, i, end, c);
                if (c == '~' && run < 2)
                {
                    text.Append(c);
                    i++;
                    continue;
                }
                var width = c == '~' ? 2 : Math.Min(run, 3);
                if (CanOpen(s, i, run, start, end, c))
                {
                    // Prefer the strongest delimiter that has a closer.
                    for (var w = width; w >= 1; w--)
                    {
                        if (c == '~' && w != 2) continue;
                        var close = FindCloser(s, i + w, end, c, w);
                        if (close < 0) continue;
                        FlushText();
                        var added = c == '~' ? InlineStyle.Strikethrough
                            : w == 3 ? InlineStyle.Bold | InlineStyle.Italic
                            : w == 2 ? InlineStyle.Bold
                            : InlineStyle.Italic;
                        // Literal delimiters left over before the opener (e.g. "****" with only "**" closing).
                        Parse(s, i + w, close, style | added, link, runs);
                        i = close + w;
                        goto Continue;
                    }
                }
                text.Append(s, i, run);
                i += run;
                continue;
            }

            text.Append(c);
            i++;
            Continue:;
        }
        FlushText();
    }

    private static bool StartsWithUrl(string s, int i, int end)
    {
        static bool Has(string s, int i, int end, string prefix) =>
            end - i > prefix.Length && string.Compare(s, i, prefix, 0, prefix.Length, StringComparison.OrdinalIgnoreCase) == 0;
        return Has(s, i, end, "https://") || Has(s, i, end, "http://");
    }

    private static int CountRun(string s, int i, int end, char c)
    {
        var n = 0;
        while (i + n < end && s[i + n] == c) n++;
        return n;
    }

    /// <summary>Index of a run of exactly <paramref name="length"/> <paramref name="c"/>, or -1.</summary>
    private static int FindRun(string s, int from, int end, char c, int length)
    {
        var i = from;
        while (i < end)
        {
            if (s[i] == c)
            {
                var run = CountRun(s, i, end, c);
                if (run == length) return i;
                i += run;
            }
            else i++;
        }
        return -1;
    }

    /// <summary>A delimiter run can open when it is followed by non-space and, for <c>_</c>, not inside a word.</summary>
    private static bool CanOpen(string s, int i, int run, int start, int end, char c)
    {
        var after = i + run < end ? s[i + run] : ' ';
        if (char.IsWhiteSpace(after)) return false;
        if (c == '_')
        {
            var before = i > start ? s[i - 1] : ' ';
            if (char.IsLetterOrDigit(before)) return false;
        }
        return true;
    }

    /// <summary>A closing run of <paramref name="width"/> delimiters preceded by non-space, skipping code spans.</summary>
    private static int FindCloser(string s, int from, int end, char c, int width)
    {
        var i = from;
        while (i < end)
        {
            var ch = s[i];
            if (ch == '\\') { i += 2; continue; }
            if (ch == '`')
            {
                var run = CountRun(s, i, end, '`');
                var close = FindRun(s, i + run, end, '`', run);
                i = close >= 0 ? close + run : i + run;
                continue;
            }
            if (ch == c)
            {
                var run = CountRun(s, i, end, c);
                var before = s[i - 1];
                if (run >= width && i > from && !char.IsWhiteSpace(before))
                {
                    if (c == '_')
                    {
                        var after = i + run < end ? s[i + run] : ' ';
                        if (char.IsLetterOrDigit(after)) { i += run; continue; }
                    }
                    // The closer is the last `width` of a longer run ("***" closes "*" with "**" literal before it is rare; take the end).
                    return i + run - width;
                }
                i += run;
                continue;
            }
            i++;
        }
        return -1;
    }

    /// <summary><c>[label](url "title")</c> starting at <paramref name="open"/>.</summary>
    private static bool TryLink(string s, int open, int end, out int labelEnd, out string url, out int next)
    {
        labelEnd = -1;
        url = "";
        next = open;
        var depth = 0;
        for (var i = open; i < end; i++)
        {
            var ch = s[i];
            if (ch == '\\') { i++; continue; }
            if (ch == '`')
            {
                var run = CountRun(s, i, end, '`');
                var close = FindRun(s, i + run, end, '`', run);
                if (close >= 0) i = close + run - 1;
                continue;
            }
            if (ch == '[') depth++;
            else if (ch == ']')
            {
                depth--;
                if (depth == 0) { labelEnd = i; break; }
            }
        }
        if (labelEnd < 0 || labelEnd + 1 >= end || s[labelEnd + 1] != '(') return false;
        var parens = 0;
        var j = labelEnd + 2;
        var urlEnd = -1;
        for (; j < end; j++)
        {
            var ch = s[j];
            if (ch == '(') parens++;
            else if (ch == ')')
            {
                if (parens == 0) { urlEnd = j; break; }
                parens--;
            }
            else if (ch == '\n') return false;
        }
        if (urlEnd < 0) return false;
        var target = s.Substring(labelEnd + 2, urlEnd - labelEnd - 2).Trim();
        var space = target.IndexOf(' ');
        if (space >= 0) target = target.Substring(0, space);
        if (target.StartsWith('<') && target.EndsWith('>') && target.Length >= 2) target = target.Substring(1, target.Length - 2);
        url = target;
        next = urlEnd + 1;
        return true;
    }

    /// <summary>Joins neighbouring runs with the same style and link.</summary>
    private static List<InlineRun> Merge(List<InlineRun> runs)
    {
        var merged = new List<InlineRun>(runs.Count);
        foreach (var run in runs)
        {
            if (run.Text.Length == 0) continue;
            if (merged.Count > 0 && merged[^1].Style == run.Style && merged[^1].Link == run.Link && !run.IsCode)
                merged[^1] = merged[^1] with { Text = merged[^1].Text + run.Text };
            else
                merged.Add(run);
        }
        return merged;
    }
}
