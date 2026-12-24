using D1V.Controls.Theme;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;

namespace D1V.Controls;

/// <summary>
/// Small factories for the code-built controls: text, icons, stacks and the workbench buttons. Public:
/// the workbench views (D1V.Workbench) use the same helpers; D1V.Workbench.Common.Ui adds the
/// workbench-only ones (palette of an element, empty states, menus) and forwards the rest here.
/// </summary>
public static class UI
{
    /// <summary>
    /// Shows a dialog unless another one is already open in the same XAML root (WinUI allows only one, and
    /// ShowAsync throws otherwise). Returns <see cref="ContentDialogResult.None"/> when it could not be shown.
    /// </summary>
    public static async Task<ContentDialogResult> ShowDialogAsync(ContentDialog dialog)
    {
        if (dialog.XamlRoot is { } root && VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Any(p => p.Child is ContentDialog))
            return ContentDialogResult.None;
        try { return await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { return ContentDialogResult.None; }
    }

    public static TextBlock Text(string text, double size, Brush foreground, Windows.UI.Text.FontWeight? weight = null, bool wrap = false,
                                 bool mono = false, int maxLines = 0, bool selectable = false)
    {
        var block = new TextBlock
        {
            Text = text,
            FontSize = size,
            Foreground = foreground,
            FontFamily = mono ? D1VTypography.Code : D1VTypography.Text,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis,
            IsTextSelectionEnabled = selectable,
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (weight is { } w) block.FontWeight = w;
        if (maxLines > 0) block.MaxLines = maxLines;
        return block;
    }

    /// <summary>Keeps a wrapping field's placeholder on one line, ending in an ellipsis when the field is narrow.</summary>
    public static void SingleLinePlaceholder(TextBox box)
    {
        box.Loaded += (_, _) => Apply(box);

        static void Apply(DependencyObject parent)
        {
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
            {
                var child = VisualTreeHelper.GetChild(parent, i);
                if (child is TextBlock { Name: "PlaceholderTextContentPresenter" } placeholder)
                {
                    placeholder.TextWrapping = TextWrapping.NoWrap;
                    placeholder.TextTrimming = TextTrimming.CharacterEllipsis;
                }
                else Apply(child);
            }
        }
    }

    public static FontIcon Icon(string glyph, double size, Brush foreground) => new()
    {
        Glyph = glyph,
        FontFamily = D1VTypography.Icons,
        FontSize = size,
        Foreground = foreground,
        VerticalAlignment = VerticalAlignment.Center,
        IsTextScaleFactorEnabled = false,
    };

    public static StackPanel Row(double spacing, params UIElement?[] children)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = spacing };
        foreach (var child in children)
            if (child is not null) Adopt(panel, child);
        return panel;
    }

    public static StackPanel Column(double spacing, params UIElement?[] children)
    {
        var panel = new StackPanel { Orientation = Orientation.Vertical, Spacing = spacing };
        foreach (var child in children)
            if (child is not null) Adopt(panel, child);
        return panel;
    }

