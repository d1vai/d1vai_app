using D1V.Controls.Theme;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Animation;

namespace D1V.Controls;

/// <summary>
/// The row of small icon buttons under an answer or a message (copy, fork, rewind, edit, read
/// aloud…), each with a quick <see cref="ActionTooltip"/>, and an optional caption ("3 hours ago",
/// "25m 00s · 51,300 tokens"). Hidden until the pointer is over the owning row; always shown when
/// <see cref="IsPinned"/>, when a button has keyboard focus, after a touch or pen tap on the row,
/// and on devices without a mouse. Hidden buttons keep their place (opacity only), so the layout
/// does not jump and Tab still reaches them.
/// </summary>
public sealed class TurnActionBar : D1VControl
{
    public static readonly DependencyProperty ActionsProperty = Register<TurnActionBar, IReadOnlyList<TurnAction>?>(nameof(Actions));
    public static readonly DependencyProperty CaptionProperty = Register<TurnActionBar, string?>(nameof(Caption));
    public static readonly DependencyProperty CaptionFirstProperty = Register<TurnActionBar, bool>(nameof(CaptionFirst), false);

    private bool _revealed;
    private bool _pinned;
    private bool _sticky;
    private StackPanel? _buttons;
    private readonly Dictionary<string, FrameworkElement> _icons = new();

    public IReadOnlyList<TurnAction>? Actions { get => (IReadOnlyList<TurnAction>?)GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }
    public string? Caption { get => (string?)GetValue(CaptionProperty); set => SetValue(CaptionProperty, value); }
    /// <summary>Caption before the buttons (user messages: "3 hours ago ⑂ ↺ ✎ ⧉"); after them by default.</summary>
    public bool CaptionFirst { get => (bool)GetValue(CaptionFirstProperty); set => SetValue(CaptionFirstProperty, value); }

    /// <summary>Raised with the action's id.</summary>
    public event EventHandler<ActionInvokedEventArgs>? ActionInvoked;

    /// <summary>Always visible (the latest answer).</summary>
    public bool IsPinned
    {
        get => _pinned;
        set { _pinned = value; Apply(animated: false); }
    }

    /// <summary>True when no mouse is attached: hover cannot reveal anything, so bars always show.</summary>
    public static bool NoMouse
    {
        get
        {
            try { return new Windows.Devices.Input.MouseCapabilities().MousePresent == 0; }
            catch { return false; }
        }
    }

    private static readonly Lazy<bool> NoMouseCached = new(() => NoMouse);

    protected override UIElement Build()
    {
        var p = Palette;
        _icons.Clear();
        _flashes.Reset();
        _buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 0 };
        foreach (var action in Actions ?? Array.Empty<TurnAction>())
        {
            var icon = StatusGlyphs.ActionIcon(action.Glyph, p.SecondaryText);
            var button = UI.Ghost(icon, p, minHeight: 32);
            button.Width = 32;
            button.Height = 32;
            button.Padding = new Thickness(0);
            button.CornerRadius = new CornerRadius(6);
            button.IsEnabled = action.IsEnabled;
            button.Opacity = action.IsEnabled ? 1 : 0.4;
            ActionTooltip.Attach(button, action.Title, action.Detail);
            var id = action.Id;
            button.Click += (_, _) =>
            {
                ActionTooltip.Hide();
                ActionInvoked?.Invoke(this, new ActionInvokedEventArgs(id));
            };
            button.GotFocus += (_, _) => { _revealed = true; Apply(animated: true); };
            _icons[id] = icon;
            _buttons.Children.Add(button);
        }
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        TextBlock? caption = string.IsNullOrEmpty(Caption) ? null : UI.Text(Caption!, D1VTypography.Caption, p.TertiaryText);
        if (caption is not null) caption.Margin = CaptionFirst ? new Thickness(0, 0, 4, 0) : new Thickness(4, 0, 0, 0);
        if (CaptionFirst && caption is not null) row.Children.Add(caption);
        row.Children.Add(_buttons);
        if (!CaptionFirst && caption is not null) row.Children.Add(caption);
        Apply(animated: false);
        return row;
    }

    /// <summary>Shows a check on the action's button for a moment ("Copied").</summary>
    public async void Flash(string id, string doneGlyph = Glyph.Check)
    {
        try
        {
            if (!_icons.TryGetValue(id, out var icon) || icon is not FontIcon font) return;
            // Clicked again while it shows the check: the glyph from before the first click comes back.
            var generation = _flashes.Begin(id, font.Glyph);
            font.Glyph = doneGlyph;
            await Task.Delay(1500);
            // A later flash, or new buttons (a recycled row), own the glyph now.
            if (_flashes.End(id, generation) is { } original && _icons.TryGetValue(id, out var still) && ReferenceEquals(still, icon)) font.Glyph = original;
        }
        catch (Exception error) { AsyncHandler.Report(error); }
    }

    private readonly D1V.Controls.Text.FlashTracker _flashes = new();

    /// <summary>
    /// Hooks the pointer events of the row that owns the bar: hover reveals it, a touch or pen
    /// tap pins it for that row.
    /// </summary>
    public void TrackHover(UIElement row)
    {
        row.PointerEntered += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType != PointerDeviceType.Mouse) _sticky = true;
            _revealed = true;
            Apply(animated: true);
        };
        row.PointerExited += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType != PointerDeviceType.Mouse) return;
            _revealed = false;
            Apply(animated: true);
        };
        row.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.Pointer.PointerDeviceType == PointerDeviceType.Mouse) return;
            _sticky = true;
            Apply(animated: true);
        }), true);
        if (row is FrameworkElement element)
        {
            element.GettingFocus += (_, args) =>
            {
                if (args.FocusState == FocusState.Keyboard) { _revealed = true; Apply(animated: true); }
            };
        }
    }

    private void Apply(bool animated)
    {
        if (_buttons is null) return;
        var visible = _pinned || _revealed || _sticky || NoMouseCached.Value || FocusManagerHasFocusInside();
        var target = visible ? 1.0 : 0.0;
        if (Math.Abs(_buttons.Opacity - target) < 0.01) return;
        if (!animated || !SystemTheme.AnimationsEnabled)
        {
            _buttons.Opacity = target;
            return;
        }
        var fade = new DoubleAnimation { To = target, Duration = TimeSpan.FromMilliseconds(120) };
        Storyboard.SetTarget(fade, _buttons);
        Storyboard.SetTargetProperty(fade, "Opacity");
        var storyboard = new Storyboard();
        storyboard.Children.Add(fade);
        storyboard.Begin();
    }

    private bool FocusManagerHasFocusInside()
    {
        if (XamlRoot is null || _buttons is null) return false;
        var focused = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject;
        return focused is not null && UI.Ancestor<TurnActionBar>(focused) == this;
    }
}
