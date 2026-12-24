using D1V.Controls.Theme;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace D1V.Workbench.Tasks;

/// <summary>Segoe Fluent Icons used by the task views, by their official names.</summary>
internal static class TaskGlyph
{
    /// <summary>StopSolid: a filled square. The outline one (Stop) reads as an empty checkbox in a list.</summary>
    public const string Stop = "\uEE95";
    /// <summary>PinnedFill: the task is pinned.</summary>
    public const string Pinned = "\uE842";
}

/// <summary>A wrapping row of controls (<see cref="FlowLayout"/>).</summary>
internal sealed partial class FlowPanel : Panel
{
    public double Gap { get; init; } = 8;
    public double LineGap { get; init; } = 8;
    public bool LastAtEnd { get; init; }

    protected override Size MeasureOverride(Size availableSize)
    {
        foreach (var child in Children) child.Measure(new Size(availableSize.Width, double.PositiveInfinity));
        var (_, width, height) = Flow(availableSize.Width);
        return new Size(LastAtEnd && !double.IsInfinity(availableSize.Width) ? availableSize.Width : width, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var (positions, _, _) = Flow(finalSize.Width);
        for (var i = 0; i < Children.Count; i++)
            Children[i].Arrange(new Rect(new Point(positions[i].X, positions[i].Y), Children[i].DesiredSize));
        return finalSize;
    }

    private (IReadOnlyList<(double X, double Y)>, double, double) Flow(double width) =>
        FlowLayout.Arrange(Children.Select(c => ((double)c.DesiredSize.Width, (double)c.DesiredSize.Height)).ToList(), width, Gap, LineGap, LastAtEnd);
}

/// <summary>The pieces the Tasks and Scheduled sections share, so both sit on one grid: 16 from either edge.</summary>
internal static class TaskParts
{
    /// <summary>
    /// Closes open tooltips. One stays on screen when what it describes is hidden or replaced under a
    /// pointer that did not move (a section switch, the detail over the list, a row that leaves).
    /// </summary>
    public static void CloseToolTips(UIElement within)
    {
        if (within.XamlRoot is not { } root) return;
        foreach (var popup in Microsoft.UI.Xaml.Media.VisualTreeHelper.GetOpenPopupsForXamlRoot(root))
            if (popup.Child is ToolTip tip) tip.IsOpen = false;
    }

    /// <summary>The row under the section selector (filters on Tasks, the note and New on Scheduled).</summary>
    public static Grid Toolbar(FrameworkElement content)
    {
        var bar = new Grid { Padding = new Thickness(16, 8, 16, 8), MinHeight = 48 };
        bar.Children.Add(content);
        return bar;
    }

    /// <summary>A borderless text button with a small glyph, for actions that should stay quiet.</summary>
    public static Button QuietButton(string glyph, string text, D1VPalette p, RoutedEventHandler click)
    {
        var button = new Button
        {
            Content = Ui.Row(6, Ui.Icon(glyph, 10, p.SecondaryText), Ui.Text(text, D1VTypography.Caption, p.SecondaryText)),
            Background = p.Transparent,
            BorderThickness = new Thickness(0),
            Padding = new Thickness(8, 4, 8, 4),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, text);
        button.Click += click;
        return button;
    }
}
