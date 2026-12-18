using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace D1V.Controls;

/// <summary>A centred placeholder: icon, title, detail and an optional button.</summary>
public sealed class EmptyState : D1VControl
{
    public static readonly DependencyProperty GlyphProperty = Register<EmptyState, string>(nameof(Glyph), Theme.Glyph.Inbox);
    public static readonly DependencyProperty TitleProperty = Register<EmptyState, string>(nameof(Title), "");
    public static readonly DependencyProperty DetailProperty = Register<EmptyState, string?>(nameof(Detail));
    public static readonly DependencyProperty ActionTitleProperty = Register<EmptyState, string?>(nameof(ActionTitle));

    public string Glyph { get => (string)GetValue(GlyphProperty); set => SetValue(GlyphProperty, value); }
    public string Title { get => (string)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string? Detail { get => (string?)GetValue(DetailProperty); set => SetValue(DetailProperty, value); }
    public string? ActionTitle { get => (string?)GetValue(ActionTitleProperty); set => SetValue(ActionTitleProperty, value); }

    public event EventHandler? ActionInvoked;

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 280, Padding = new Thickness(16, 24, 16, 24) };
        var icon = UI.Icon(Glyph, 24, p.TertiaryText);
        icon.Margin = new Thickness(0, 0, 0, 4);
        column.Children.Add(icon);
        var title = UI.Text(Title ?? "", D1VTypography.RowTitle, p.SecondaryText, D1VTypography.Medium, wrap: true);
        title.TextAlignment = TextAlignment.Center;
        title.HorizontalAlignment = HorizontalAlignment.Center;
        column.Children.Add(title);
        if (!string.IsNullOrEmpty(Detail))
        {
            var detail = UI.Text(Detail!, D1VTypography.Caption, p.TertiaryText, wrap: true);
            detail.TextAlignment = TextAlignment.Center;
            detail.HorizontalAlignment = HorizontalAlignment.Center;
            column.Children.Add(detail);
        }
        if (!string.IsNullOrEmpty(ActionTitle))
        {
            var button = UI.Outline(ActionTitle!, p, (_, _) => ActionInvoked?.Invoke(this, EventArgs.Empty));
            button.HorizontalAlignment = HorizontalAlignment.Center;
            button.Margin = new Thickness(0, 6, 0, 0);
            column.Children.Add(button);
        }
        return column;
    }
}
