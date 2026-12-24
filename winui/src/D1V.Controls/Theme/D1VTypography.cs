using Microsoft.UI.Text;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls.Theme;

/// <summary>
/// Type scale of the workbench (the Mac app's <c>WorkbenchTheme.Fonts</c>): body 15, row title 14,
/// caption and mono 13. Sizes are effective pixels and grow with the system text size setting
/// (every TextBlock keeps <c>IsTextScaleFactorEnabled</c>).
/// </summary>
public static class D1VTypography
{
    public const double Body = 15;
    /// <summary>Quiet one-line rows of the transcript: step groups, markers, the live status.</summary>
    public const double Step = 14;
    public const double RowTitle = 14;
    public const double Caption = 13;
    public const double Mono = 13;
    public const double Chip = 11;
    public const double SectionLabel = 12;
    public const double RowIcon = 12;
    public const double Chevron = 9;
    public const double PageTitle = 22;

    /// <summary>Segoe UI Variable for text, with Chinese and emoji fallbacks named explicitly.</summary>
    public static readonly FontFamily Text = new(TextFamilies);
    private const string TextFamilies = "Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI, Microsoft JhengHei UI, Yu Gothic UI, Malgun Gothic, Segoe UI Emoji, Segoe UI Symbol";

    /// <summary><see cref="Text"/> with the fallback order that suits <paramref name="sample"/> (Japanese, Korean).</summary>
    public static FontFamily TextFor(string sample) =>
        D1V.Controls.Text.ScriptFonts.Order(TextFamilies, sample) is var order && order == TextFamilies ? Text : new FontFamily(order);
    public static readonly FontFamily Display = new("Segoe UI Variable Display, Segoe UI, Microsoft YaHei UI, Segoe UI Emoji");
    /// <summary>Cascadia Mono (Windows 11), then Cascadia Code and Consolas; YaHei for CJK inside code.</summary>
    public static readonly FontFamily Code = new("Cascadia Mono, Cascadia Code, Consolas, Courier New, Microsoft YaHei UI, Segoe UI Emoji");
    /// <summary>Segoe Fluent Icons on Windows 11, MDL2 Assets on Windows 10.</summary>
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static readonly Windows.UI.Text.FontWeight Regular = FontWeights.Normal;
    public static readonly Windows.UI.Text.FontWeight Medium = FontWeights.Medium;
    public static readonly Windows.UI.Text.FontWeight SemiBold = FontWeights.SemiBold;
    public static readonly Windows.UI.Text.FontWeight Bold = FontWeights.Bold;

    /// <summary>Line height of body text, about 1.45 × the font size.</summary>
    public static double LineHeight(double size) => Math.Round(size * 1.45);
}

/// <summary>Segoe Fluent Icons code points used by the controls.</summary>
public static class Glyph
{
    public const string Copy = "";
    public const string Check = "";
    public const string Close = "";
    public const string Edit = "";
    public const string Undo = "";
    public const string Add = "";
    public const string ChevronRight = "";
    public const string ChevronDown = "";
    public const string ChevronLeft = "";
    public const string Search = "";
    public const string Terminal = "";
    public const string Globe = "";
    public const string Document = "";
    public const string Folder = "";
    public const string FolderOpen = "";
    public const string Attach = "";
    public const string More = "";
    public const string Info = "";
    public const string Warning = "";
    public const string Error = "";
    public const string Message = "";
    public const string Chat = "";
    public const string Speaker = "";
    public const string StopSpeaking = "";
    public const string Flag = "";
    public const string Clock = "";
    public const string Upload = "";
    public const string Up = "";
    public const string List = "";
    public const string Wrench = "";
    public const string Lightbulb = "";
    public const string Permissions = "";
    public const string Shield = "";
    public const string Completed = "";
    public const string Picture = "";
    public const string Code = "";
    public const string Robot = "";
    public const string Moon = "";
    public const string Archive = "";
    public const string Compress = "";
    public const string Apps = "";
    public const string Link = "";
    public const string Page = "";
    public const string Settings = "";
    public const string Bell = "";
    public const string Inbox = "";
    public const string Pin = "";
    public const string Refresh = "";
    public const string Stop = "\uE71A";
    public const string Hide = "\uED1A";
    public const string Tasks = "\uE9D5";
    public const string Play = "";
    public const string Filter = "";
    public const string Download = "";
    public const string Branch = "";
}
