using System.Globalization;

namespace D1V.Platform.Terminal.Vt;

[Flags]
public enum CellFlags : ushort
{
    None = 0,
    Bold = 1,
    Dim = 2,
    Italic = 4,
    Underline = 8,
    Inverse = 16,
    Strikethrough = 32,
    Invisible = 64,
    Blink = 128,
    /// <summary>The first cell of a double-width character.</summary>
    Wide = 256,
    /// <summary>The second (empty) cell of a double-width character.</summary>
    WideTrail = 512,
    DoubleUnderline = 1024,
}

/// <summary>
/// A terminal colour: the default, one of the 256 palette entries, or 24-bit RGB.
/// Encoded in one uint: 0 default, 0x01_0000nn palette, 0x02_RRGGBB true colour.
/// </summary>
public readonly record struct TermColor(uint Value)
{
    public static readonly TermColor Default = new(0);

    public static TermColor Indexed(int index) => new(0x0100_0000u | (uint)(index & 0xFF));

    public static TermColor Rgb(int r, int g, int b) => new(0x0200_0000u | ((uint)(r & 0xFF) << 16) | ((uint)(g & 0xFF) << 8) | (uint)(b & 0xFF));

    public bool IsDefault => Value == 0;
    public bool IsIndexed => (Value >> 24) == 1;
    public bool IsRgb => (Value >> 24) == 2;
    public int Index => (int)(Value & 0xFF);
    public byte R => (byte)(Value >> 16);
    public byte G => (byte)(Value >> 8);
    public byte B => (byte)Value;

    public override string ToString() => IsDefault ? "default" : IsIndexed ? $"#{Index}" : $"rgb({R},{G},{B})";
}

/// <summary>One cell of the grid. <see cref="Code"/> 0 is an empty cell (drawn as a space).</summary>
public struct TerminalCell
{
    public int Code;
    /// <summary>Combining marks (or a ZWJ sequence) following <see cref="Code"/>, rare.</summary>
    public string? Combining;
    public TermColor Foreground;
    public TermColor Background;
    public CellFlags Flags;

    public static TerminalCell Blank(TermColor background) => new() { Background = background };

    public readonly string Text => Code == 0 ? " " : Combining is null ? char.ConvertFromUtf32(Code) : char.ConvertFromUtf32(Code) + Combining;

    public readonly bool IsEmpty => Code == 0 || Code == ' ';
}

/// <summary>A row of cells; <see cref="Wrapped"/> when the text continues on the next row (soft wrap).</summary>
public sealed class TerminalLine
{
    public TerminalCell[] Cells;
    public bool Wrapped;

    public TerminalLine(int columns, TermColor background = default)
    {
        Cells = new TerminalCell[columns];
        if (!background.IsDefault) Array.Fill(Cells, TerminalCell.Blank(background));
    }

    public int Length => Cells.Length;

    public void Resize(int columns)
    {
        if (columns == Cells.Length) return;
        Array.Resize(ref Cells, columns);
        // Never leave half a wide character at the edge.
        if (columns > 0 && (Cells[columns - 1].Flags & CellFlags.Wide) != 0) Cells[columns - 1] = default;
    }

    public void Clear(int from, int to, TermColor background)
    {
        from = Math.Max(0, from);
        to = Math.Min(Cells.Length, to);
        for (var i = from; i < to; i++) Cells[i] = TerminalCell.Blank(background);
    }

    /// <summary>The row's text without trailing blanks; wide characters count once.</summary>
    public string ToText(int from = 0, int to = int.MaxValue)
    {
        var sb = new System.Text.StringBuilder();
        to = Math.Min(to, Cells.Length);
        for (var i = Math.Max(0, from); i < to; i++)
        {
            ref var c = ref Cells[i];
            if ((c.Flags & CellFlags.WideTrail) != 0) continue;
            sb.Append(c.Text);
        }
        return sb.ToString().TrimEnd(' ');
    }

    public override string ToString() => ToText();
}

