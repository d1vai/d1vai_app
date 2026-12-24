using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace D1V.Controls.Diff;

/// <summary>
/// A unified diff: old and new line numbers, +/− colouring with the changed words highlighted,
/// hunk headers, horizontal scrolling for long lines and a copy button. Rows are virtualized
/// (an <see cref="ItemsRepeater"/> recycles a fixed-height row per visible line), so a diff of tens
/// of thousands of lines opens and scrolls like a short one. <see cref="IsCompact"/> is the
/// approval card's variant: one line-number column, a height cap, no header.
/// </summary>
public sealed class DiffView : D1VControl
{
    public Action<string, string>? OnSelection { get; set; }

    public static readonly DependencyProperty DiffTextProperty = Register<DiffView, string>(nameof(DiffText), "");
    public static readonly DependencyProperty IsCompactProperty = Register<DiffView, bool>(nameof(IsCompact), false);
    public static readonly DependencyProperty TitleProperty = Register<DiffView, string?>(nameof(Title));
    public static readonly DependencyProperty MaxViewHeightProperty = Register<DiffView, double>(nameof(MaxViewHeight), double.PositiveInfinity);

    /// <summary>The unified diff text.</summary>
    public string DiffText { get => (string)GetValue(DiffTextProperty); set => SetValue(DiffTextProperty, value); }
    public bool IsCompact { get => (bool)GetValue(IsCompactProperty); set => SetValue(IsCompactProperty, value); }
    /// <summary>File name shown in the header of the full variant.</summary>
    public string? Title { get => (string?)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    /// <summary>Height cap; the compact variant defaults to 260.</summary>
    public double MaxViewHeight { get => (double)GetValue(MaxViewHeightProperty); set => SetValue(MaxViewHeightProperty, value); }

    private UnifiedDiff? _parsed;
    private string? _parsedText;

    /// <summary>The parsed diff currently shown.</summary>
    public UnifiedDiff Parsed
    {
        get
        {
            if (_parsed is null || !ReferenceEquals(_parsedText, DiffText))
            {
                _parsedText = DiffText;
                _parsed = UnifiedDiff.Parse(DiffText ?? "");
            }
            return _parsed;
        }
    }

    /// <summary>The scroller of the rows (perf tests scroll it).</summary>
    public ScrollViewer? Scroller { get; private set; }

    protected override UIElement Build()
    {
        var p = Palette;
        var diff = Parsed;
        var compact = IsCompact;
        var fontSize = compact ? 12.0 : D1VTypography.Mono;
        var metrics = DiffRowMetrics.For(fontSize, diff, compact);

        var repeater = new ItemsRepeater
        {
            Layout = new StackLayout { Orientation = Orientation.Vertical },
            ItemTemplate = new DiffRowFactory(metrics, p, this),
            // The compact variant leaves out the ---/+++ file lines: the card already names the file.
            ItemsSource = compact ? diff.Lines.Where(l => l.Kind != DiffLineKind.Header).ToList() : diff.Lines.ToList(),
            MinWidth = metrics.RowWidth,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        // A first hunk header is the box's header line: its band starts at the top edge.
        var top = compact && diff.Lines.FirstOrDefault(l => l.Kind != DiffLineKind.Header)?.Kind == DiffLineKind.Hunk ? 0.0 : 4;
        Scroller = new ScrollViewer
        {
            Content = repeater,
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = true,
            Padding = new Thickness(0, top, 0, 4),
        };
        AutomationProperties.SetName(Scroller, Strings.Format("DiffSummary", diff.Additions, diff.Deletions));
        // Row colours reach the right edge when the lines are shorter than the view.
        // With lines wider than the view, the horizontal scroll bar lies over the bottom: leave it a
        // row of its own so it never covers the last line.
        Scroller.SizeChanged += (_, e) =>
        {
            repeater.MinWidth = Math.Max(metrics.RowWidth, e.NewSize.Width);
            var sideways = metrics.RowWidth > e.NewSize.Width + 0.5;
            repeater.Margin = new Thickness(0, 0, 0, sideways ? 12 : 0);
            // The scroll bar's strip is room enough under the last line.
            if (Scroller is { } scroller) scroller.Padding = new Thickness(0, top, 0, sideways ? 0 : 4);
        };
        var maxHeight = double.IsInfinity(MaxViewHeight) && compact ? 260 : MaxViewHeight;
        if (!double.IsInfinity(maxHeight)) Scroller.MaxHeight = maxHeight;
        WheelPassthrough.Attach(Scroller);

        var copyIcon = UI.Icon(Glyph.Copy, 12, p.SecondaryText);
        var copy = UI.Ghost(copyIcon, p, minHeight: 28);
        copy.Width = 32;
        ActionTooltip.Attach(copy, Strings.Get("CopyDiff"));
        copy.Click += (_, _) => AsyncHandler.Run(async () =>
        {
            UI.CopyText(DiffText ?? "");
            copyIcon.Glyph = Glyph.Check;
            await Task.Delay(1500);
            copyIcon.Glyph = Glyph.Copy;
        });

        var root = new Grid();
        if (compact)
        {
            copy.HorizontalAlignment = HorizontalAlignment.Right;
            copy.VerticalAlignment = VerticalAlignment.Top;
            // No taller than the header line it lies on.
            copy.MinHeight = copy.Height = Math.Max(22, metrics.RowHeight);
            copy.Width = 28;
            copy.Padding = new Thickness(0);
            copy.Margin = new Thickness(0, 0, 4, 0);
            copy.Background = p.CodeBackground;
            root.Children.Add(Scroller);
            root.Children.Add(copy);
            // Over the code's corner, so only while the pointer or the keyboard is there.
            copy.Opacity = 0;
            var over = false;
            void Reveal() => copy.Opacity = over || copy.FocusState == FocusState.Keyboard ? 1 : 0;
            root.Background = p.Transparent;
            root.PointerEntered += (_, _) => { over = true; Reveal(); };
            root.PointerExited += (_, _) => { over = false; Reveal(); };
            copy.GotFocus += (_, _) => Reveal();
            copy.LostFocus += (_, _) => Reveal();
        }
        else
        {
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            var title = UI.Text(Title ?? "", D1VTypography.Caption, p.Text, D1VTypography.Medium);
            var counts = UI.Row(6,
                UI.Text($"+{diff.Additions}", D1VTypography.Caption, p.Success, D1VTypography.Medium),
                UI.Text($"−{diff.Deletions}", D1VTypography.Caption, p.Failure, D1VTypography.Medium));
            var header = UI.Columns("*,auto,auto", 8, title, counts, copy);
            header.Padding = new Thickness(12, 4, 6, 4);
            var headerBorder = new Border { Child = header, BorderBrush = p.Divider, BorderThickness = new Thickness(0, 0, 0, 1) };
            root.Children.Add(headerBorder.At(0));
            root.Children.Add(Scroller.At(1));
        }
        return new Border
        {
            Child = root,
            Background = p.CodeBackground,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(compact ? 6 : 8),
        };
    }
}

/// <summary>Sizes of diff rows, computed once per diff and font size.</summary>
internal sealed record DiffRowMetrics(double FontSize, double RowHeight, double NumberWidth, double CharWidth, double RowWidth, bool Compact)
{
    private static readonly Dictionary<double, double> CharWidths = new();

    public static DiffRowMetrics For(double fontSize, UnifiedDiff diff, bool compact)
    {
        var charWidth = MeasureCharWidth(fontSize);
        var digits = Math.Max(2, diff.MaxLineNumber.ToString().Length);
        var numberWidth = Math.Ceiling(digits * charWidth + 12);
        var gutters = compact ? numberWidth : numberWidth * 2;
        var textWidth = Math.Ceiling((diff.MaxLineLength + 2) * charWidth) + 24;
        return new DiffRowMetrics(fontSize, Math.Round(fontSize * 1.6), numberWidth, charWidth, gutters + 16 + textWidth, compact);
    }

    /// <summary>Advance width of a monospaced character, measured once per size.</summary>
    private static double MeasureCharWidth(double fontSize)
    {
        lock (CharWidths)
        {
            if (CharWidths.TryGetValue(fontSize, out var cached)) return cached;
        }
        var probe = new TextBlock { FontFamily = D1VTypography.Code, FontSize = fontSize, Text = new string('0', 100) };
        probe.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var width = probe.DesiredSize.Width > 0 ? probe.DesiredSize.Width / 100 : fontSize * 0.6;
        // Text scaling grows the font; leave room for it.
        width *= Math.Max(1, SystemTheme.TextScaleFactor);
        lock (CharWidths) CharWidths[fontSize] = width;
        return width;
    }
}

/// <summary>Creates and recycles diff rows for the repeater.</summary>
/// <remarks>
/// The repeater holds this factory strongly through its COM wrapper, out of the collector's sight:
/// anything the factory reaches strongly (the view, rows whose menus copy the view's text) would
/// close a cycle back to the repeater and keep the whole diff in memory for good. The view is
/// reached through a weak reference only.
/// </remarks>
internal sealed class DiffRowFactory(DiffRowMetrics metrics, D1VPalette palette, DiffView owner) : IElementFactory
{
    private readonly Stack<DiffRow> _pool = new();
    private readonly WeakReference<DiffView> _owner = new(owner);

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        var row = _pool.Count > 0 ? _pool.Pop() : new DiffRow(metrics, palette, _owner);
        row.Show((DiffLine)args.Data);
        return row;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        if (args.Element is DiffRow row) _pool.Push(row);
    }
}

/// <summary>One diff line: numbers, sign, text with intra-line highlights.</summary>
internal sealed class DiffRow : Grid
{
    private readonly DiffRowMetrics _metrics;
    private readonly D1VPalette _p;
    private readonly TextBlock _old;
    private readonly TextBlock _new;
    private readonly TextBlock _sign;
    private readonly TextBlock _text;
    private DiffLine? _line;

