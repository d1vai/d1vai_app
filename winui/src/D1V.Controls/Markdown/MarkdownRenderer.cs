using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls.Markdown;

/// <summary>
/// Turns parsed Markdown blocks into WinUI elements: one element per top-level block, so a
/// streaming view can keep the elements of settled blocks and replace only the tail. Text blocks
/// are <see cref="RichTextBlock"/>s whose selection is joined across blocks by
/// <see cref="MarkdownSelection"/>; code blocks, tables and rules are their own elements.
/// </summary>
internal sealed class MarkdownRenderer(D1VPalette palette, MarkdownStyle style)
{
    public D1VPalette Palette { get; } = palette;
    public MarkdownStyle Style { get; } = style;

    /// <summary>Shared context menu of the text blocks (Copy, Select all), set by the owning view.</summary>
    public FlyoutBase? TextMenu { get; set; }

    private readonly record struct Context(bool Secondary, int ListLevel);

    /// <summary>The element for one top-level block. <paramref name="first"/> drops a heading's extra space above.</summary>
    public FrameworkElement Render(MarkdownBlock block, bool first) => Render(block, new Context(false, 0), first);

    private FrameworkElement Render(MarkdownBlock block, Context context, bool first)
    {
        switch (block)
        {
            case MarkdownBlock.Heading heading:
            {
                var rtb = NewText(Style.HeadingSize(heading.Level), context);
                var paragraph = new Paragraph();
                AddInlines(paragraph.Inlines, heading.Text, Style.HeadingSize(heading.Level), bold: true, context);
                rtb.Blocks.Add(paragraph);
                rtb.Margin = new Thickness(0, first ? 0 : Math.Max(0, Style.HeadingSpacing(heading.Level)), 0, 0);
                AutomationProperties.SetHeadingLevel(rtb, heading.Level switch
                {
                    1 => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1,
                    2 => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2,
                    3 => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level3,
                    4 => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level4,
                    5 => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level5,
                    _ => Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level6,
                });
                MarkdownSelection.SetCopyPrefix(rtb, new string('#', heading.Level) + " ");
                var host = Host(rtb, heading.Text);
                host.Margin = rtb.Margin;
                rtb.Margin = default;
                return host;
            }
            case MarkdownBlock.Paragraph paragraphBlock:
            {
                var rtb = NewText(Style.BodySize, context);
                var host = new InlineCodeHost(rtb);
                FillParagraph(host, paragraphBlock, context);
                if (context == default) rtb.Tag = ParagraphTag;
                return host;
            }
            case MarkdownBlock.Image image:
            {
                var rtb = NewText(Style.BodySize, context);
                var paragraph = new Paragraph();
                paragraph.Inlines.Add(new Run { Text = "\U0001F5BC️ ", Foreground = Palette.SecondaryText });
                paragraph.Inlines.Add(Link(string.IsNullOrWhiteSpace(image.Alt) ? image.Source : image.Alt, image.Source, Style.BodySize, InlineStyle.None, context));
                rtb.Blocks.Add(paragraph);
                return Host(rtb, image.Alt);
            }
            case MarkdownBlock.Rule:
                return new Border { Height = 1, Background = Palette.Divider, Margin = new Thickness(0, 4, 0, 4) };
            case MarkdownBlock.Code code:
                return new CodeBlockView { Code = code.Text, CodeLanguage = code.Language, IsClosed = code.Closed, CodeFontSize = Style.CodeSize };
            case MarkdownBlock.Table table:
                return new MarkdownTableView(table, this);
            case MarkdownBlock.Quote quote:
                return RenderQuote(quote, context);
            case MarkdownBlock.List list:
                return RenderList(list, context);
            default:
                return new Border();
        }
    }

    private FrameworkElement RenderQuote(MarkdownBlock.Quote quote, Context context)
    {
        var inner = new Context(true, context.ListLevel);
        var content = new StackPanel { Spacing = Style.BlockSpacing };
        for (var i = 0; i < quote.Blocks.Count; i++)
        {
            var element = Render(quote.Blocks[i], inner, i == 0);
            if (element is InlineCodeHost { Text: var rtb }) MarkdownSelection.SetCopyPrefix(rtb, "> " + MarkdownSelection.GetCopyPrefix(rtb));
            content.Children.Add(element);
        }
        var bar = new Border { Width = 3, CornerRadius = new CornerRadius(1.5), Background = Palette.QuoteBar };
        var grid = UI.Columns("3,*", Math.Round(Style.BodySize * 0.8), bar, content);
        return grid;
    }

