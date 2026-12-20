using D1V.Controls.Text;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace D1V.Controls.Theme;

/// <summary>
/// The colours of the D1V workbench for one theme: the warm neutral greys of the Mac app's
/// <c>WorkbenchTheme</c> for surfaces and text, the Windows accent colour for primary actions and
/// selection, and the system colours in high contrast. Brushes are created once per theme and
/// shared, so code-built controls stay cheap; controls pick the palette for their
/// <see cref="FrameworkElement.ActualTheme"/> and rebuild when it changes.
/// </summary>
public sealed class D1VPalette
{
    public bool IsHighContrast { get; private init; }
    public bool IsDark { get; private init; }

    public required SolidColorBrush Page { get; init; }
    public required SolidColorBrush Sidebar { get; init; }
    /// <summary>Raised surfaces: cards, the composer, menus.</summary>
    public required SolidColorBrush Surface { get; init; }
    /// <summary>Subtle filled areas: bubbles, tool rows, input fields.</summary>
    public required SolidColorBrush Fill { get; init; }
    public required SolidColorBrush Text { get; init; }
    public required SolidColorBrush SecondaryText { get; init; }
    public required SolidColorBrush TertiaryText { get; init; }
    public required SolidColorBrush SidebarText { get; init; }
    public required SolidColorBrush Hover { get; init; }
    public required SolidColorBrush Pressed { get; init; }
    public required SolidColorBrush SessionSelected { get; init; }
    public required SolidColorBrush Selected { get; init; }
    public required SolidColorBrush Divider { get; init; }
    public required SolidColorBrush Accent { get; init; }
    /// <summary>Text and glyphs on an accent fill.</summary>
    public required SolidColorBrush OnAccent { get; init; }
    public required SolidColorBrush AccentSoft { get; init; }
    public required SolidColorBrush Link { get; init; }

    public required SolidColorBrush Running { get; init; }
    public required SolidColorBrush Waiting { get; init; }
    public required SolidColorBrush Success { get; init; }
    public required SolidColorBrush Failure { get; init; }
    public required SolidColorBrush Idle { get; init; }

    public required SolidColorBrush CodeBackground { get; init; }
    public required SolidColorBrush InlineCodeBackground { get; init; }
    public required SolidColorBrush QuoteBar { get; init; }
    public required SolidColorBrush TableHeader { get; init; }
    public required SolidColorBrush TableStripe { get; init; }

    public required SolidColorBrush TooltipBackground { get; init; }
    public required SolidColorBrush TooltipText { get; init; }
    public required SolidColorBrush TooltipDetail { get; init; }
    public required SolidColorBrush TooltipBorder { get; init; }

    public required SolidColorBrush DiffAddedBackground { get; init; }
    public required SolidColorBrush DiffRemovedBackground { get; init; }
    public required SolidColorBrush DiffAddedHighlight { get; init; }
    public required SolidColorBrush DiffRemovedHighlight { get; init; }
    public required SolidColorBrush DiffHunkBackground { get; init; }
    public required SolidColorBrush DiffAddedText { get; init; }
    public required SolidColorBrush DiffRemovedText { get; init; }

    public required SolidColorBrush Transparent { get; init; }

    private Dictionary<SyntaxKind, SolidColorBrush> _syntax = new();
    private SolidColorBrush[] _sessionColors = [];

    /// <summary>The colour of a syntax token kind (GitHub's light and dark palettes).</summary>
    public SolidColorBrush Syntax(SyntaxKind kind) => _syntax[kind];

    /// <summary>One of twelve session tag colours; a session keeps its colour on every screen.</summary>
    public SolidColorBrush SessionColor(int index) => _sessionColors[((index % _sessionColors.Length) + _sessionColors.Length) % _sessionColors.Length];

    private static D1VPalette? _light, _dark, _contrast;
    private static readonly object Gate = new();

    /// <summary>The palette for <paramref name="theme"/>; high contrast wins when the system has it on.</summary>
    public static D1VPalette For(ElementTheme theme)
    {
        lock (Gate)
        {
            if (SystemTheme.IsHighContrast) return _contrast ??= BuildHighContrast();
            return theme == ElementTheme.Dark ? _dark ??= Build(dark: true) : _light ??= Build(dark: false);
        }
    }

    /// <summary>The palette for an element's current theme.</summary>
    public static D1VPalette For(FrameworkElement element) => For(element.ActualTheme);

    /// <summary>Drops cached palettes (the accent colour or contrast setting changed).</summary>
    public static void Reset()
    {
        lock (Gate) { _light = _dark = _contrast = null; }
    }