    public DiffRow(DiffRowMetrics metrics, D1VPalette palette, WeakReference<DiffView> owner)
    {
        _metrics = metrics;
        _p = palette;
        Height = metrics.RowHeight;
        MinWidth = metrics.RowWidth;
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(metrics.NumberWidth) });
        if (!metrics.Compact) ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(metrics.NumberWidth) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        TextBlock Cell(int column, Brush brush, TextAlignment alignment)
        {
            var block = new TextBlock
            {
                FontFamily = D1VTypography.Code,
                FontSize = metrics.FontSize,
                Foreground = brush,
                TextAlignment = alignment,
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.NoWrap,
                IsTextScaleFactorEnabled = true,
            };
            SetColumn(block, column);
            Children.Add(block);
            return block;
        }
        var column = 0;
        _old = Cell(column++, palette.TertiaryText, TextAlignment.Right);
        _old.Padding = new Thickness(0, 0, 6, 0);
        _new = metrics.Compact ? _old : Cell(column++, palette.TertiaryText, TextAlignment.Right);
        _new.Padding = new Thickness(0, 0, 6, 0);
        _sign = Cell(column++, palette.SecondaryText, TextAlignment.Center);
        _text = Cell(column, palette.Text, TextAlignment.Left);
        if (owner.TryGetTarget(out var host) && host.OnSelection != null)
        {
            _text.IsTextSelectionEnabled = true;
            _text.SelectionChanged += (_, _) =>
            {
                if (_line is { } line && owner.TryGetTarget(out var view) && _text.SelectedText.Length > 0)
                    view.OnSelection?.Invoke(line.NewNumber is int n ? "+" + n : "-" + line.OldNumber, _text.SelectedText);
            };
        }
        AutomationProperties.SetAccessibilityView(_old, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        AutomationProperties.SetAccessibilityView(_sign, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);

        var menu = new MenuFlyout();
        var copyLine = new MenuFlyoutItem { Text = Strings.Get("CopyLine"), Icon = new SymbolIcon(Symbol.Copy) };
        copyLine.Click += (_, _) => { if (_line is not null) UI.CopyText(_line.Text); };
        var copyAll = new MenuFlyoutItem { Text = Strings.Get("CopyDiff") };
        copyAll.Click += (_, _) => { if (owner.TryGetTarget(out var view)) UI.CopyText(view.DiffText ?? ""); };
        menu.Items.Add(copyLine);
        menu.Items.Add(copyAll);
        ContextFlyout = menu;
    }