    private FrameworkElement RenderList(MarkdownBlock.List list, Context context)
    {
        var isTask = list.Items.Any(i => i.Checked is not null);
        // Loose when an item holds more than one paragraph.
        var tight = !list.Items.Any(i => i.Blocks.Count(b => b is MarkdownBlock.Paragraph) > 1);
        var gap = Math.Round(Style.BodySize * 0.5);
        double markerBox;
        if (list.Ordered)
        {
            var widest = $"{list.Start + Math.Max(list.Items.Count - 1, 0)}.".Length;
            markerBox = Math.Max(Math.Ceiling(widest * Style.BodySize * 0.58) + gap, Math.Round(Style.BodySize * 1.6));
        }
        else
        {
            markerBox = Math.Round(Style.BodySize * (isTask ? 1.75 : 1.6));
        }

        var stack = new StackPanel { Spacing = tight ? Style.ItemSpacing : Style.BlockSpacing };
        var inner = context with { ListLevel = context.ListLevel + 1 };
        for (var index = 0; index < list.Items.Count; index++)
        {
            var item = list.Items[index];
            var number = list.Start + index;
            var prefix = new string(' ', context.ListLevel * 2)
                         + (item.Checked is { } c ? (c ? "- [x] " : "- [ ] ") : list.Ordered ? $"{number}. " : "- ");
            var content = new StackPanel { Spacing = tight ? Style.ItemSpacing : Style.BlockSpacing };
            for (var b = 0; b < item.Blocks.Count; b++)
            {
                var element = Render(item.Blocks[b], inner, b == 0);
                if (b == 0 && element is InlineCodeHost { Text: var rtb }) MarkdownSelection.SetCopyPrefix(rtb, prefix);
                content.Children.Add(element);
            }
            if (item.Blocks.Count == 0) content.Children.Add(NewText(Style.BodySize, inner));
            var marker = Marker(list.Ordered, number, item.Checked, context.ListLevel, gap);
            var grid = UI.Columns($"{markerBox},*", 0, marker, content);
            stack.Children.Add(grid);
        }
        return stack;
    }

