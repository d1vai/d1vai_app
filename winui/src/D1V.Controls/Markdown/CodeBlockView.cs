using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls.Markdown;

/// <summary>
/// A fenced code block: language label and copy button in a header, the code in a monospaced,
/// syntax-coloured, selectable block that scrolls sideways instead of wrapping.
/// </summary>
public sealed class CodeBlockView : D1VControl
{
    public static readonly DependencyProperty CodeProperty = Register<CodeBlockView, string>(nameof(Code), "");
    public static readonly DependencyProperty CodeLanguageProperty = Register<CodeBlockView, string?>(nameof(CodeLanguage));
    public static readonly DependencyProperty IsClosedProperty = Register<CodeBlockView, bool>(nameof(IsClosed), true);
    public static readonly DependencyProperty CodeFontSizeProperty = Register<CodeBlockView, double>(nameof(CodeFontSize), D1VTypography.Mono);
    public static readonly DependencyProperty ShowsHeaderProperty = Register<CodeBlockView, bool>(nameof(ShowsHeader), true);

    public string Code { get => (string)GetValue(CodeProperty); set => SetValue(CodeProperty, value); }
    /// <summary>The fence's info string or a file extension; picks the highlighter grammar.</summary>
    public string? CodeLanguage { get => (string?)GetValue(CodeLanguageProperty); set => SetValue(CodeLanguageProperty, value); }
    /// <summary>False while a streamed fence is still open.</summary>
    public bool IsClosed { get => (bool)GetValue(IsClosedProperty); set => SetValue(IsClosedProperty, value); }
    public double CodeFontSize { get => (double)GetValue(CodeFontSizeProperty); set => SetValue(CodeFontSizeProperty, value); }
    public bool ShowsHeader { get => (bool)GetValue(ShowsHeaderProperty); set => SetValue(ShowsHeaderProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var code = Code ?? "";
        var text = CodeText(code, CodeLanguage, CodeFontSize, p);
        text.Padding = new Thickness(12, ShowsHeader ? 0 : 10, 12, 12);
        MarkdownSelection.SetCopyPrefix(text, "```" + (CodeLanguage ?? "") + "\n");
        MarkdownSelection.SetCopySuffix(text, "\n```");

        var scroller = new ScrollViewer
        {
            Content = text,
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            IsTabStop = false,
        };

        WheelPassthrough.Attach(scroller);

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        if (ShowsHeader)
        {
            var label = UI.Text(string.IsNullOrEmpty(CodeLanguage) ? Strings.Get("Code") : CodeLanguage!, 12, p.SecondaryText);
            label.Margin = new Thickness(12, 0, 0, 0);
            var copyIcon = UI.Icon(Glyph.Copy, 12, p.SecondaryText);
            var copy = UI.Ghost(copyIcon, p, minHeight: 28);
            copy.Width = 32;
            copy.HorizontalAlignment = HorizontalAlignment.Right;
            ActionTooltip.Attach(copy, Strings.Get("CopyCode"));
            copy.Click += (_, _) => AsyncHandler.Run(async () =>
            {
                UI.CopyText(Code ?? "");
                copyIcon.Glyph = Glyph.Check;
                ActionTooltip.Attach(copy, Strings.Get("Copied"));
                await Task.Delay(1500);
                copyIcon.Glyph = Glyph.Copy;
                ActionTooltip.Attach(copy, Strings.Get("CopyCode"));
            });
            var header = UI.Columns("*,auto", 0, label, copy);
            header.Margin = new Thickness(0, 2, 4, 0);
            root.Children.Add(header.At(0));
        }
        root.Children.Add(scroller.At(1));
        return new Border
        {
            Child = root,
            Background = p.CodeBackground,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        };
    }

    /// <summary>A selectable, non-wrapping, coloured text block for code (also used by file previews).</summary>
    internal static RichTextBlock CodeText(string code, string? language, double fontSize, D1VPalette p, bool lineNumbers = false)
    {
        var rtb = new RichTextBlock
        {
            FontFamily = D1VTypography.Code,
            FontSize = fontSize,
            Foreground = p.Text,
            TextWrapping = TextWrapping.NoWrap,
            IsTextSelectionEnabled = true,
            LineHeight = Math.Round(fontSize * 1.5),
            LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
            SelectionHighlightColor = p.Accent,
        };
        var paragraph = new Paragraph();
        AppendHighlighted(paragraph.Inlines, code, language, p);
        rtb.Blocks.Add(paragraph);
        return rtb;
    }

    private static readonly Dictionary<string, List<SyntaxToken>> TokenCache = new();

    /// <summary>Adds runs for <paramref name="code"/> coloured by <see cref="SyntaxTokenizer"/>, with line breaks.</summary>
    internal static void AppendHighlighted(InlineCollection inlines, string code, string? language, D1VPalette p)
    {
        List<SyntaxToken> tokens;
        var key = (language ?? "") + "\0" + code;
        lock (TokenCache)
        {
            if (!TokenCache.TryGetValue(key, out tokens!))
            {
                tokens = SyntaxTokenizer.Tokenize(code, language);
                if (TokenCache.Count > 256) TokenCache.Clear();
                if (code.Length < 64_000) TokenCache[key] = tokens;
            }
        }
        var position = 0;
        foreach (var token in tokens)
        {
            if (token.Start > position) AddPlain(inlines, code.Substring(position, token.Start - position), null);
            AddPlain(inlines, code.Substring(token.Start, token.Length), p.Syntax(token.Kind));
            position = token.End;
        }
        if (position < code.Length) AddPlain(inlines, code.Substring(position), null);
    }

    private static void AddPlain(InlineCollection inlines, string text, Brush? brush)
    {
        var start = 0;
        while (start <= text.Length)
        {
            var newline = text.IndexOf('\n', start);
            var end = newline < 0 ? text.Length : newline;
            if (end > start)
            {
                var run = new Run { Text = text.Substring(start, end - start).Replace("\t", "    ") };
                if (brush is not null) run.Foreground = brush;
                inlines.Add(run);
            }
            if (newline < 0) break;
            inlines.Add(new LineBreak());
            start = newline + 1;
        }
    }
}