    public void Show(DiffLine line)
    {
        _line = line;
        var p = _p;
        _text.TextHighlighters.Clear();
        _text.FontWeight = D1VTypography.Regular;
        switch (line.Kind)
        {
            case DiffLineKind.Added:
                Background = p.DiffAddedBackground;
                _sign.Text = "+";
                _sign.Foreground = p.DiffAddedText;
                _text.Foreground = p.Text;
                break;
            case DiffLineKind.Removed:
                Background = p.DiffRemovedBackground;
                _sign.Text = "−";
                _sign.Foreground = p.DiffRemovedText;
                _text.Foreground = p.Text;
                break;
            case DiffLineKind.Hunk:
                Background = p.DiffHunkBackground;
                _sign.Text = "";
                _text.Foreground = p.SecondaryText;
                break;
            case DiffLineKind.Header:
                Background = p.Transparent;
                _sign.Text = "";
                _text.Foreground = p.SecondaryText;
                _text.FontWeight = D1VTypography.SemiBold;
                break;
            case DiffLineKind.NoNewline:
                Background = p.Transparent;
                _sign.Text = "";
                _text.Foreground = p.TertiaryText;
                break;
            default:
                Background = p.Transparent;
                _sign.Text = "";
                _text.Foreground = p.Text;
                break;
        }
        if (_metrics.Compact)
            _old.Text = (line.NewNumber ?? line.OldNumber)?.ToString() ?? "";
        else
        {
            _old.Text = line.OldNumber?.ToString() ?? "";
            _new.Text = line.NewNumber?.ToString() ?? "";
        }
        _text.Text = line.Text.Replace("\t", "    ");
        if (line.Highlights.Count > 0)
        {
            // A highlighter without a foreground paints its text black (unreadable in dark mode).
            var highlighter = new TextHighlighter { Foreground = _text.Foreground, Background = line.Kind == DiffLineKind.Added ? p.DiffAddedHighlight : p.DiffRemovedHighlight };
            foreach (var span in line.Highlights)
            {
                // Tabs were widened to four spaces; shift the range by the extra characters before it.
                var before = CountTabs(line.Text, span.Start) * 3;
                var inside = CountTabs(line.Text.Substring(span.Start, span.Length), span.Length) * 3;
                highlighter.Ranges.Add(new TextRange(span.Start + before, span.Length + inside));
            }
            _text.TextHighlighters.Add(highlighter);
        }
        var kind = line.Kind switch
        {
            DiffLineKind.Added => "+",
            DiffLineKind.Removed => "−",
            _ => "",
        };
        AutomationProperties.SetName(this, $"{kind}{line.NewNumber ?? line.OldNumber} {line.Text}".Trim());
    }

    private static int CountTabs(string text, int length)
    {
        var count = 0;
        for (var i = 0; i < Math.Min(length, text.Length); i++) if (text[i] == '\t') count++;
        return count;
    }
}
