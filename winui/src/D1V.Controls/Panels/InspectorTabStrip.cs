using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace D1V.Controls;

/// <summary>
/// The side panel's tab strip: compact tabs (icon + title, close button on hover or when selected),
/// a "+" button with a flyout of tabs to open, and an overflow chevron listing every tab when they
/// do not fit. Built by hand rather than restyling TabView: TabView's tabs are tall and its
/// overflow scrolls instead of listing. Arrow keys move between tabs, Ctrl+W closes the selected one,
/// Delete closes the focused one.
/// </summary>
public sealed class InspectorTabStrip : D1VControl
{
    public static readonly DependencyProperty TabsProperty = Register<InspectorTabStrip, IReadOnlyList<InspectorTab>?>(nameof(Tabs));
    public static readonly DependencyProperty SelectedIdProperty = Register<InspectorTabStrip, string?>(nameof(SelectedId));
    public static readonly DependencyProperty AddableTabsProperty = Register<InspectorTabStrip, IReadOnlyList<InspectorTab>?>(nameof(AddableTabs));

    private readonly List<Button> _tabButtons = new();

    public IReadOnlyList<InspectorTab>? Tabs { get => (IReadOnlyList<InspectorTab>?)GetValue(TabsProperty); set => SetValue(TabsProperty, value); }
    public string? SelectedId { get => (string?)GetValue(SelectedIdProperty); set => SetValue(SelectedIdProperty, value); }
    /// <summary>Entries of the "+" flyout.</summary>
    public IReadOnlyList<InspectorTab>? AddableTabs { get => (IReadOnlyList<InspectorTab>?)GetValue(AddableTabsProperty); set => SetValue(AddableTabsProperty, value); }

    public event EventHandler<TextEventArgs>? TabSelected;
    public event EventHandler<TextEventArgs>? TabClosed;
    /// <summary>A "+" flyout entry was chosen (its id).</summary>
    public event EventHandler<TextEventArgs>? TabAdded;

    /// <summary>No fill and no line of its own: the host draws the header the strip sits in.</summary>
    public bool IsBare { get; set; }

    public InspectorTabStrip() : this(true) { }

