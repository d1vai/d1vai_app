using D1V.Controls;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace D1V.Workbench.Inspector;

public sealed partial class InspectorView
{
    private readonly Dictionary<string, HashSet<InspectorPane>> _minimized = [];
    private readonly Dictionary<InspectorPane, RenderTargetBitmap> _images = [];
    private readonly StackPanel _cards = new() { Spacing = 8 };
    private Button? _expand, _minimize;
    private bool _capturing;
    public event Action<bool>? PresentationRequested;
    public event Action? Emptied;
    public event Action? LastTabMinimized;

    private Border? _header;
    private bool _expanded;

    /// <summary>
    /// The shell's panel header: the tabs with Minimize and Expand at their end, inside the panel, so
    /// they cannot be taken for the window's caption buttons. Standalone hosts keep the plain strip.
    /// </summary>
    public void ShowPanelControls()
    {
        var root = (Grid)Content;
        root.Children.Remove(_strip);
        _strip.IsBare = true;
        _header = new Border { BorderThickness = new Thickness(0, 0, 0, 1) };
        Grid.SetRow(_header, 0);
        root.Children.Add(_header);
        BuildHeader();
    }

    private void BuildHeader()
    {
        if (_header is null) return;
        var palette = Ui.PaletteOf(this);
        if (_header.Child is Grid old) old.Children.Clear();
        // Not ChromeMinimize: that is the window's own button. DockBottom (the card goes to the bottom corner)
        // cannot be mistaken for the FullScreen arrows beside it.
        _minimize = Ui.IconButton("\uE90E", ViewStrings.T("Panel_Minimize"), palette, (_, _) => AsyncHandler.Run(MinimizeAsync));
        _expand = Ui.IconButton("\uE740", ViewStrings.T("Panel_Expand"), palette, (_, _) => PresentationRequested?.Invoke(!_expanded));
        _minimize.IsEnabled = _expand.IsEnabled = HasSelectedTab;
        _header.BorderBrush = palette.Divider;
        _header.Child = Ui.Columns("*,Auto,Auto", 4, _strip, _minimize, _expand);
        _header.Padding = new Thickness(0, 0, 6, 0);
        ApplyExpandButton();
    }

    public void SetExpanded(bool value)
    {
        if (_expand == null || value == _expanded) return;
        _expanded = value;
        ApplyExpandButton();
    }

    private void ApplyExpandButton()
    {
        if (_expand == null) return;
        var title = ViewStrings.T(_expanded ? "Panel_ShowSession" : "Panel_Expand");
        var color = Ui.PaletteOf(this).SecondaryText;
        _expand.Content = _expanded ? new TextBlock { Text = title, FontSize = 12, Foreground = color }
            : new FontIcon { Glyph = "\uE740", FontSize = 13, Foreground = color };
        ToolTipService.SetToolTip(_expand, title);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(_expand, title);
    }

    /// <summary>Views take their colours when they are built: after a theme change they are built again.</summary>
    private void OnThemeChanged()
    {
        _host.Children.Clear();
        // The terminal follows the theme by itself, and building it again would lose its screen.
        foreach (var pane in _panes.Keys.Where(p => p != InspectorPane.Terminal).ToList())
        {
            Release(_panes[pane]);
            _panes.Remove(pane);
        }
        BuildHeader();
        RefreshCards();
        Apply();
    }

    public FrameworkElement Previews => _cards;
    private bool Minimized(InspectorPane pane) => _sessionId is { } id && _minimized.TryGetValue(id, out var set) && set.Contains(pane);

    private async Task MinimizeAsync()
    {
        if (_capturing || _sessionId is not { } id || _model.TabsFor(id).Selected is not { } pane || CurrentPane is not { } view) return;
        _capturing = true;
        try
        {
            RenderTargetBitmap? image = new();
            try
            {
                var scale = Math.Min(440 / Math.Max(1, view.ActualWidth), 280 / Math.Max(1, view.ActualHeight));
                await image.RenderAsync(view, (int)(view.ActualWidth * scale), (int)(view.ActualHeight * scale));
            }
            catch (Exception) { image = null; } // Some terminal surfaces cannot be captured.
            if (_sessionId != id || CurrentPane != view || _model.TabsFor(id).Selected != pane) return;
            if (!_minimized.TryGetValue(id, out var set)) _minimized[id] = set = [];
            set.Add(pane);
            if (image != null) _images[pane] = image;
            _model.Close(pane, id);
            RefreshCards();
            FlushPending();
            if (_model.TabsFor(id).Selected == null) LastTabMinimized?.Invoke();
            else PresentationRequested?.Invoke(false);
        }
        finally { _capturing = false; }
    }

    private void RefreshCards()
    {
        _cards.Children.Clear();
        _cards.Visibility = Visibility.Collapsed;
        if (_sessionId is not { } id || !_minimized.TryGetValue(id, out var panes)) return;
        if (panes.Count == 0)
        {
            _minimized.Remove(id);
            return;
        }
        _cards.Visibility = Visibility.Visible;
        foreach (var pane in panes)
        {
            var palette = Ui.PaletteOf(this);
            void Restore(bool full)
            {
                if (_sessionId != id) return;
                Open(pane);
                PresentationRequested?.Invoke(full);
            }
            var actions = Ui.Columns("*,Auto,Auto,Auto", 3,
                new TextBlock { Text = pane.Title(), FontSize = 12, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis },
                Ui.IconButton("\uE740", ViewStrings.T("Panel_Expand"), palette, (_, _) => Restore(true)),
                Ui.IconButton("\uE90D", ViewStrings.T("Panel_Open"), palette, (_, _) => Restore(false)),
                Ui.IconButton("\uE711", ViewStrings.T("Panel_Close"), palette, (_, _) =>
                {
                    if (_sessionId != id) return;
                    panes.Remove(pane);
                    _images.Remove(pane);
                    if (_panes.Remove(pane, out var instance)) Release(instance);
                    RefreshCards();
                }));
            var open = new Button { Width = 210, Padding = new Thickness(0), HorizontalContentAlignment = HorizontalAlignment.Center };
            open.Content = _images.TryGetValue(pane, out var bitmap)
                ? new Image { Source = bitmap, MaxHeight = 110, MaxWidth = 202 } : new TextBlock { Text = pane.Title() };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(open, pane.Title());
            open.Click += (_, _) => Restore(false);
            var card = new Border { Background = palette.Surface, CornerRadius = new CornerRadius(10),
                Padding = new Thickness(6), Child = Ui.Rows("Auto,Auto", actions, open) };
            actions.Opacity = 0;
            card.PointerEntered += (_, _) => actions.Opacity = 1;
            card.PointerExited += (_, _) => actions.Opacity = 0;
            card.GotFocus += (_, _) => actions.Opacity = 1;
            _cards.Children.Add(card);
        }
    }
}