    private static SolidColorBrush B(uint rgb, double alpha = 1) =>
        new(Color.FromArgb((byte)Math.Round(alpha * 255), (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb));

    private static SolidColorBrush B(Color color, double alpha = 1) =>
        new(Color.FromArgb((byte)Math.Round(alpha * color.A), color.R, color.G, color.B));

    private static D1VPalette Build(bool dark)
    {
        uint Pick(uint light, uint darkValue) => dark ? darkValue : light;
        double PickA(double light, double darkValue) => dark ? darkValue : light;
        var ink = Pick(0x37352F, 0xFFFFFF);
        var accent = SystemTheme.Accent(dark);
        var palette = new D1VPalette
        {
            IsDark = dark,
            Page = B(Pick(0xFFFFFF, 0x191919)),
            Sidebar = B(Pick(0xF7F7F5, 0x202020)),
            Surface = B(Pick(0xFFFFFF, 0x252525)),
            Fill = B(Pick(0xF1F1EF, 0x2C2C2C)),
            Text = B(Pick(0x37352F, 0xD4D4D4)),
            SecondaryText = B(Pick(0x787774, 0x9B9B9B)),
            TertiaryText = B(Pick(0xA5A29C, 0x6B6B6B)),
            SidebarText = B(Pick(0x5F5E5B, 0xB4B4B4)),
            Hover = B(ink, PickA(0.06, 0.055)),
            Pressed = B(ink, PickA(0.12, 0.10)),
            SessionSelected = B(ink, PickA(0.135, 0.18)),
            Selected = B(ink, 0.08),
            Divider = B(ink, PickA(0.09, 0.094)),
            Accent = B(accent),
            OnAccent = B(dark ? 0x000000u : 0xFFFFFFu),
            AccentSoft = B(accent, 0.14),
            Link = B(Pick(0x2383E2, 0x529CCA)),
            Running = B(Pick(0x2383E2, 0x529CCA)),
            Waiting = B(Pick(0xD9730D, 0xFFA344)),
            Success = B(Pick(0x0F7B6C, 0x4DAB9A)),
            Failure = B(Pick(0xE03E3E, 0xFF7369)),
            Idle = B(Pick(0xA5A29C, 0x6B6B6B)),
            CodeBackground = B(Pick(0xF7F6F3, 0x202020)),
            InlineCodeBackground = dark ? B(0xFFFFFF, 0.085) : B(0x878378, 0.15),
            QuoteBar = B(ink, PickA(0.22, 0.25)),
            TableHeader = B(ink, PickA(0.04, 0.05)),
            TableStripe = B(ink, PickA(0.018, 0.022)),
            TooltipBackground = B(0x1C1C1C),
            TooltipText = B(0xFFFFFF),
            TooltipDetail = B(0xFFFFFF, 0.72),
            TooltipBorder = B(0xFFFFFF, 0.13),
            DiffAddedBackground = dark ? B(0x2EA043, 0.15) : B(0x1A7F37, 0.10),
            DiffRemovedBackground = dark ? B(0xF85149, 0.15) : B(0xCF222E, 0.09),
            DiffAddedHighlight = dark ? B(0x2EA043, 0.40) : B(0x1A7F37, 0.25),
            DiffRemovedHighlight = dark ? B(0xF85149, 0.40) : B(0xCF222E, 0.22),
            DiffHunkBackground = dark ? B(0x388BFD, 0.12) : B(0x0969DA, 0.07),
            DiffAddedText = B(Pick(0x116329, 0x7EE787)),
            DiffRemovedText = B(Pick(0x82071E, 0xFFA198)),
            Transparent = new SolidColorBrush(Colors.Transparent),
        };
        palette._syntax = new Dictionary<SyntaxKind, SolidColorBrush>
        {
            [SyntaxKind.Keyword] = B(Pick(0xCF222E, 0xFF7B72)),
            [SyntaxKind.String] = B(Pick(0x0A3069, 0xA5D6FF)),
            [SyntaxKind.Comment] = B(Pick(0x6E7781, 0x8B949E)),
            [SyntaxKind.Number] = B(Pick(0x0550AE, 0x79C0FF)),
            [SyntaxKind.Type] = B(Pick(0x953800, 0xFFA657)),
            [SyntaxKind.Property] = B(Pick(0x116329, 0x7EE787)),
            [SyntaxKind.Inserted] = B(Pick(0x116329, 0x7EE787)),
            [SyntaxKind.Deleted] = B(Pick(0x82071E, 0xFFA198)),
            [SyntaxKind.Meta] = B(Pick(0x8250DF, 0xD2A8FF)),
        };
        uint[] light = [0xE03E3E, 0xD9730D, 0xCB912F, 0x6C9B23, 0x0F7B6C, 0x0B8A9E, 0x2383E2, 0x4B5FD6, 0x9065B0, 0xC14C8A, 0x9F6B53, 0x787774];
        uint[] darks = [0xFF7369, 0xFFA344, 0xFFDC49, 0x9DCC5B, 0x4DAB9A, 0x4FC3D6, 0x529CCA, 0x8A9BF2, 0x9A6DD7, 0xE255A1, 0xBA856F, 0x9B9B9B];
        palette._sessionColors = (dark ? darks : light).Select(c => B(c)).ToArray();
        return palette;
    }

    /// <summary>High contrast: only the user's system colours, no translucent fills.</summary>
    private static D1VPalette BuildHighContrast()
    {
        var window = SystemTheme.Resource("SystemColorWindowColor", Colors.Black);
        var text = SystemTheme.Resource("SystemColorWindowTextColor", Colors.White);
        var highlight = SystemTheme.Resource("SystemColorHighlightColor", Colors.Cyan);
        var highlightText = SystemTheme.Resource("SystemColorHighlightTextColor", Colors.Black);
        var hotlight = SystemTheme.Resource("SystemColorHotlightColor", Colors.Yellow);
        var gray = SystemTheme.Resource("SystemColorGrayTextColor", Colors.Gray);
        var button = SystemTheme.Resource("SystemColorButtonFaceColor", window);
        var buttonText = SystemTheme.Resource("SystemColorButtonTextColor", text);
        SolidColorBrush W() => new(window);
        SolidColorBrush T() => new(text);
        var palette = new D1VPalette
        {
            IsHighContrast = true,
            IsDark = true,
            Page = W(), Sidebar = W(), Surface = W(), Fill = new(button), Text = T(), SecondaryText = T(), TertiaryText = new(gray),
            SidebarText = T(), SessionSelected = new(highlight), Hover = new(highlight), Pressed = new(highlight), Selected = new(highlight), Divider = new(buttonText),
            Accent = new(highlight), OnAccent = new(highlightText), AccentSoft = W(), Link = new(hotlight),
            Running = new(highlight), Waiting = new(highlight), Success = T(), Failure = T(), Idle = new(gray),
            CodeBackground = W(), InlineCodeBackground = W(), QuoteBar = T(), TableHeader = W(), TableStripe = W(),
            TooltipBackground = W(), TooltipText = T(), TooltipDetail = T(), TooltipBorder = T(),
            DiffAddedBackground = W(), DiffRemovedBackground = W(), DiffAddedHighlight = new(highlight), DiffRemovedHighlight = new(highlight),
            DiffHunkBackground = W(), DiffAddedText = T(), DiffRemovedText = T(),
            Transparent = new SolidColorBrush(Colors.Transparent),
        };
        palette._syntax = Enum.GetValues<SyntaxKind>().ToDictionary(k => k, _ => T());
        palette._sessionColors = [T()];
        return palette;
    }
}

/// <summary>System settings the controls follow: accent colour, high contrast, animations.</summary>
public static class SystemTheme
{
    private static readonly UISettings Settings = new();
    private static readonly AccessibilitySettings Accessibility = new();

