using D1V.Controls.Theme;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace D1V.Workbench.Settings;

/// <summary>The page grid, cards, rows and meters every settings page shares (the window's own pages and the workbench's).</summary>
public static class SettingsKit
{
    public const double PageMaxWidth = 824, CardSpacing = 8, TitleSpacing = 16, GroupSpacing = 24;
    /// <summary>The agents' rows: the name's column, and the width under which limits go under the name.</summary>
    public const double AgentNameWidth = 168, NarrowAgentRow = 470;

    /// <summary>The margins of every settings page: the title sits at the same place on all of them.</summary>
    public static Thickness PagePadding => new(32, 24, 32, 32);

    public static TextBlock Title(string text)
    {
        var title = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontSize = D1VTypography.PageTitle, FontWeight = Microsoft.UI.Text.FontWeights.Bold, FontFamily = D1VTypography.Display };
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        return title;
    }

    private static Style? Resource(string key) =>
        Application.Current.Resources.TryGetValue(key, out var value) ? value as Style : null;

    /// <summary>An empty card with the settings rows' surface, border and padding.</summary>
    public static Grid Surface()
    {
        var card = new Grid { CornerRadius = new CornerRadius(8) };
        if (Resource("SettingsCardStyle") is { } style) card.Style = style;
        card.CornerRadius = new CornerRadius(8);
        return card;
    }

    /// <summary>
    /// A settings card: an icon (or other leading element), title and description, and a control at
    /// the right, which moves under the text when the card is too narrow for both.
    /// </summary>
    public static Grid Card(string? glyph, string title, string? description, FrameworkElement? control,
        FrameworkElement? leading = null, FrameworkElement? footer = null)
    {
        var card = Surface();
        card.ColumnSpacing = 12;
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        card.ColumnDefinitions.Add(new ColumnDefinition());
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        card.RowDefinitions.Add(new RowDefinition());
        card.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        if (leading is null && !string.IsNullOrEmpty(glyph))
            leading = new FontIcon { Glyph = glyph, FontSize = 18, Width = 20 };
        if (leading is not null)
        {
            leading.VerticalAlignment = VerticalAlignment.Center;
            card.Children.Add(leading);
        }
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap });
        if (!string.IsNullOrEmpty(description))
        {
            var detail = new TextBlock { Text = description, TextWrapping = TextWrapping.Wrap };
            if (Resource("WorkbenchCaptionTextStyle") is { } caption) detail.Style = caption;
            text.Children.Add(detail);
        }
        if (footer is not null)
        {
            footer.Margin = new Thickness(0, 6, 0, 0);
            text.Children.Add(footer);
        }
        // Without an icon the text starts at the card's padding, not after an empty slot.
        Grid.SetColumn(text, leading is null ? 0 : 1);
        if (leading is null) Grid.SetColumnSpan(text, 2);
        card.Children.Add(text);
        if (control is null) return card;

        control.VerticalAlignment = VerticalAlignment.Center;
        if (string.IsNullOrEmpty(AutomationProperties.GetName(control))) AutomationProperties.SetName(control, title);
        Grid.SetColumn(control, 2);
        control.HorizontalAlignment = HorizontalAlignment.Right;
        card.Children.Add(control);

        var stacked = false;
        var natural = 0.0;
        void Place()
        {
            if (!stacked) natural = control.DesiredSize.Width;
            var stack = SettingsLayoutRules.StacksControl(card.ActualWidth, leading?.ActualWidth ?? 0, natural);
            if (stack == stacked) return;
            stacked = stack;
            Grid.SetRow(control, stack ? 1 : 0);
            Grid.SetColumn(control, stack ? (leading is null ? 0 : 1) : 2);
            Grid.SetColumnSpan(control, stack ? (leading is null ? 3 : 2) : 1);
            control.HorizontalAlignment = stack ? HorizontalAlignment.Left : HorizontalAlignment.Right;
            control.Margin = new Thickness(0, stack ? 8 : 0, 0, 0);
        }
        card.SizeChanged += (_, _) => Place();
        control.SizeChanged += (_, _) => Place();
        return card;
    }

    /// <summary>
    /// A row "leading, name, value": the value moves under the name when the row is narrower than
    /// <paramref name="narrow"/>. With no leading element the first two columns collapse to one.
    /// </summary>
    public static Grid AdaptiveRow(FrameworkElement leading, FrameworkElement name, FrameworkElement value, double nameWidth, double narrow)
    {
        var grid = new Grid { ColumnSpacing = 12, RowSpacing = 6, MinHeight = 52 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(nameWidth) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.RowDefinitions.Add(new RowDefinition());
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        leading.VerticalAlignment = name.VerticalAlignment = value.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(name, 1);
        Grid.SetColumn(value, 2);
        grid.Children.Add(leading);
        grid.Children.Add(name);
        grid.Children.Add(value);
        grid.SizeChanged += (_, e) =>
        {
            var stack = e.NewSize.Width > 0 && e.NewSize.Width < narrow;
            if (stack == (Grid.GetRow(value) == 1)) return;
            grid.ColumnDefinitions[1].Width = stack ? new GridLength(1, GridUnitType.Star) : new GridLength(nameWidth);
            grid.ColumnDefinitions[2].Width = stack ? GridLength.Auto : new GridLength(1, GridUnitType.Star);
            Grid.SetRow(value, stack ? 1 : 0);
            Grid.SetColumn(value, stack ? 1 : 2);
            Grid.SetColumnSpan(value, stack ? 2 : 1);
        };
        return grid;
    }

    /// <summary>A plain progress bar (a 4 DIP capsule), not the default thin line that reads as a slider.</summary>
    public static ProgressBar Meter(double fraction, Microsoft.UI.Xaml.Media.Brush? fill, D1VPalette p, string name)
    {
        var bar = new ProgressBar { Maximum = 1, Value = double.IsFinite(fraction) ? Math.Clamp(fraction, 0, 1) : 0, VerticalAlignment = VerticalAlignment.Center };
        bar.Resources["ProgressBarTrackHeight"] = 4d;
        bar.Resources["ProgressBarMinHeight"] = 4d;
        bar.Resources["ProgressBarCornerRadius"] = new CornerRadius(2);
        bar.Resources["ProgressBarTrackCornerRadius"] = new CornerRadius(2);
        bar.MinHeight = 4;
        bar.Background = p.Divider;
        if (fill is not null) bar.Foreground = fill;
        AutomationProperties.SetName(bar, name);
        return bar;
    }

    /// <summary>A quiet borderless button: secondary text, a background only on hover.</summary>
    public static Button Quiet(object content, D1VPalette p) => new()
    {
        Content = content,
        Background = p.Transparent,
        BorderThickness = new Thickness(0),
        Foreground = p.SecondaryText,
    };
}