    private FrameworkElement Marker(bool ordered, int number, bool? isChecked, int level, double gap)
    {
        var lineHeight = Style.LineHeight;
        if (isChecked is { } done)
        {
            var box = new Border
            {
                Width = 15,
                Height = 15,
                CornerRadius = new CornerRadius(4),
                BorderThickness = new Thickness(done ? 0 : 1.2),
                BorderBrush = Palette.TertiaryText,
                Background = done ? Palette.Link : Palette.Transparent,
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, (lineHeight - 15) / 2 + 1, 0, 0),
                Child = done ? UI.Icon(Glyph.Check, 9, Palette.OnAccent) : null,
            };
            AutomationProperties.SetName(box, Strings.Get(done ? "Done" : "NotStarted"));
            return box;
        }
        var bullets = new[] { "•", "◦", "▪" };
        var text = new TextBlock
        {
            Text = ordered ? $"{number}." : bullets[level % bullets.Length],
            FontFamily = D1VTypography.Text,
            FontSize = Style.BodySize,
            FontWeight = ordered ? D1VTypography.Regular : D1VTypography.Bold,
            Foreground = ordered ? Palette.SecondaryText : Palette.TertiaryText,
            LineHeight = lineHeight,
            LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 0, gap, 0),
        };
        Typography.SetNumeralAlignment(text, FontNumeralAlignment.Tabular);
        AutomationProperties.SetAccessibilityView(text, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        return text;
    }

    /// <summary>Marks a top-level paragraph's text block, which <see cref="TryUpdate"/> can refill in place.</summary>
    private static readonly object ParagraphTag = new();

    private void FillParagraph(InlineCodeHost host, MarkdownBlock.Paragraph block, Context context)
    {
        var rtb = host.Text;
        var paragraph = new Paragraph();
        AddInlines(paragraph.Inlines, block.Text, Style.BodySize, bold: false, context);
        rtb.Blocks.Add(paragraph);
        FinishText(host, block.Text);
    }

    /// <summary>
    /// Refills the element of a top-level paragraph with <paramref name="block"/> when both are
    /// paragraphs: the paragraph that is streaming in keeps its text block (and its selection
    /// wiring) instead of a new RichTextBlock per render. False when the element must be replaced.
    /// </summary>
    public bool TryUpdate(UIElement element, MarkdownBlock block)
    {
        if (element is not InlineCodeHost { Text: { Tag: var tag } rtb } host || !ReferenceEquals(tag, ParagraphTag) || block is not MarkdownBlock.Paragraph paragraph)
            return false;
        rtb.Blocks.Clear();
        FillParagraph(host, paragraph, default);
        return true;
    }

    // MARK: Text

    private RichTextBlock NewText(double size, Context context)
    {
        var rtb = new RichTextBlock
        {
            FontFamily = D1VTypography.Text,
            FontSize = size,
            Foreground = context.Secondary ? Palette.SecondaryText : Palette.Text,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            LineHeight = Math.Round(size * 1.45),
            LineStackingStrategy = LineStackingStrategy.MaxHeight,
            SelectionHighlightColor = Palette.Accent,
            OpticalMarginAlignment = OpticalMarginAlignment.TrimSideBearings,
        };
        if (TextMenu is not null) rtb.ContextFlyout = TextMenu;
        return rtb;
    }

    /// <summary>A text block of table cells and other callers, styled like paragraphs.</summary>
    public InlineCodeHost CellText(string markdown, bool header, TextAlignment alignment)
    {
        var rtb = NewText(Style.BodySize - 1, new Context(false, 0));
        rtb.TextAlignment = alignment;
        var paragraph = new Paragraph();
        AddInlines(paragraph.Inlines, markdown, Style.BodySize - 1, header, new Context(false, 0));
        rtb.Blocks.Add(paragraph);
        return Host(rtb, markdown);
    }

    private readonly List<InlineCodeHost.CodeSpan> _code = new();

    /// <summary>
    /// Characters of one block that are shown. A block far longer than anyone reads in a chat (an
    /// agent that printed a whole file into a paragraph) made the transcript's rows overlap and
    /// its scroll position jump; the rest is left out with a note, and Copy still copies all of it.
    /// </summary>
    public const int MaxShownBlockLength = MarkdownBlockCap.MaxShownLength;

    private void AddInlines(InlineCollection inlines, string markdown, double size, bool bold, Context context)
    {
        (markdown, var omitted) = MarkdownBlockCap.Cut(markdown);
        AddParsedInlines(inlines, markdown, size, bold, context);
        if (omitted > 0)
            AddRuns(inlines, "\n" + Strings.Format("BlockShortened", omitted.ToString("N0", System.Globalization.CultureInfo.CurrentCulture)),
                InlineStyle.Italic, size - 1, context, Palette.TertiaryText);
    }

    private void AddParsedInlines(InlineCollection inlines, string markdown, double size, bool bold, Context context)
    {
        foreach (var run in MarkdownInline.Parse(markdown))
        {
            if (run.Link is { } link)
            {
                inlines.Add(Link(run.Text, link, size, run.Style | (bold ? InlineStyle.Bold : 0), context));
                continue;
            }
            AddRuns(inlines, run.Text, run.Style | (bold ? InlineStyle.Bold : 0), size, context, null);
        }
    }

    private void AddRuns(InlineCollection inlines, string text, InlineStyle styles, double size, Context context, Brush? foreground)
    {
        var lines = text.Split('\n');
        for (var i = 0; i < lines.Length; i++)
        {
            if (i > 0) inlines.Add(new LineBreak());
            if (lines[i].Length == 0) continue;
            var run = new Run { Text = lines[i] };
            var code = (styles & InlineStyle.Code) != 0;
            // Room for the code's background: spacing after the character before it (copy is unaffected).
            var codeSize = Math.Round(size * 0.9);
            if (code && inlines.Count > 0 && inlines[^1] is Run before) SpaceAfter(inlines, before, CodePills.Padding(codeSize));
            if ((styles & InlineStyle.Bold) != 0) run.FontWeight = D1VTypography.SemiBold;
            if ((styles & InlineStyle.Italic) != 0) run.FontStyle = Windows.UI.Text.FontStyle.Italic;
            if ((styles & InlineStyle.Strikethrough) != 0)
            {
                run.TextDecorations = Windows.UI.Text.TextDecorations.Strikethrough;
                run.Foreground = Palette.SecondaryText;
            }
            if (code)
            {
                run.FontFamily = D1VTypography.Code;
                run.FontSize = codeSize;
            }
            if (foreground is not null) run.Foreground = foreground;
            inlines.Add(run);
            if (code) _code.Add(new InlineCodeHost.CodeSpan(SpaceAfter(inlines, run, CodePills.Padding(codeSize)), codeSize));
        }
    }

    // Widens the gap after the last character of the last inline, which gets a run of its own for it.
    private static IReadOnlyList<Run> SpaceAfter(InlineCollection inlines, Run run, double room)
    {
        var start = CodePills.LastElementStart(run.Text);
        var spacing = (int)Math.Round(room / (run.ReadLocalValue(TextElement.FontSizeProperty) is double size ? size : room / 0.3) * 1000);
        if (start <= 0)
        {
            run.CharacterSpacing = spacing;
            return [run];
        }
        var last = new Run
        {
            Text = run.Text[start..],
            FontWeight = run.FontWeight,
            FontStyle = run.FontStyle,
            TextDecorations = run.TextDecorations,
            CharacterSpacing = spacing,
        };
        foreach (var property in new[] { TextElement.FontFamilyProperty, TextElement.FontSizeProperty, TextElement.ForegroundProperty })
            if (run.ReadLocalValue(property) is var value && value != DependencyProperty.UnsetValue) last.SetValue(property, value);
        run.Text = run.Text[..start];
        inlines.Add(last);
        return [run, last];
    }

    private Hyperlink Link(string text, string target, double size, InlineStyle styles, Context context)
    {
        var hyperlink = new Hyperlink
        {
            UnderlineStyle = UnderlineStyle.None,
            Foreground = Palette.Link,
        };
        AddRuns(hyperlink.Inlines, text, styles & ~InlineStyle.Strikethrough, size, context, Palette.Link);
        MarkdownLinks.Attach(hyperlink, target);
        return hyperlink;
    }

    /// <summary>A finished text block with the backgrounds of its inline code.</summary>
    private InlineCodeHost Host(RichTextBlock rtb, string text)
    {
        var host = new InlineCodeHost(rtb);
        FinishText(host, text);
        return host;
    }

    private void FinishText(InlineCodeHost host, string text)
    {
        // Japanese and Korean text take their own fonts before the Chinese ones.
        if (ScriptFonts.Preferred(text) is not null) host.Text.FontFamily = D1VTypography.TextFor(text);
        host.SetCode(_code.ToArray(), Palette.InlineCodeBackground);
        _code.Clear();
    }
}

