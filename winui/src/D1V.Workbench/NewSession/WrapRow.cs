using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace D1V.Workbench.NewSession;

/// <summary>Children left to right, wrapping when the width runs out (<see cref="FlowLayout"/>).</summary>
internal sealed partial class WrapRow : Panel
{
    public double Spacing { get; init; } = 4;
    public double LineSpacing { get; init; } = 4;

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children) child.Measure(new Size(availableSize.Width, double.PositiveInfinity));
        var layout = Arrange(availableSize.Width);
        return new Size(layout.Width, layout.Height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var layout = Arrange(finalSize.Width);
        for (var i = 0; i < Children.Count; i++)
        {
            var slot = layout.Slots[i];
            Children[i].Arrange(new Rect(slot.X, slot.Y, slot.Width, slot.Height));
        }
        return finalSize;
    }

    private (IReadOnlyList<FlowLayout.Slot> Slots, double Width, double Height) Arrange(double width) =>
        FlowLayout.Arrange(Children.Select(c => (c.DesiredSize.Width, c.DesiredSize.Height)).ToList(), width, Spacing, LineSpacing);
}
