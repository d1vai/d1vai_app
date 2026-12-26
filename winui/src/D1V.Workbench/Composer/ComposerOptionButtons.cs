using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Composer;

/// <summary>
/// The quiet option buttons of the composer bars (SessionOptionLabel in SessionOptionMenus.swift):
/// icon, title, chevron, all drawn alike under a session's field and on the New Session page.
/// </summary>
internal static class ComposerOptionButtons
{
    public const string ModelGlyph = ComposerIcons.Model;
    public const string EffortGlyph = ComposerIcons.Effort;

    private static Geometry Hand() =>
        (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), ComposerIcons.Hand);

    /// <summary>An icon for a menu item (16 px).</summary>
    public static IconElement MenuIcon(string? glyph) => glyph is null
        ? new PathIcon { Data = Hand() }
        : new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons };

    /// <summary>An icon of a chip or a row.</summary>
    public static FrameworkElement Icon(string? glyph, double size = 12) => glyph == ComposerIcons.ForkSymbol
        ? new Viewbox { Width = size + 2, Height = size + 2, Child = D1V.Controls.ForkSymbol.MenuIcon() }
        : glyph is null
        ? new Viewbox { Width = size + 2, Height = size + 2, Child = new PathIcon { Data = Hand(), Width = 16, Height = 16 } }
        : new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = size };

    public static Button Create(RoutedEventHandler? click = null)
    {
        var button = new Button
        {
            Padding = new Thickness(8, 4, 8, 4), MinHeight = 28, MinWidth = 0, CornerRadius = new CornerRadius(4),
            BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
        };
        if (click is not null) button.Click += click;
        return button;
    }

    /// <summary>A chip that is on or off, the height of the others.</summary>
    public static ToggleButton CreateToggle() => new()
    {
        Padding = new Thickness(8, 4, 8, 4), MinHeight = 28, MinWidth = 0, CornerRadius = new CornerRadius(4),
        BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>A checked box on a tinted chip when on, an empty box when off.</summary>
    public static void ShowToggle(ToggleButton button, string title, bool on, D1VPalette p)
    {
        D1V.Controls.UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.SecondaryText, p.IsHighContrast ? p.OnAccent : p.Text,
            disabledForeground: p.TertiaryText);
        var r = button.Resources;
        var fill = p.IsHighContrast ? p.Selected : p.AccentSoft;
        var ink = p.IsHighContrast ? p.OnAccent : p.Text;
        foreach (var state in new[] { "", "PointerOver", "Pressed" })
        {
            r["ToggleButtonBackgroundChecked" + state] = fill;
            r["ToggleButtonForegroundChecked" + state] = ink;
            r["ToggleButtonBorderBrushChecked" + state] = fill;
        }
        r["ToggleButtonBackgroundDisabled"] = r["ToggleButtonBorderBrushDisabled"] = p.Transparent;
        r["ToggleButtonForegroundDisabled"] = r["ToggleButtonForegroundCheckedDisabled"] = p.TertiaryText;
        r["ToggleButtonBackgroundCheckedDisabled"] = r["ToggleButtonBorderBrushCheckedDisabled"] = p.Transparent;
        button.IsChecked = on;
        // CheckboxComposite when on, Checkbox when off.
        button.Content = Row(Icon(on ? "\uE73A" : "\uE739"), title, 200, chevron: false);
        AutomationProperties.SetName(button, title);
    }

    private static Grid Row(FrameworkElement icon, string title, double maxTitle, bool chevron)
    {
        var text = new TextBlock
        {
            Text = title, FontSize = D1VTypography.Caption, FontFamily = D1VTypography.Text, MaxWidth = maxTitle,
            TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
        };
        // A grid, so the title gives way before the icon and chevron do.
        var row = new Grid { ColumnSpacing = 6 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        List<FrameworkElement> parts = [icon, text];
        if (chevron) parts.Add(new FontIcon { Glyph = Glyph.ChevronDown, FontFamily = D1VTypography.Icons, FontSize = 8 });
        for (var i = 0; i < parts.Count; i++)
        {
            Grid.SetColumn(parts[i], i);
            row.Children.Add(parts[i]);
        }
        return row;
    }

    /// <summary>Shows <paramref name="title"/> in the button; a long one is cut with an ellipsis.</summary>
    /// <param name="glyph">Null for the raised hand.</param>
    /// <param name="described">The tooltip and screen reader text; by default the name followed by the title.</param>
    public static void Show(Button button, string? glyph, string title, string name, D1VPalette p, Brush? tint = null, double maxTitle = 200,
        bool chevron = true, string? described = null)
    {
        var brush = tint ?? p.SecondaryText;
        D1V.Controls.UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, brush, p.IsHighContrast ? p.OnAccent : tint ?? p.Text, disabledForeground: p.TertiaryText);
        button.Content = Row(Icon(glyph), title, maxTitle, chevron);
        described ??= name + ": " + title;
        AutomationProperties.SetName(button, described);
        ToolTipService.SetToolTip(button, described);
    }

    public static MenuFlyout EffortMenu(LocalEffort? current, Action<LocalEffort> pick)
    {
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var effort in LocalEffortTitles.Offered)
        {
            var value = effort;
            var item = new ToggleMenuFlyoutItem { Text = value.Title(), IsChecked = current == value };
            item.Click += (_, _) => pick(value);
            menu.Items.Add(item);
        }
        return menu;
    }

    /// <summary>The Planning chip beside the permission menu; a click ends planning. Hidden until <see cref="ShowPlan"/>.</summary>
    public static Button CreatePlanChip(Action end)
    {
        var button = Create((_, _) => end());
        button.Visibility = Visibility.Collapsed;
        return button;
    }

    public static void ShowPlan(Button button, bool planning, D1VPalette p)
    {
        button.Visibility = planning ? Visibility.Visible : Visibility.Collapsed;
        var ink = p.IsHighContrast ? p.Text : p.Accent;
        D1V.Controls.UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, ink, p.IsHighContrast ? p.OnAccent : ink, disabledForeground: p.TertiaryText);
        var content = Row(Icon(ComposerIcons.Plan), L.T("Planning"), 200, chevron: false);
        var close = new FontIcon { Glyph = Glyph.Close, FontFamily = D1VTypography.Icons, FontSize = 8 };
        Grid.SetColumn(close, 2); // the chevron's place
        content.Children.Add(close);
        button.Content = content;
        AutomationProperties.SetName(button, L.T("Turn off planning"));
        ToolTipService.SetToolTip(button, L.T("Planning: the agent only reads until you approve its plan. Click to turn off."));
    }

    public static MenuFlyout PresetMenu(LocalPermissionPreset current, Action<LocalPermissionPreset> pick, bool planning, Action plan, string? footer = null)
    {
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var preset in PermissionPresets.Offered)
        {
            var value = preset;
            var item = new ToggleMenuFlyoutItem
            {
                Text = ComposerOptions.PresetTitle(value), IsChecked = current == value,
                Icon = MenuIcon(ComposerIcons.Preset(value)),
            };
            ToolTipService.SetToolTip(item, ComposerOptions.PresetDetail(value));
            AutomationProperties.SetHelpText(item, ComposerOptions.PresetDetail(value));
            item.Click += (_, _) => pick(value);
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        var description = L.T("Reads and proposes a plan; works in the mode above once you approve it.");
        var first = new ToggleMenuFlyoutItem { Text = L.T("Plan First"), IsChecked = planning, Icon = MenuIcon(ComposerIcons.Plan) };
        AutomationProperties.SetHelpText(first, description);
        first.Click += (_, _) => plan();
        menu.Items.Add(first);
        menu.Items.Add(new MenuFlyoutItem { Text = description, IsEnabled = false });
        if (footer is not null)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            menu.Items.Add(new MenuFlyoutItem { Text = footer, IsEnabled = false });
        }
        return menu;
    }
}
