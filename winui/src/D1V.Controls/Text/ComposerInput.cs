namespace D1V.Controls.Text;

/// <summary>Keys the composer cares about, independent of the UI framework's key enum.</summary>
public enum ComposerKey { Enter, Tab, Escape, Up, Down, Other }

/// <summary>What the composer does with a key press.</summary>
public enum ComposerKeyAction
{
    /// <summary>Not ours: the text box handles it (typing, IME composition, caret moves).</summary>
    None,
    Send,
    /// <summary>Queue the message until the running turn ends (Ctrl+Enter).</summary>
    Queue,
    InsertNewline,
    SuggestionPrevious,
    SuggestionNext,
    SuggestionAccept,
    SuggestionDismiss,
}

/// <summary>A <c>/command</c> or <c>@mention</c> being typed before the caret.</summary>
/// <param name="Trigger"><c>'/'</c> or <c>'@'</c>.</param>
/// <param name="Start">Index of the trigger character.</param>
/// <param name="Query">Text typed after the trigger, up to the caret.</param>
public readonly record struct ComposerTrigger(char Trigger, int Start, string Query)
{
    public int End => Start + 1 + Query.Length;
}

/// <summary>Pure input rules of the composer, kept out of the control so they can be unit tested.</summary>
public static class ComposerInput
{
    /// <summary>
    /// Enter sends, Shift+Enter inserts a newline, Ctrl+Enter queues. While an IME composition is
    /// open (Chinese, Japanese input) Enter commits the composition and must never send. With the
    /// suggestion popup open, arrows move, Enter/Tab accept and Escape closes it.
    /// </summary>
    public static ComposerKeyAction Decide(ComposerKey key, bool shift, bool control, bool alt, bool imeComposing, bool popupOpen)
    {
        if (imeComposing) return ComposerKeyAction.None;
        if (popupOpen)
        {
            switch (key)
            {
                case ComposerKey.Up: return ComposerKeyAction.SuggestionPrevious;
                case ComposerKey.Down: return ComposerKeyAction.SuggestionNext;
                case ComposerKey.Tab when !shift && !control:
                case ComposerKey.Enter when !shift && !control && !alt:
                    return ComposerKeyAction.SuggestionAccept;
                case ComposerKey.Escape: return ComposerKeyAction.SuggestionDismiss;
            }
        }
        if (key != ComposerKey.Enter || alt) return ComposerKeyAction.None;
        if (shift) return ComposerKeyAction.InsertNewline;
        if (control) return ComposerKeyAction.Queue;
        return ComposerKeyAction.Send;
    }

    /// <summary>
    /// The trigger being typed at <paramref name="caret"/>: a <c>/</c> that starts the message, or an
    /// <c>@</c> at the start or after whitespace, followed by non-space characters up to the caret.
    /// </summary>
    public static ComposerTrigger? FindTrigger(string text, int caret)
    {
        if (caret < 0 || caret > text.Length) return null;
        var i = caret - 1;
        while (i >= 0)
        {
            var c = text[i];
            if (char.IsWhiteSpace(c)) return null;
            if (c == '@')
            {
                if (i == 0 || char.IsWhiteSpace(text[i - 1])) return new ComposerTrigger('@', i, text.Substring(i + 1, caret - i - 1));
                return null;
            }
            if (c == '/')
            {
                // A command is the first thing in the message (leading whitespace allowed).
                if (text.AsSpan(0, i).Trim().Length == 0) return new ComposerTrigger('/', i, text.Substring(i + 1, caret - i - 1));
                // A "/" inside a path ("@src/lib") belongs to the mention: keep scanning back.
            }
            i--;
        }
        return null;
    }

    /// <summary>Replaces the trigger and its query with <paramref name="replacement"/> and a trailing space.</summary>
    public static (string Text, int Caret) ApplySuggestion(string text, ComposerTrigger trigger, string replacement)
    {
        var end = Math.Min(text.Length, trigger.End);
        var after = text.Substring(end);
        var insert = replacement + (after.StartsWith(' ') ? "" : " ");
        var result = text.Substring(0, trigger.Start) + insert + after;
        return (result, trigger.Start + insert.Length + (after.StartsWith(' ') ? 1 : 0));
    }

    /// <summary>Next highlighted index in a popup list of <paramref name="count"/> items, wrapping.</summary>
    public static int MoveSelection(int current, int delta, int count)
    {
        if (count <= 0) return -1;
        if (current < 0) return delta >= 0 ? 0 : count - 1;
        return ((current + delta) % count + count) % count;
    }

    /// <summary>
    /// Height of the growing text box: one line minimum, <paramref name="maxLines"/> maximum, after
    /// which the box scrolls. <paramref name="lineHeight"/> already includes text scaling.
    /// </summary>
    public static double TextBoxHeight(int lines, double lineHeight, double verticalPadding, int maxLines = 8) =>
        Math.Clamp(lines, 1, maxLines) * lineHeight + verticalPadding;

    /// <summary>Text with whitespace only is not sent unless there are attachments.</summary>
    public static bool CanSend(string text, int attachmentCount, bool busy) =>
        !busy && (attachmentCount > 0 || !string.IsNullOrWhiteSpace(text));

    /// <summary>Items whose title or detail contains every character of <paramref name="query"/> in order, best first.</summary>
    public static List<T> Filter<T>(IEnumerable<T> items, string query, Func<T, string> title)
    {
        if (string.IsNullOrEmpty(query)) return items.ToList();
        var scored = new List<(T Item, int Score, int Order)>();
        var order = 0;
        foreach (var item in items)
        {
            var name = title(item);
            var score = Score(name, query);
            if (score > 0) scored.Add((item, score, order));
            order++;
        }
        return scored.OrderByDescending(s => s.Score).ThenBy(s => s.Order).Select(s => s.Item).ToList();
    }

    /// <summary>Prefix match beats substring beats in-order characters; 0 is no match.</summary>
    public static int Score(string candidate, string query)
    {
        if (candidate.StartsWith(query, StringComparison.OrdinalIgnoreCase)) return 3;
        if (candidate.Contains(query, StringComparison.OrdinalIgnoreCase)) return 2;
        var j = 0;
        foreach (var c in candidate)
            if (j < query.Length && char.ToLowerInvariant(c) == char.ToLowerInvariant(query[j])) j++;
        return j == query.Length ? 1 : 0;
    }
}