    // A workbench handles Ctrl+W once at the window, including when focus is outside the strip.
    public InspectorTabStrip(bool registerCloseShortcut)
    {
        if (!registerCloseShortcut) return;
        var close = new KeyboardAccelerator { Key = VirtualKey.W, Modifiers = VirtualKeyModifiers.Control };
        close.Invoked += (_, e) =>
        {
            if (SelectedId is { } id && Tabs?.FirstOrDefault(t => t.Id == id) is { IsClosable: true })
            {
                e.Handled = true;
                TabClosed?.Invoke(this, new TextEventArgs(id));
            }
        };
        KeyboardAccelerators.Add(close);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    protected override UIElement Build()
    {
        var p = Palette;
        var tabs = Tabs ?? Array.Empty<InspectorTab>();
        _tabButtons.Clear();

        var selectedIndex = -1;
        for (var i = 0; i < tabs.Count; i++) if (tabs[i].Id == SelectedId) selectedIndex = i;
        var strip = new TabsPanel { SelectedIndex = selectedIndex };
        AutomationProperties.SetName(strip, Strings.Get("Tabs"));
        for (var i = 0; i < tabs.Count; i++)
        {
            var button = TabButton(tabs[i], i, tabs.Count, p);
            strip.Children.Add(button);
            _tabButtons.Add(button);
        }

        var add = UI.Ghost(UI.Icon(Glyph.Add, 12, p.SecondaryText), p, name: Strings.Get("AddTab"), minHeight: 32);
        add.Width = 32;
        add.Padding = new Thickness(0);
        ActionTooltip.Attach(add, Strings.Get("AddTab"));
        // Opens leftwards: the button sits at the window's right edge.
        var addMenu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        foreach (var entry in AddableTabs ?? Array.Empty<InspectorTab>())
        {
            var item = new MenuFlyoutItem { Text = entry.Title, Icon = new FontIcon { Glyph = entry.Glyph, FontFamily = D1VTypography.Icons } };
            var id = entry.Id;
            item.Click += (_, _) => TabAdded?.Invoke(this, new TextEventArgs(id));
            addMenu.Items.Add(item);
        }
        add.Flyout = addMenu;
        add.IsEnabled = addMenu.Items.Count > 0;

        // Tabs that do not fit are listed under a count; the panel reports how many it left out.
        var count = UI.Text("", D1VTypography.Caption, p.SecondaryText);
        var overflow = UI.Ghost(UI.Row(3, count, UI.Icon(Glyph.ChevronDown, 9, p.SecondaryText)), p, minHeight: 32);
        overflow.Visibility = Visibility.Collapsed;
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        foreach (var tab in tabs)
        {
            var item = new ToggleMenuFlyoutItem { Text = tab.Title, IsChecked = tab.Id == SelectedId };
            var id = tab.Id;
            item.Click += (_, _) => Select(id);
            menu.Items.Add(item);
        }
        overflow.Flyout = menu;
        strip.HiddenChanged += hidden =>
        {
            count.Text = hidden.ToString();
            overflow.Visibility = hidden > 0 ? Visibility.Visible : Visibility.Collapsed;
            ActionTooltip.Attach(overflow, Strings.Format("MoreTabs", hidden));
            AutomationProperties.SetName(overflow, Strings.Format("MoreTabs", hidden));
            // Hidden tabs leave the tab order.
            for (var i = 0; i < _tabButtons.Count; i++) _tabButtons[i].IsTabStop = !strip.IsHidden(i);
        };

        var row = UI.Columns("*,auto,auto", 2, strip, overflow, add);
        row.Padding = new Thickness(2, 4, 6, 4);
        if (IsBare) return new Border { Child = row };
        return new Border { Child = row, BorderBrush = p.Divider, BorderThickness = new Thickness(0, 0, 0, 1), Background = p.Sidebar };
    }

    private Button TabButton(InspectorTab tab, int index, int count, D1VPalette p)
    {
        var selected = tab.Id == SelectedId;
        var title = UI.Text(tab.Title, D1VTypography.Caption, selected ? p.Text : p.SecondaryText, selected ? D1VTypography.Medium : D1VTypography.Regular);
        title.MaxWidth = 160;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var content = UI.Row(6, UI.Icon(tab.Glyph, 12, selected ? p.Text : p.SecondaryText), title);
        Button? close = null;
        if (tab.IsClosable)
        {
            close = UI.Ghost(UI.Icon(Glyph.Close, 8, p.SecondaryText), p, (_, _) => TabClosed?.Invoke(this, new TextEventArgs(tab.Id)), Strings.Format("CloseTab", tab.Title), minHeight: 20);
            close.Width = 20;
            close.Height = 20;
            close.Padding = new Thickness(0);
            // Not a tab stop: Delete on the focused tab (and Ctrl+W) closes it.
            ActionTooltip.Attach(close, Strings.Format("CloseTab", tab.Title) + " (Ctrl+W)");
            close.IsTabStop = false;
            close.Opacity = selected ? 1 : 0;
            content.Children.Add(close);
        }
        var button = new Button
        {
            Content = content,
            MinHeight = 32,
            Padding = new Thickness(10, 4, close is null ? 10 : 4, 4),
            CornerRadius = new CornerRadius(4),
            BorderThickness = new Thickness(0),
        };
        UI.StyleButton(button, selected ? p.Selected : p.Transparent, selected ? p.Selected : p.Hover, p.Pressed, p.Text);
        button.Click += (_, _) => Select(tab.Id);
        if (close is not null)
        {
            button.PointerEntered += (_, _) => close.Opacity = 1;
            button.PointerExited += (_, _) => close.Opacity = selected ? 1 : 0;
            button.GotFocus += (_, _) => close.Opacity = 1;
            button.LostFocus += (_, _) => close.Opacity = selected ? 1 : 0;
            // Middle click closes, as in browsers.
            button.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) =>
            {
                if (e.GetCurrentPoint(button).Properties.PointerUpdateKind == Microsoft.UI.Input.PointerUpdateKind.MiddleButtonReleased)
                    TabClosed?.Invoke(this, new TextEventArgs(tab.Id));
            }), true);
        }
        button.KeyDown += (_, e) =>
        {
            var delta = e.Key switch { VirtualKey.Left => -1, VirtualKey.Right => 1, _ => 0 };
            if (FlowDirection == FlowDirection.RightToLeft) delta = -delta;
            if (delta != 0)
            {
                var at = _tabButtons.IndexOf(button);
                var next = at + delta;
                while (next >= 0 && next < _tabButtons.Count && !_tabButtons[next].IsTabStop) next += delta;
                if (next >= 0 && next < _tabButtons.Count) _tabButtons[next].Focus(FocusState.Keyboard);
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Delete && tab.IsClosable)
            {
                TabClosed?.Invoke(this, new TextEventArgs(tab.Id));
                e.Handled = true;
            }
        };
        AutomationProperties.SetName(button, tab.Title);
        AutomationProperties.SetPositionInSet(button, index + 1);
        AutomationProperties.SetSizeOfSet(button, count);
        if (selected) AutomationProperties.SetItemStatus(button, Strings.Get("Selected"));
        return button;
    }

    private void Select(string id)
    {
        SelectedId = id;
        TabSelected?.Invoke(this, new TextEventArgs(id));
    }
}

