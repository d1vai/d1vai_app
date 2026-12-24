namespace D1V.Controls.Text;

/// <summary>
/// Which East Asian font comes first in a font list. Han characters are shared by Chinese and
/// Japanese but drawn differently, and the first font that has them wins: text with kana is
/// Japanese and takes Yu Gothic before YaHei, text with hangul takes Malgun Gothic.
/// </summary>
public static class ScriptFonts
{
    private const string Japanese = "Yu Gothic UI";
    private const string Korean = "Malgun Gothic";

    /// <summary><paramref name="families"/> (a XAML font list) reordered for <paramref name="text"/>.</summary>
    public static string Order(string families, string text)
    {
        var first = Preferred(text);
        if (first is null) return families;
        var list = families.Split(',', StringSplitOptions.TrimEntries).ToList();
        list.Remove(first);
        var han = list.FindIndex(f => f.StartsWith("Microsoft YaHei", StringComparison.Ordinal));
        list.Insert(han < 0 ? list.Count : han, first);
        return string.Join(", ", list);
    }

    /// <summary>The font to put first for this text; null when the usual order is right.</summary>
    public static string? Preferred(string text)
    {
        foreach (var c in text)
        {
            // Hiragana and katakana, without the middle dot and long vowel mark Chinese text also uses.
            if (c is >= '\u3041' and <= '\u309F' or >= '\u30A1' and <= '\u30FA') return Japanese;
            if (c is >= '\uAC00' and <= '\uD7A3' or >= '\u3131' and <= '\u318E') return Korean;
        }
        return null;
    }
}