/// <summary>
/// Opening links from agent text: only http(s) and mailto open (see <see cref="LinkSafety"/>);
/// the host can take over with <see cref="LinkRequested"/> (e.g. open in the built-in browser).
/// </summary>
public static class MarkdownLinks
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Hyperlink, string> Targets = new();

    /// <summary>Raised before a link opens. Set <see cref="LinkRequestedEventArgs.Handled"/> to stop the default.</summary>
    public static event EventHandler<LinkRequestedEventArgs>? LinkRequested;

    internal static void Attach(Hyperlink hyperlink, string target)
    {
        Targets.AddOrUpdate(hyperlink, target);
        ToolTipService.SetToolTip(hyperlink, target);
        hyperlink.Click += (sender, _) =>
        {
            if (Targets.TryGetValue(sender, out var url)) Open(url);
        };
    }

    public static async void Open(string target)
    {
        Uri? uri = null;
        try
        {
            var args = new LinkRequestedEventArgs(target);
            LinkRequested?.Invoke(null, args);
            if (args.Handled) return;
            if (LinkSafety.OpenableUri(target) is not { } openable) return;
            uri = openable;
            // False, without an exception, when Windows has nothing to open it with.
            if (!await Windows.System.Launcher.LaunchUriAsync(uri)) OpenWithShell(uri);
        }
        catch (Exception error)
        {
            if (uri is null) AsyncHandler.Report(error);
            else OpenWithShell(uri);
        }
    }

    // The second way to open a link; when that fails too the window says something went wrong.
    private static void OpenWithShell(Uri uri)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true }); }
        catch (Exception error) { AsyncHandler.Report(error); }
    }
}

public sealed class LinkRequestedEventArgs(string target) : EventArgs
{
    public string Target { get; } = target;
    public bool Handled { get; set; }
}