    /// <summary>A grid with the given column widths ("auto", "*", "2*", or pixels) and children placed by column.</summary>
    public static Grid Columns(string widths, double spacing, params UIElement?[] children)
    {
        var grid = new Grid { ColumnSpacing = spacing };
        foreach (var part in widths.Split(','))
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = Length(part) });
        }
        for (var i = 0; i < children.Length; i++)
        {
            if (children[i] is not { } child) continue;
            Grid.SetColumn((FrameworkElement)child, i);
            Adopt(grid, child);
        }
        return grid;
    }

    /// <summary>
    /// Adds <paramref name="child"/> to <paramref name="panel"/>, refusing an element that already has a
    /// parent with an exception that names both. XAML's own error for that (0x800F1000) surfaces later,
    /// in native code, and ends the process; an element is shown in one place, so build one per place.
    /// </summary>
    public static void Adopt(Panel panel, UIElement child)
    {
        if (child is FrameworkElement { Parent: { } parent } element && !ReferenceEquals(parent, panel))
            throw new InvalidOperationException($"{element.GetType().Name} '{AutomationProperties.GetName(element)}' is already a child of {parent.GetType().Name}; it cannot be added to a {panel.GetType().Name} too.");
        panel.Children.Add(child);
    }

    /// <summary>"auto"/"Auto", "*", "2*" or pixels (invariant culture).</summary>
    public static GridLength Length(string text)
    {
        var p = text.Trim();
        if (p.Equals("auto", StringComparison.OrdinalIgnoreCase)) return GridLength.Auto;
        if (p.EndsWith('*'))
            return new GridLength(p.Length == 1 ? 1 : double.Parse(p[..^1], System.Globalization.CultureInfo.InvariantCulture), GridUnitType.Star);
        return new GridLength(double.Parse(p, System.Globalization.CultureInfo.InvariantCulture));
    }

    public static Border Card(UIElement child, Brush background, Brush? border, double radius, Thickness padding) => new()
    {
        Child = child,
        Background = background,
        BorderBrush = border,
        BorderThickness = border is null ? new Thickness(0) : new Thickness(1),
        CornerRadius = new CornerRadius(radius),
        Padding = padding,
    };

    public static Rectangle Divider(Brush brush, bool vertical = false) => vertical
        ? new Rectangle { Width = 1, Fill = brush, VerticalAlignment = VerticalAlignment.Stretch }
        : new Rectangle { Height = 1, Fill = brush, HorizontalAlignment = HorizontalAlignment.Stretch };

    /// <summary>Lightweight styling: sets the brushes a Button's default template reads, per state.</summary>
    public static void StyleButton(ButtonBase button, Brush background, Brush hover, Brush pressed, Brush foreground,
                                   Brush? hoverForeground = null, Brush? border = null, Brush? disabledForeground = null)
    {
        var r = button.Resources;
        r["ButtonBackground"] = background;
        r["ButtonBackgroundPointerOver"] = hover;
        r["ButtonBackgroundPressed"] = pressed;
        r["ButtonBackgroundDisabled"] = background;
        r["ButtonForeground"] = foreground;
        r["ButtonForegroundPointerOver"] = hoverForeground ?? foreground;
        r["ButtonForegroundPressed"] = hoverForeground ?? foreground;
        r["ButtonForegroundDisabled"] = disabledForeground ?? foreground;
        var b = border ?? background;
        r["ButtonBorderBrush"] = b;
        r["ButtonBorderBrushPointerOver"] = b;
        r["ButtonBorderBrushPressed"] = b;
        r["ButtonBorderBrushDisabled"] = b;
        // The same for toggle and dropdown buttons, which read their own keys.
        r["ToggleButtonBackground"] = background;
        r["ToggleButtonBackgroundPointerOver"] = hover;
        r["ToggleButtonBackgroundPressed"] = pressed;
        r["ToggleButtonForeground"] = foreground;
        r["ToggleButtonForegroundPointerOver"] = hoverForeground ?? foreground;
        r["ToggleButtonBorderBrush"] = b;
        r["ToggleButtonBorderBrushPointerOver"] = b;
        r["ToggleButtonBorderBrushPressed"] = b;
        button.Background = background;
        button.Foreground = foreground;
        button.BorderBrush = b;
    }

    /// <summary>Quiet button: secondary text, hover fill, no border (the Mac app's ghost style).</summary>
    public static Button Ghost(object content, D1VPalette p, RoutedEventHandler? click = null, string? name = null, double minHeight = 28)
    {
        var button = new Button
        {
            Content = content,
            Padding = new Thickness(6, 3, 6, 3),
            CornerRadius = new CornerRadius(4),
            MinHeight = minHeight,
            BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.SecondaryText, p.Text);
        if (click is not null) button.Click += click;
        if (name is not null) AutomationProperties.SetName(button, name);
        return button;
    }

    /// <summary>A small filled button for the primary choice on a card (Allow Once, Send, the first wrap-up action).</summary>
    public static Button Filled(string text, D1VPalette p, RoutedEventHandler? click = null)
    {
        var button = new Button
        {
            Content = text,
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Padding = new Thickness(10, 5, 10, 6),
            CornerRadius = new CornerRadius(4),
            MinHeight = 32,
            BorderThickness = new Thickness(0),
        };
        StyleButton(button, p.Accent, p.Accent, p.Accent, p.OnAccent);
        button.PointerEntered += (_, _) => button.Opacity = 0.9;
        button.PointerExited += (_, _) => button.Opacity = 1;
        if (click is not null) button.Click += click;
        return button;
    }

    /// <summary>A bordered secondary button for cards (Always Allow, Reject, other wrap-up actions).</summary>
    public static Button Outline(string text, D1VPalette p, RoutedEventHandler? click = null)
    {
        var button = new Button
        {
            Content = text,
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Padding = new Thickness(10, 5, 10, 6),
            CornerRadius = new CornerRadius(4),
            MinHeight = 32,
            BorderThickness = new Thickness(1),
        };
        StyleButton(button, p.Surface, p.Hover, p.Pressed, p.Text, border: p.Divider);
        if (click is not null) button.Click += click;
        return button;
    }

    /// <summary>A disclosure chevron that points right, or down when expanded.</summary>
    public static FontIcon Chevron(D1VPalette p, bool expanded, double size = D1VTypography.Chevron + 1) =>
        Icon(expanded ? Glyph.ChevronDown : Glyph.ChevronRight, size, p.TertiaryText);

    /// <summary>A small coloured tag (a tool name, a port, a kind).</summary>
    public static Border Chip(string text, Brush color, D1VPalette p, bool filled = false, string? glyph = null)
    {
        var row = Row(4);
        if (glyph is not null) row.Children.Add(Icon(glyph, 9, color));
        row.Children.Add(Text(text, D1VTypography.Chip, color, FontWeights.Medium));
        return new Border
        {
            Child = row,
            Padding = new Thickness(6, 2, 6, 2),
            CornerRadius = new CornerRadius(4),
            Background = filled ? (color is SolidColorBrush s ? new SolidColorBrush(Windows.UI.Color.FromArgb(36, s.Color.R, s.Color.G, s.Color.B)) : p.Fill) : p.Transparent,
            BorderBrush = filled ? p.Transparent : color,
            BorderThickness = new Thickness(filled ? 0 : 1),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Left,
            Opacity = filled ? 1 : 0.85,
        };
    }

    public static void CopyText(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContent(package);
        try { Clipboard.Flush(); } catch { }
    }

    /// <summary>Accessible name and optional help text in one call.</summary>
    public static T Named<T>(this T element, string name, string? help = null) where T : DependencyObject
    {
        AutomationProperties.SetName(element, name);
        if (!string.IsNullOrEmpty(help)) AutomationProperties.SetHelpText(element, help);
        return element;
    }

    public static T At<T>(this T element, int row, int column = 0) where T : FrameworkElement
    {
        Grid.SetRow(element, row);
        Grid.SetColumn(element, column);
        return element;
    }

    /// <summary>Walks the visual tree depth-first in document order.</summary>
    public static IEnumerable<T> Descendants<T>(DependencyObject root) where T : DependencyObject
    {
        var count = VisualTreeHelper.GetChildrenCount(root);
        for (var i = 0; i < count; i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is T match) yield return match;
            foreach (var nested in Descendants<T>(child)) yield return nested;
        }
    }

    public static T? Ancestor<T>(DependencyObject? start, DependencyObject? stopAt = null) where T : DependencyObject
    {
        var current = start;
        while (current is not null && current != stopAt)
        {
            if (current is T match) return match;
            current = VisualTreeHelper.GetParent(current);
        }
        return null;
    }
}
