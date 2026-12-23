using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace D1V.Workbench.Common;

/// <summary>
/// The workbench views' factories. Text, icons, stacks, grids and the clipboard are D1V.Controls.UI's
/// (one implementation); this class adds what only the workbench needs.
/// </summary>
public static class Ui
{
    public static readonly FontFamily Emoji = new("Segoe UI Emoji");

    /// <summary>
    /// The theme views are built for. Views pick their brushes when they are created (rows again
    /// when they bind), so the host sets this from the window's theme and recreates its pages when
    /// the theme changes.
    /// </summary>
    public static ElementTheme Theme { get; set; } = ElementTheme.Light;

    /// <summary>The palette of <see cref="Theme"/>.</summary>
    public static D1VPalette Palette => D1VPalette.For(Theme);

    /// <summary>The palette of an element: its own theme once it is in a window, else <see cref="Theme"/>.</summary>
    public static D1VPalette PaletteOf(FrameworkElement element) => element.XamlRoot is null ? Palette : D1VPalette.For(element.ActualTheme);

    public static TextBlock Text(string text, double size, Brush foreground, Windows.UI.Text.FontWeight? weight = null, bool wrap = false,
        bool mono = false, int maxLines = 0, bool selectable = false) => UI.Text(text, size, foreground, weight, wrap, mono, maxLines, selectable);

    public static FontIcon Icon(string glyph, double size, Brush foreground) => UI.Icon(glyph, size, foreground);

    /// <summary>A vertically scrolling page whose content takes the viewport's width.</summary>
    /// <summary>
    /// A scrolling page column at the left, as wide as the window allows up to <paramref name="maxWidth"/>:
    /// not as wide as its longest line, which made the cards' width differ by page and language.
    /// </summary>
    public static ScrollViewer SettingsScroller(FrameworkElement content, double maxWidth)
    {
        var column = new Grid();
        column.ColumnDefinitions.Add(new ColumnDefinition { MaxWidth = maxWidth });
        column.Children.Add(content);
        return PageScroller(column);
    }

    public static ScrollViewer PageScroller(UIElement content) => new()
    {
        Content = content,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        HorizontalScrollMode = ScrollMode.Disabled,
        VerticalScrollMode = ScrollMode.Enabled,
    };

    public static StackPanel Row(double spacing, params UIElement?[] children) => UI.Row(spacing, children);

    public static StackPanel Column(double spacing, params UIElement?[] children) => UI.Column(spacing, children);

    /// <summary>A grid with the given column widths ("Auto,*,Auto"), children placed in order.</summary>
    public static Grid Columns(string widths, double spacing, params UIElement?[] children) => UI.Columns(widths, spacing, children);

    /// <summary>A grid with the given row heights ("Auto,*"), children placed in order.</summary>
    public static Grid Rows(string heights, params UIElement?[] children)
    {
        var grid = new Grid();
        foreach (var height in heights.Split(','))
            grid.RowDefinitions.Add(new RowDefinition { Height = ParseLength(height.Trim()) });
        var row = 0;
        foreach (var child in children)
        {
            if (child is FrameworkElement element)
            {
                Grid.SetRow(element, row);
                grid.Children.Add(element);
            }
            row++;
        }
        return grid;
    }

    public static GridLength ParseLength(string text) => UI.Length(text);

    public static Border Card(UIElement child, D1VPalette p, double radius = 8, double padding = 12) => new()
    {
        Child = child,
        Background = p.Surface,
        BorderBrush = p.Divider,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(radius),
        Padding = new Thickness(padding),
    };

    public static Border Divider(D1VPalette p, bool vertical = false) => vertical
        ? new Border { Width = 1, Background = p.Divider }
        : new Border { Height = 1, Background = p.Divider };

