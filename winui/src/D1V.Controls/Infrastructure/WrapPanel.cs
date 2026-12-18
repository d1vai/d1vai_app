using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace D1V.Controls;

/// <summary>Lays children out left to right and wraps to a new line (chips, attachments). RTL-aware through FlowDirection.</summary>
public sealed class WrapPanel : Panel
{
    public double HorizontalSpacing { get; set; } = 6;
    public double VerticalSpacing { get; set; } = 6;
    /// <summary>Right-aligns each line (the user's message attachments sit under the right-aligned bubble).</summary>
    public bool AlignEnd { get; set; }

    protected override Size MeasureOverride(Size availableSize)
    {
        double lineWidth = 0, lineHeight = 0, width = 0, height = 0;
        foreach (var child in Children)
        {
            child.Measure(new Size(availableSize.Width, double.PositiveInfinity));
            var size = child.DesiredSize;
            if (lineWidth > 0 && lineWidth + HorizontalSpacing + size.Width > availableSize.Width)
            {
                width = Math.Max(width, lineWidth);
                height += lineHeight + VerticalSpacing;
                lineWidth = 0;
                lineHeight = 0;
            }
            lineWidth += (lineWidth > 0 ? HorizontalSpacing : 0) + size.Width;
            lineHeight = Math.Max(lineHeight, size.Height);
        }
        width = Math.Max(width, lineWidth);
        height += lineHeight;
        return new Size(double.IsInfinity(availableSize.Width) ? width : Math.Min(width, availableSize.Width), height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var lines = new List<(List<UIElement> Items, double Width, double Height)>();
        var current = new List<UIElement>();
        double lineWidth = 0, lineHeight = 0;
        foreach (var child in Children)
        {
            var size = child.DesiredSize;
            if (current.Count > 0 && lineWidth + HorizontalSpacing + size.Width > finalSize.Width)
            {
                lines.Add((current, lineWidth, lineHeight));
                current = new List<UIElement>();
                lineWidth = 0;
                lineHeight = 0;
            }
            lineWidth += (current.Count > 0 ? HorizontalSpacing : 0) + size.Width;
            lineHeight = Math.Max(lineHeight, size.Height);
            current.Add(child);
        }
        if (current.Count > 0) lines.Add((current, lineWidth, lineHeight));

        double y = 0;
        foreach (var (items, width, height) in lines)
        {
            var x = AlignEnd ? Math.Max(0, finalSize.Width - width) : 0;
            foreach (var child in items)
            {
                var size = child.DesiredSize;
                child.Arrange(new Rect(x, y + (height - size.Height) / 2, size.Width, size.Height));
                x += size.Width + HorizontalSpacing;
            }
            y += height + VerticalSpacing;
        }
        return finalSize;
    }
}
