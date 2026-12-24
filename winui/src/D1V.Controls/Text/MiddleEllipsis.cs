namespace D1V.Controls.Text;

/// <summary>Cuts the middle out of a long path, keeping more of its end (the file name).</summary>
public static class MiddleEllipsis
{
    public const string Ellipsis = "…";

    /// <summary><paramref name="text"/> when it fits, else the longest "start…end" that does.</summary>
    public static string Fit(string text, Func<string, bool> fits)
    {
        if (fits(text)) return text;
        var low = 0;
        var high = text.Length - 1;
        while (low < high)
        {
            var middle = (low + high + 1) / 2;
            if (fits(Cut(text, middle))) low = middle;
            else high = middle - 1;
        }
        return Cut(text, low);
    }

    /// <summary>About <paramref name="kept"/> characters of <paramref name="text"/> around an ellipsis; a surrogate pair is never split.</summary>
    public static string Cut(string text, int kept)
    {
        if (kept >= text.Length) return text;
        var head = Math.Max(0, kept) * 2 / 5;
        var tail = Math.Max(0, kept) - head;
        if (head > 0 && char.IsHighSurrogate(text[head - 1])) head--;
        var start = text.Length - tail;
        if (start < text.Length && char.IsLowSurrogate(text[start])) start++;
        return text[..head] + Ellipsis + text[start..];
    }
}