    /// <summary>A quiet icon button with a tooltip and an accessible name.</summary>
    public static Button IconButton(string glyph, string help, D1VPalette p, RoutedEventHandler? click = null, double size = 13)
    {
        var button = new Button
        {
            Content = Icon(glyph, size, p.SecondaryText),
            Padding = new Thickness(6),
            MinWidth = 28,
            MinHeight = 28,
            Background = p.Transparent,
            BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Help(button, help);
        if (click is not null) button.Click += click;
        return button;
    }

    /// <summary>A text button: the accent one for the main action, otherwise the standard one.</summary>
    public static Button Button(string text, RoutedEventHandler? click = null, bool accent = false, string? glyph = null)
    {
        var button = new Button
        {
            Content = glyph is null ? text : Row(6, new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = 12 }, new TextBlock { Text = text }),
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (accent && Application.Current?.Resources.TryGetValue("AccentButtonStyle", out var style) == true) button.Style = (Style)style;
        if (click is not null) button.Click += click;
        AutomationProperties.SetName(button, text);
        return button;
    }

    public static T Help<T>(T element, string text) where T : DependencyObject
    {
        ToolTipService.SetToolTip(element, text);
        AutomationProperties.SetName(element, text);
        return element;
    }

    public static Border Chip(string text, Brush foreground, Brush background, string? glyph = null)
    {
        var row = Row(4, glyph is null ? null : Icon(glyph, 10, foreground), Text(text, D1VTypography.Chip, foreground, D1VTypography.Medium));
        return new Border
        {
            Child = row,
            Background = background,
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(6, 1, 6, 2),
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    /// <summary>A small coloured dot (session colours, the "needs you" marker).</summary>
    public static Microsoft.UI.Xaml.Shapes.Ellipse Dot(Brush fill, double size = 7) => new()
    {
        Width = size,
        Height = size,
        Fill = fill,
        VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>A section title in settings and panes.</summary>
    public static TextBlock SectionTitle(string text, D1VPalette p) =>
        Text(text, D1VTypography.SectionLabel, p.SecondaryText, FontWeights.SemiBold);

    /// <summary>The empty state of a pane or page: an icon, a sentence, an optional action.</summary>
    public static FrameworkElement EmptyState(string glyph, string title, string? detail, D1VPalette p, string? action = null, RoutedEventHandler? onAction = null,
        bool spinner = false)
    {
        var column = Column(8,
            spinner ? new ProgressRing { IsActive = true, Width = 22, Height = 22, HorizontalAlignment = HorizontalAlignment.Center }
                    : Icon(glyph, 26, p.TertiaryText),
            new TextBlock
            {
                Text = title, FontSize = D1VTypography.RowTitle, FontWeight = FontWeights.SemiBold, Foreground = p.SecondaryText,
                TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Center,
            },
            detail is null ? null : new TextBlock
            {
                Text = detail, FontSize = D1VTypography.Caption, Foreground = p.TertiaryText, TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Center, MaxWidth = 340,
            },
            action is null ? null : Button(action, onAction, accent: true));
        if (column.Children.LastOrDefault() is Button b) b.HorizontalAlignment = HorizontalAlignment.Center;
        column.HorizontalAlignment = HorizontalAlignment.Center;
        column.VerticalAlignment = VerticalAlignment.Center;
        column.Padding = new Thickness(16);
        return column;
    }

    public static void CopyText(string text) => UI.CopyText(text);

    /// <summary>A menu item with an icon and a handler.</summary>
    public static MenuFlyoutItem MenuItem(string text, string? glyph, Action action, bool enabled = true)
    {
        var item = new MenuFlyoutItem { Text = text, IsEnabled = enabled };
        if (glyph is not null) item.Icon = new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons };
        item.Click += (_, _) => action();
        return item;
    }

    /// <summary>Segoe Fluent glyph for a task kind's symbol key (TaskBoardModel.KindSymbol).</summary>
    public static string KindGlyph(string symbol) => symbol switch
    {
        "terminal" => Glyph.Terminal,
        "globe" => Glyph.Globe,
        "person.2" => "",
        "bubble.left.and.bubble.right" => Glyph.Chat,
        "eye" => "",
        "clock" => Glyph.Clock,
        "hammer" => Glyph.Wrench,
        "iphone" => "",
        "puzzlepiece.extension" => "",
        "cloud" => "",
        _ => "",
    };

    /// <summary>Adds the D1V palette's hover background to a plain row.</summary>
    public static void Hover(Panel panel, Func<D1VPalette> palette, Func<bool>? isSelected = null)
    {
        panel.PointerEntered += (_, _) => { if (isSelected?.Invoke() != true) panel.Background = palette().Hover; };
        panel.PointerExited += (_, _) => { if (isSelected?.Invoke() != true) panel.Background = palette().Transparent; };
    }
}
