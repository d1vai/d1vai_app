namespace D1V.Controls.Text;

/// <summary>A rectangle of a text block, in its own coordinates.</summary>
public readonly record struct TextBox2D(double Left, double Top, double Right, double Height);

/// <summary>
/// The geometry of the rounded backgrounds behind inline code, as the Mac app draws them: one per
/// line the code is on, a little wider than its letters, lower than the line so two lines of code
/// never touch, and never outside the text column.
/// </summary>
public static class CodePills
{
    /// <summary>The room around the letters; the same amount is added as spacing before and after the code.</summary>
    public static double Padding(double codeSize) => Math.Round(codeSize / 0.9 * 0.3);

    /// <summary>
    /// <paramref name="characters"/> are the boxes of the code's characters in reading order (the last
    /// one includes the spacing added after it); <paramref name="width"/> is the text column's.
    /// </summary>
    public static List<TextBox2D> Layout(IReadOnlyList<TextBox2D> characters, double codeSize, double width)
    {
        var lines = new List<TextBox2D>();
        foreach (var box in characters)
        {
            if (box.Right < box.Left) continue;
            if (lines.Count > 0 && Math.Abs(lines[^1].Top - box.Top) < box.Height / 2)
            {
                var line = lines[^1];
                lines[^1] = line with { Left = Math.Min(line.Left, box.Left), Right = Math.Max(line.Right, box.Right) };
            }
            else lines.Add(box);
        }
        var pad = Padding(codeSize);
        var height = Math.Round(codeSize * 1.35);
        for (var i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            var left = Math.Max(0, line.Left - pad * 0.75);
            // The last line ends with the spacing after the code, which is mostly gap to the next word.
            var right = line.Right + (i == lines.Count - 1 ? -pad * 0.25 : pad * 0.5);
            right = Math.Min(width, right);
            lines[i] = new TextBox2D(left, Math.Round(line.Top + (line.Height - height) / 2), Math.Max(left, right), height);
        }
        return lines;
    }

    /// <summary>Where the last character of <paramref name="text"/> starts (a surrogate pair or an accent stays whole).</summary>
    public static int LastElementStart(string text)
    {
        if (text.Length == 0) return 0;
        var starts = System.Globalization.StringInfo.ParseCombiningCharacters(text);
        return starts.Length == 0 ? 0 : starts[^1];
    }
}