/// <summary>Buttons side by side that wrap onto more lines when there is no room, so none is cut off.</summary>
public sealed partial class WrapRow : Panel
{
    public double Spacing { get; set; } = 8;

    public WrapRow(params UIElement?[] children)
    {
        foreach (var child in children)
            if (child is not null) Children.Add(child);
    }

    protected override Size MeasureOverride(Size availableSize) => Lay(availableSize.Width, arrange: false);

    protected override Size ArrangeOverride(Size finalSize)
    {
        Lay(finalSize.Width, arrange: true);
        return finalSize;
    }

    private Size Lay(double width, bool arrange)
    {
        double x = 0, y = 0, line = 0, widest = 0;
        foreach (var child in Children)
        {
            if (!arrange) child.Measure(new Size(width, double.PositiveInfinity));
            var size = child.DesiredSize;
            if (size.Width <= 0) continue;
            if (x > 0 && x + Spacing + size.Width > width + 0.5)
            {
                y += line + Spacing;
                x = line = 0;
            }
            if (x > 0) x += Spacing;
            if (arrange) child.Arrange(new Rect(x, y, size.Width, size.Height));
            x += size.Width;
            line = Math.Max(line, size.Height);
            widest = Math.Max(widest, x);
        }
        return new Size(widest, y + line);
    }
}
