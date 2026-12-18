using D1V.Controls.Markdown;
using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace D1V.Controls;

/// <summary>Glyphs for files by extension (shell icons would cost a COM call per row).</summary>
public static class FileGlyphs
{
    public static string For(string name, bool directory)
    {
        if (directory) return Glyph.Folder;
        var extension = System.IO.Path.GetExtension(name).ToLowerInvariant();
        return extension switch
        {
            ".png" or ".jpg" or ".jpeg" or ".gif" or ".webp" or ".bmp" or ".ico" or ".svg" => Glyph.Picture,
            ".md" or ".txt" or ".rst" => Glyph.Page,
            ".json" or ".yaml" or ".yml" or ".toml" or ".ini" or ".env" or ".xml" or ".csproj" or ".sln" => Glyph.Settings,
            ".zip" or ".tar" or ".gz" or ".7z" => Glyph.Archive,
            "" => Glyph.Document,
            _ when SyntaxTokenizer.Language(extension.TrimStart('.')) is not null => Glyph.Code,
            _ => Glyph.Document,
        };
    }

    public static bool IsImage(string path) => System.IO.Path.GetExtension(path).ToLowerInvariant() is ".png" or ".jpg" or ".jpeg" or ".gif" or ".webp" or ".bmp" or ".ico";
}

/// <summary>
/// A file's contents: highlighted text with line numbers (virtualized: only visible lines are
/// realized) or an image. Large files are cut at <see cref="MaxBytes"/> with a note.
/// </summary>
public sealed class FilePreview : D1VControl
{
    public static readonly DependencyProperty PathProperty = Register<FilePreview, string?>(nameof(Path));
    public static readonly DependencyProperty ContentTextProperty = Register<FilePreview, string?>(nameof(ContentText));

    /// <summary>The file's path (for the title, language and images).</summary>
    public string? Path { get => (string?)GetValue(PathProperty); set => SetValue(PathProperty, value); }
    /// <summary>Text to show; when null and <see cref="Path"/> is a text file, it is read from disk.</summary>
    public string? ContentText { get => (string?)GetValue(ContentTextProperty); set => SetValue(ContentTextProperty, value); }

    public const int MaxBytes = 2 * 1024 * 1024;

    protected override UIElement Build()
    {
        var p = Palette;
        var path = Path;
        if (path is null) return new EmptyState { Glyph = Glyph.Page, Title = Strings.Get("NoFileSelected") };
        var name = System.IO.Path.GetFileName(path);
        var title = UI.Text(name, D1VTypography.Caption, p.Text, D1VTypography.Medium);
        var folder = UI.Text(System.IO.Path.GetDirectoryName(path) ?? "", D1VTypography.Caption, p.TertiaryText);
        folder.TextTrimming = TextTrimming.CharacterEllipsis;
        var header = UI.Columns("auto,*", 8, title, folder);
        header.Padding = new Thickness(12, 8, 12, 8);
        var headerBorder = new Border { Child = header, BorderBrush = p.Divider, BorderThickness = new Thickness(0, 0, 0, 1) };

        FrameworkElement body;
        if (FileGlyphs.IsImage(path) && ContentText is null)
        {
            var image = new Image { Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top };
            if (File.Exists(path)) image.Source = new BitmapImage(new Uri(System.IO.Path.GetFullPath(path)));
            AutomationProperties.SetName(image, name);
            body = new ScrollViewer
            {
                Content = image,
                ZoomMode = ZoomMode.Enabled,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(12),
            };
        }
        else
        {
            var (text, truncated) = ReadText(path);
            body = new CodeLinesView(text, SyntaxTokenizer.Language(System.IO.Path.GetExtension(path).TrimStart('.')), p);
            if (truncated)
            {
                var note = UI.Text(Strings.Get("PreviewTruncated"), D1VTypography.Caption, p.TertiaryText);
                note.Margin = new Thickness(12, 4, 12, 4);
                body = UI.Column(0, note, body);
            }
        }
        var grid = new Grid { Background = p.Page };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.Children.Add(headerBorder);
        grid.Children.Add(body.At(1));
        return grid;
    }

    private (string Text, bool Truncated) ReadText(string path)
    {
        if (ContentText is { } given) return given.Length > MaxBytes ? (given[..MaxBytes], true) : (given, false);
        try
        {
            using var stream = File.OpenRead(path);
            var buffer = new byte[Math.Min(stream.Length, MaxBytes)];
            var read = stream.Read(buffer, 0, buffer.Length);
            if (Array.IndexOf(buffer, (byte)0, 0, Math.Min(read, 8000)) >= 0) return (Strings.Get("BinaryFile"), false);
            return (System.Text.Encoding.UTF8.GetString(buffer, 0, read), stream.Length > MaxBytes);
        }
        catch (Exception error)
        {
            return (error.Message, false);
        }
    }
}

/// <summary>Virtualized code with line numbers: one fixed-height row per line, highlighted when realized.</summary>
internal sealed class CodeLinesView : UserControl
{
    public CodeLinesView(string text, string? language, D1VPalette p)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var fontSize = D1VTypography.Mono;
        var rowHeight = Math.Round(fontSize * 1.6);
        var digits = Math.Max(3, lines.Length.ToString().Length);
        var probe = new TextBlock { FontFamily = D1VTypography.Code, FontSize = fontSize, Text = new string('0', 100) };
        probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var charWidth = probe.DesiredSize.Width > 0 ? probe.DesiredSize.Width / 100 : fontSize * 0.6;
        var longest = lines.Length == 0 ? 0 : lines.Max(l => l.Length + l.Count(c => c == '\t') * 3);
        var numberWidth = digits * charWidth + 16;
        var width = numberWidth + 12 + (longest + 2) * charWidth * Math.Max(1, SystemTheme.TextScaleFactor) + 24;

        var repeater = new ItemsRepeater
        {
            Layout = new StackLayout(),
            ItemsSource = Enumerable.Range(0, lines.Length).ToList(),
            Width = width,
            HorizontalAlignment = HorizontalAlignment.Left,
            ItemTemplate = new LineFactory(i =>
            {
                var number = new TextBlock
                {
                    Text = (i + 1).ToString(),
                    FontFamily = D1VTypography.Code,
                    FontSize = fontSize,
                    Foreground = p.TertiaryText,
                    TextAlignment = TextAlignment.Right,
                    Width = numberWidth,
                    Padding = new Thickness(0, 0, 12, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                AutomationProperties.SetAccessibilityView(number, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
                var code = new TextBlock
                {
                    FontFamily = D1VTypography.Code,
                    FontSize = fontSize,
                    Foreground = p.Text,
                    VerticalAlignment = VerticalAlignment.Center,
                    IsTextSelectionEnabled = true,
                };
                CodeBlockView.AppendHighlighted(code.Inlines, lines[i].Replace("\t", "    "), language, p);
                var row = new StackPanel { Orientation = Orientation.Horizontal, Height = rowHeight };
                row.Children.Add(number);
                row.Children.Add(code);
                return row;
            }),
        };
        Content = new ScrollViewer
        {
            Content = repeater,
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(0, 6, 0, 6),
        };
    }

    private sealed class LineFactory(Func<int, UIElement> create) : IElementFactory
    {
        public UIElement GetElement(ElementFactoryGetArgs args) => create((int)args.Data);
        public void RecycleElement(ElementFactoryRecycleArgs args) { }
    }
}