/// <summary>Display width of a code point: 0 (combining), 1, or 2 (East Asian wide, emoji).</summary>
public static class CharWidth
{
    // East Asian Wide (W) and Fullwidth (F) ranges, plus emoji with default emoji presentation.
    private static readonly (int Start, int End)[] Wide =
    [
        (0x1100, 0x115F), (0x231A, 0x231B), (0x2329, 0x232A), (0x23E9, 0x23EC), (0x23F0, 0x23F0), (0x23F3, 0x23F3),
        (0x25FD, 0x25FE), (0x2614, 0x2615), (0x2648, 0x2653), (0x267F, 0x267F), (0x2693, 0x2693), (0x26A1, 0x26A1),
        (0x26AA, 0x26AB), (0x26BD, 0x26BE), (0x26C4, 0x26C5), (0x26CE, 0x26CE), (0x26D4, 0x26D4), (0x26EA, 0x26EA),
        (0x26F2, 0x26F3), (0x26F5, 0x26F5), (0x26FA, 0x26FA), (0x26FD, 0x26FD), (0x2705, 0x2705), (0x270A, 0x270B),
        (0x2728, 0x2728), (0x274C, 0x274C), (0x274E, 0x274E), (0x2753, 0x2755), (0x2757, 0x2757), (0x2795, 0x2797),
        (0x27B0, 0x27B0), (0x27BF, 0x27BF), (0x2B1B, 0x2B1C), (0x2B50, 0x2B50), (0x2B55, 0x2B55),
        (0x2E80, 0x303E), (0x3041, 0x33FF), (0x3400, 0x4DBF), (0x4E00, 0x9FFF), (0xA000, 0xA4CF), (0xA960, 0xA97F),
        (0xAC00, 0xD7A3), (0xF900, 0xFAFF), (0xFE10, 0xFE19), (0xFE30, 0xFE6F), (0xFF00, 0xFF60), (0xFFE0, 0xFFE6),
        (0x16FE0, 0x16FE4), (0x17000, 0x18AFF), (0x1B000, 0x1B2FF), (0x1F004, 0x1F004), (0x1F0CF, 0x1F0CF),
        (0x1F18E, 0x1F18E), (0x1F191, 0x1F19A), (0x1F200, 0x1F202), (0x1F210, 0x1F23B), (0x1F240, 0x1F248),
        (0x1F250, 0x1F251), (0x1F260, 0x1F265), (0x1F300, 0x1F320), (0x1F32D, 0x1F335), (0x1F337, 0x1F37C),
        (0x1F37E, 0x1F393), (0x1F3A0, 0x1F3CA), (0x1F3CF, 0x1F3D3), (0x1F3E0, 0x1F3F0), (0x1F3F4, 0x1F3F4),
        (0x1F3F8, 0x1F43E), (0x1F440, 0x1F440), (0x1F442, 0x1F4FC), (0x1F4FF, 0x1F53D), (0x1F54B, 0x1F54E),
        (0x1F550, 0x1F567), (0x1F57A, 0x1F57A), (0x1F595, 0x1F596), (0x1F5A4, 0x1F5A4), (0x1F5FB, 0x1F64F),
        (0x1F680, 0x1F6C5), (0x1F6CC, 0x1F6CC), (0x1F6D0, 0x1F6D2), (0x1F6D5, 0x1F6D7), (0x1F6DC, 0x1F6DF),
        (0x1F6EB, 0x1F6EC), (0x1F6F4, 0x1F6FC), (0x1F7E0, 0x1F7EB), (0x1F7F0, 0x1F7F0), (0x1F90C, 0x1F93A),
        (0x1F93C, 0x1F945), (0x1F947, 0x1F9FF), (0x1FA70, 0x1FAFF), (0x20000, 0x2FFFD), (0x30000, 0x3FFFD),
    ];

    public static int Of(int cp)
    {
        if (cp < 0x300) return cp < 0x20 || (cp >= 0x7F && cp < 0xA0) ? 0 : 1;
        if (cp == 0x200D || (cp >= 0xFE00 && cp <= 0xFE0F) || (cp >= 0xE0100 && cp <= 0xE01EF)) return 0;
        var category = CharUnicodeInfo.GetUnicodeCategory(cp);
        if (category is UnicodeCategory.NonSpacingMark or UnicodeCategory.EnclosingMark or UnicodeCategory.Format) return 0;
        if (cp >= 0x1160 && cp <= 0x11FF) return 0; // Hangul medial vowels and final consonants combine.
        return IsWide(cp) ? 2 : 1;
    }

    private static bool IsWide(int cp)
    {
        int lo = 0, hi = Wide.Length - 1;
        while (lo <= hi)
        {
            var mid = (lo + hi) >> 1;
            if (cp < Wide[mid].Start) hi = mid - 1;
            else if (cp > Wide[mid].End) lo = mid + 1;
            else return true;
        }
        return false;
    }
}