    public static bool IsHighContrast
    {
        get
        {
            try { return Accessibility.HighContrast; }
            catch { return false; }
        }
    }

    /// <summary>False when the user turned animation effects off (Settings → Accessibility → Visual effects).</summary>
    public static bool AnimationsEnabled
    {
        get
        {
            try { return Settings.AnimationsEnabled; }
            catch { return true; }
        }
    }

    /// <summary>The accent shade Fluent uses for fills in this theme (AccentDark1 on light, AccentLight2 on dark).</summary>
    public static Color Accent(bool dark)
    {
        try { return Settings.GetColorValue(dark ? UIColorType.AccentLight2 : UIColorType.AccentDark1); }
        catch { return dark ? Color.FromArgb(255, 0x99, 0xEB, 0xFF) : Color.FromArgb(255, 0x00, 0x5F, 0xB8); }
    }

    /// <summary>The text scale factor (Settings → Accessibility → Text size), 1.0–2.25.</summary>
    public static double TextScaleFactor
    {
        get
        {
            try { return Settings.TextScaleFactor; }
            catch { return 1; }
        }
    }

    internal static Color Resource(string key, Color fallback)
    {
        try
        {
            if (Application.Current?.Resources.TryGetValue(key, out var value) == true && value is Color color) return color;
        }
        catch { }
        return fallback;
    }
}
