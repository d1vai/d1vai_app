using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace D1V.Controls.Markdown;

/// <summary>
/// A text block with the rounded backgrounds of its inline code behind it. XAML's own text
/// highlighter paints square boxes the height of the line, so they are drawn here from where the
/// text block says the characters are; the text itself is untouched, so selection and copy work.
/// </summary>
internal sealed class InlineCodeHost : Panel
{
    /// <summary>One piece of inline code: its runs in order and the size of its letters.</summary>
    internal readonly record struct CodeSpan(IReadOnlyList<Run> Runs, double Size);

    private readonly Canvas _pills = new() { IsHitTestVisible = false };
    private Brush? _fill;
    private IReadOnlyList<CodeSpan> _code = [];
    private List<TextBox2D> _drawn = new();
    private bool _queued;

    public RichTextBlock Text { get; }

    public InlineCodeHost(RichTextBlock text)
    {
        Text = text;
        Children.Add(_pills);
        Children.Add(text);
    }

    /// <summary>The code in the text block now; none removes the backgrounds.</summary>
    public void SetCode(IReadOnlyList<CodeSpan> code, Brush fill)
    {
        _code = code;
        _fill = fill;
        _drawn = new();
        _pills.Children.Clear();
        InvalidateArrange();
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        _pills.Measure(availableSize);
        Text.Measure(availableSize);
        return Text.DesiredSize;
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var all = new Rect(0, 0, finalSize.Width, finalSize.Height);
        _pills.Arrange(all);
        Text.Arrange(all);
        // The characters have their places once this layout pass is over.
        if (_code.Count > 0 && !_queued && DispatcherQueue is { } queue)
            _queued = queue.TryEnqueue(DispatcherQueuePriority.Low, Draw);
        return finalSize;
    }

    private void Draw()
    {
        _queued = false;
        var boxes = new List<TextBox2D>();
        try
        {
            foreach (var span in _code) boxes.AddRange(CodePills.Layout(Characters(span), span.Size * Math.Max(1, SystemTheme.TextScaleFactor), Text.ActualWidth));
        }
        catch (Exception)
        {
            // The text was replaced while streaming; the next layout draws the new one.
            return;
        }
        // Drawing the same boxes again would ask for another layout for nothing.
        if (boxes.SequenceEqual(_drawn)) return;
        _drawn = boxes;
        _pills.Children.Clear();
        foreach (var box in boxes)
        {
            var pill = new Border { Width = box.Right - box.Left, Height = box.Height, CornerRadius = new CornerRadius(4), Background = _fill };
            Canvas.SetLeft(pill, box.Left);
            Canvas.SetTop(pill, box.Top);
            _pills.Children.Add(pill);
        }
    }

    // The boxes of the code's characters: just its two ends when it is on one line.
    private static List<TextBox2D> Characters(CodeSpan span)
    {
        var boxes = new List<TextBox2D>();
        if (span.Runs.Count == 0) return boxes;
        var first = span.Runs[0].ContentStart.GetCharacterRect(LogicalDirection.Forward);
        var last = span.Runs[^1].ContentEnd.GetCharacterRect(LogicalDirection.Backward);
        if (first.Height <= 0 || last.Height <= 0) return boxes;
        if (Math.Abs(first.Y - last.Y) < first.Height / 2)
        {
            boxes.Add(new TextBox2D(first.X, first.Y, last.X + last.Width, first.Height));
            return boxes;
        }
        foreach (var run in span.Runs)
        {
            var length = run.Text.Length;
            for (var i = 0; i < length; i++)
            {
                if (run.ContentStart.GetPositionAtOffset(i, LogicalDirection.Forward) is not { } from
                    || run.ContentStart.GetPositionAtOffset(i + 1, LogicalDirection.Backward) is not { } to) continue;
                var start = from.GetCharacterRect(LogicalDirection.Forward);
                var end = to.GetCharacterRect(LogicalDirection.Backward);
                // The two halves of a surrogate pair, or a break inside the pair of rectangles.
                if (start.Height <= 0 || Math.Abs(start.Y - end.Y) >= start.Height / 2) continue;
                boxes.Add(new TextBox2D(start.X, start.Y, end.X + end.Width, start.Height));
            }
        }
        return boxes;
    }
}
