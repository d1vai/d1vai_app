namespace D1V.Workbench.Conversation;

/// <summary>What the live line tells of a streaming thought (LiveReasoningPreview in WorkbenchLiveLine.swift).</summary>
public static class LiveReasoning
{
    /// <summary>Lines the opened box shows.</summary>
    public const int LineCount = 5;

    /// <summary>Enough to fill the box at the widest transcript; only the end of a thought is read.</summary>
    public const int MaxCharacters = 900;

    /// <summary>The latest finished sentence or line, without Markdown marks; null before there is one.</summary>
    public static string? Headline(string text)
    {
        if (text.Length > MaxCharacters) text = text[^MaxCharacters..];
        string? latest = null;
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            var newline = c is '\n' or '\r';
            // A full stop ends a sentence before a space only: "main.dart", "2.0.7".
            var ends = newline || c is '。' or '！' or '？' || (c is '.' or '!' or '?' && i + 1 < text.Length && char.IsWhiteSpace(text[i + 1]));
            if (!ends) continue;
            var sentence = text[start..(newline ? i : i + 1)].Replace("**", "").Replace("`", "").Trim(' ', '\t', '#', '-', '*', '>');
            // Not the "1." of a list.
            if (sentence.Length >= 6) latest = sentence;
            start = i + 1;
        }
        return latest;
    }
}
