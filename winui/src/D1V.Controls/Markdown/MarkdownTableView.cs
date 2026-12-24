using D1V.Controls.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace D1V.Controls.Markdown;

/// <summary>
/// A Markdown table as the Mac app draws it: a rounded, bordered grid with a tinted header row,
/// light row stripes and cells that wrap. Columns get their natural width when the table fits;
/// otherwise wide columns shrink (down to a minimum) so text wraps, and the table scrolls sideways
/// only when even that does not fit.
/// </summary>
internal sealed class MarkdownTableView : UserControl
{
    private readonly TablePanel _panel;
    private readonly ScrollViewer _scroller;

    public MarkdownTableView(MarkdownBlock.Table table, MarkdownRenderer renderer)
    {
        IsTabStop = false;
        var p = renderer.Palette;
        var columns = table.Header.Count;
        _panel = new TablePanel(columns);
        var rows = new List<IReadOnlyList<string>> { table.Header };
        rows.AddRange(table.Rows);
        for (var r = 0; r < rows.Count; r++)
        {
            for (var c = 0; c < columns; c++)
            {
                var alignment = c < table.Alignments.Count ? table.Alignments[c] : MarkdownTableAlignment.Leading;
                var text = renderer.CellText(c < rows[r].Count ? rows[r][c] : "", header: r == 0, alignment switch
                {
                    MarkdownTableAlignment.Center => TextAlignment.Center,
                    MarkdownTableAlignment.Trailing => TextAlignment.Right,
                    _ => TextAlignment.Left,
                });
                if (c == 0 && r > 0) MarkdownSelection.SetCopyPrefix(text.Text, "| ");
                var cell = new Border
                {
                    Child = text,
                    Padding = new Thickness(12, 7, 12, 7),
                    BorderBrush = p.Divider,
                    BorderThickness = new Thickness(0, 0, c < columns - 1 ? 1 : 0, r < rows.Count - 1 ? 1 : 0),
                    Background = r == 0 ? p.TableHeader : r % 2 == 0 ? p.TableStripe : p.Transparent,
                };
                _panel.Children.Add(cell);
            }
        }
        _scroller = new ScrollViewer
        {
            Content = _panel,
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            IsTabStop = false,
        };
        WheelPassthrough.Attach(_scroller);

        Content = new Border
        {
            Child = _scroller,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(renderer.Style.CornerRadius),
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        AutomationProperties.SetName(this, Strings.Get("Table"));
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        // The scroller gives its content infinite width; tell the panel what the view really has.
        _panel.TargetWidth = double.IsInfinity(availableSize.Width) ? double.PositiveInfinity : Math.Max(0, availableSize.Width - 2);
        return base.MeasureOverride(availableSize);
    }

    /// <summary>Lays cells out in a grid with shrink-to-fit column widths.</summary>
    private sealed class TablePanel(int columns) : Panel
    {
        private const double MaxNatural = 420;
        private const double MinColumn = 72;
        private double[] _widths = [];
        private double[] _heights = [];

        public double TargetWidth { get; set; } = double.PositiveInfinity;

        protected override Size MeasureOverride(Size availableSize)
        {
            var count = Children.Count;
            var rows = columns == 0 ? 0 : (count + columns - 1) / columns;
            var natural = new double[columns];
            for (var i = 0; i < count; i++)
            {
                Children[i].Measure(new Size(MaxNatural, double.PositiveInfinity));
                natural[i % columns] = Math.Max(natural[i % columns], Children[i].DesiredSize.Width);
            }
            _widths = Fit(natural, TargetWidth);
            _heights = new double[rows];
            for (var i = 0; i < count; i++)
            {
                Children[i].Measure(new Size(_widths[i % columns], double.PositiveInfinity));
                _heights[i / columns] = Math.Max(_heights[i / columns], Children[i].DesiredSize.Height);
            }
            return new Size(_widths.Sum(), _heights.Sum());
        }

        protected override Size ArrangeOverride(Size finalSize)
        {
            double y = 0;
            for (var r = 0; r < _heights.Length; r++)
            {
                double x = 0;
                for (var c = 0; c < columns; c++)
                {
                    var index = r * columns + c;
                    if (index >= Children.Count) break;
                    Children[index].Arrange(new Rect(x, y, _widths[c], _heights[r]));
                    x += _widths[c];
                }
                y += _heights[r];
            }
            return new Size(_widths.Sum(), _heights.Sum());
        }

        /// <summary>Shrinks the widest columns first until the total fits, none below <see cref="MinColumn"/>.</summary>
        private static double[] Fit(double[] natural, double target)
        {
            var widths = natural.Select(w => Math.Ceiling(w)).ToArray();
            var total = widths.Sum();
            if (double.IsInfinity(target) || total <= target) return widths;
            var excess = total - target;
            // Water-filling: lower a common cap until the excess is gone.
            var sorted = widths.OrderByDescending(w => w).ToList();
            var cap = sorted[0];
            for (var i = 0; i < sorted.Count; i++)
            {
                var next = i + 1 < sorted.Count ? sorted[i + 1] : MinColumn;
                next = Math.Max(next, MinColumn);
                var removable = (cap - next) * (i + 1);
                if (removable >= excess)
                {
                    cap -= excess / (i + 1);
                    excess = 0;
                    break;
                }
                excess -= removable;
                cap = next;
                if (cap <= MinColumn) break;
            }
            return widths.Select(w => Math.Floor(Math.Min(w, Math.Max(cap, MinColumn)))).ToArray();
        }
    }
}