/// <summary>
/// Lays tabs out in a row and leaves out (arranges at zero size) those that do not fit, never
/// the selected one, then reports how many it left out.
/// </summary>
internal sealed class TabsPanel : Panel
{
    private bool[] _hidden = Array.Empty<bool>();
    private int _reported = -1;

    public int SelectedIndex { get; set; } = -1;
    public double Spacing { get; set; } = 2;

    public event Action<int>? HiddenChanged;

    public bool IsHidden(int index) => index < _hidden.Length && _hidden[index];

    protected override Windows.Foundation.Size MeasureOverride(Windows.Foundation.Size available)
    {
        var count = Children.Count;
        var widths = new double[count];
        double height = 0;
        for (var i = 0; i < count; i++)
        {
            Children[i].Measure(new Windows.Foundation.Size(double.PositiveInfinity, available.Height));
            widths[i] = Children[i].DesiredSize.Width;
            height = Math.Max(height, Children[i].DesiredSize.Height);
        }
        _hidden = new bool[count];
        // The selected tab first, then the others in order while they fit.
        var used = SelectedIndex >= 0 && SelectedIndex < count ? widths[SelectedIndex] : 0;
        for (var i = 0; i < count; i++)
        {
            if (i == SelectedIndex) continue;
            if (used + Spacing + widths[i] > available.Width) _hidden[i] = true;
            else used += Spacing + widths[i];
        }
        var hidden = _hidden.Count(h => h);
        if (hidden != _reported)
        {
            _reported = hidden;
            DispatcherQueue?.TryEnqueue(() => HiddenChanged?.Invoke(hidden));
        }
        return new Windows.Foundation.Size(Math.Min(used, available.Width), height);
    }

    protected override Windows.Foundation.Size ArrangeOverride(Windows.Foundation.Size final)
    {
        double x = 0;
        for (var i = 0; i < Children.Count; i++)
        {
            var child = Children[i];
            if (IsHidden(i))
            {
                child.Arrange(new Windows.Foundation.Rect(0, 0, 0, 0));
                continue;
            }
            child.Arrange(new Windows.Foundation.Rect(x, 0, child.DesiredSize.Width, final.Height));
            x += child.DesiredSize.Width + Spacing;
        }
        return final;
    }
}
