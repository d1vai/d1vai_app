using D1V.Controls.Theme;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;

namespace D1V.Controls;

/// <summary>
/// The row of small icon buttons under an answer or a message (copy, fork, rewind, edit, read
/// aloud…), each with a quick <see cref="ActionTooltip"/>, and an optional caption ("3 hours ago",
/// "25m 00s · 51,300 tokens"). As on the Mac the whole line, caption included, is hidden until the
/// pointer is over the owning row or the row has keyboard focus; it is also shown while
/// <see cref="IsPinned"/>, after a touch or pen tap on the row, and on devices without a mouse.
/// A hidden line keeps its place (opacity only), so the layout does not jump and Tab still reaches
/// its buttons. It sits at the left, or at the right with <see cref="CaptionFirst"/>.
/// </summary>
public sealed class TurnActionBar : D1VControl
{
    public static readonly DependencyProperty ActionsProperty = Register<TurnActionBar, IReadOnlyList<TurnAction>?>(nameof(Actions));
    public static readonly DependencyProperty CaptionProperty =
        DependencyProperty.Register(nameof(Caption), typeof(string), typeof(TurnActionBar), new PropertyMetadata(null, (d, _) => ((TurnActionBar)d).OnCaptionChanged()));
    public static readonly DependencyProperty CaptionFirstProperty = Register<TurnActionBar, bool>(nameof(CaptionFirst), false);

    private bool _pointerOver;
    private bool _pinned;
    private bool _sticky;
    private UIElement? _owner;
    private StackPanel? _line;
    private StackPanel? _buttons;
    private TextBlock? _captionText;
    private Storyboard? _fade;
    private readonly Dictionary<string, FrameworkElement> _icons = new();

    public IReadOnlyList<TurnAction>? Actions { get => (IReadOnlyList<TurnAction>?)GetValue(ActionsProperty); set => SetValue(ActionsProperty, value); }
    public string? Caption { get => (string?)GetValue(CaptionProperty); set => SetValue(CaptionProperty, value); }
    /// <summary>Caption before the buttons (user messages: "3 hours ago ⑂ ↺ ✎ ⧉"); after them by default.</summary>
    public bool CaptionFirst { get => (bool)GetValue(CaptionFirstProperty); set => SetValue(CaptionFirstProperty, value); }

    /// <summary>Raised with the action's id.</summary>
    public event EventHandler<ActionInvokedEventArgs>? ActionInvoked;

    /// <summary>Shown whatever the pointer does (the answer is being read aloud).</summary>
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
        _fade?.Stop();
        _fade = null;
        _buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var action in Actions ?? Array.Empty<TurnAction>())
        {
            var icon = StatusGlyphs.ActionIcon(action.Glyph, p.SecondaryText);
            var button = UI.Ghost(icon, p, minHeight: 28);
            button.Width = 28;
            button.Height = 28;
            button.Padding = new Thickness(0);
            button.CornerRadius = new CornerRadius(4);
            button.IsEnabled = action.IsEnabled;
            button.Opacity = action.IsEnabled ? 1 : 0.4;
            ActionTooltip.Attach(button, action.Title, action.Detail);
            var id = action.Id;
            button.Click += (_, _) =>
            {
                ActionTooltip.Hide();
                ActionInvoked?.Invoke(this, new ActionInvokedEventArgs(id));
            };
            button.GotFocus += (_, _) => Apply(animated: true);
            button.LostFocus += (_, _) => ApplyLater();
            _icons[id] = icon;
            _buttons.Children.Add(button);
        }
        _line = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            HorizontalAlignment = CaptionFirst ? HorizontalAlignment.Right : HorizontalAlignment.Left,
        };
        _captionText = string.IsNullOrEmpty(Caption) ? null : UI.Text(Caption!, D1VTypography.Caption, p.TertiaryText);
        if (CaptionFirst && _captionText is not null) _line.Children.Add(_captionText);
        _line.Children.Add(_buttons);
        if (!CaptionFirst && _captionText is not null) _line.Children.Add(_captionText);
        _line.Opacity = ShouldShow() ? 1 : 0;
        return _line;
    }

    private void OnCaptionChanged()
    {
        // A new time or token count changes the text only: the buttons, and focus on them, stay.
        if (_captionText is not null && !string.IsNullOrEmpty(Caption)) _captionText.Text = Caption!;
        else Invalidate();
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
    /// Hooks the pointer and focus events of the row that owns the bar: hover or keyboard focus
    /// anywhere in the row reveals it, a touch or pen tap pins it for that row.
    /// </summary>
    public void TrackHover(UIElement row)
    {
        _owner = row;
        row.PointerEntered += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType != PointerDeviceType.Mouse) _sticky = true;
            _pointerOver = true;
            Apply(animated: true);
        };
        row.PointerExited += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType != PointerDeviceType.Mouse) return;
            _pointerOver = false;
            Apply(animated: true);
        };
        row.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.Pointer.PointerDeviceType == PointerDeviceType.Mouse) return;
            _sticky = true;
            Apply(animated: true);
        }), true);
        row.GotFocus += (_, _) => Apply(animated: true);
        row.LostFocus += (_, _) => ApplyLater();
    }

    /// <summary>The owning row is used for another message: nothing of the pointer's state stays.</summary>
    public void Reset()
    {
        _pointerOver = _sticky = _pinned = false;
        Apply(animated: false);
    }

    // Focus has not landed yet while LostFocus runs.
    private void ApplyLater() => DispatcherQueue?.TryEnqueue(() => Apply(animated: true));

    private bool ShouldShow() => _pinned || _pointerOver || _sticky || NoMouseCached.Value || HasKeyboardFocus();

    private void Apply(bool animated)
    {
        if (_line is null) return;
        var target = ShouldShow() ? 1.0 : 0.0;
        // A running or held animation would hide a plain assignment.
        var from = _line.Opacity;
        _fade?.Stop();
        _fade = null;
        _line.Opacity = target;
        if (!animated || Math.Abs(from - target) < 0.01 || !SystemTheme.AnimationsEnabled) return;
        var fade = new DoubleAnimation { From = from, To = target, Duration = TimeSpan.FromMilliseconds(120), FillBehavior = FillBehavior.Stop };
        Storyboard.SetTarget(fade, _line);
        Storyboard.SetTargetProperty(fade, "Opacity");
        _fade = new Storyboard();
        _fade.Children.Add(fade);
        _fade.Begin();
    }

    // Only keyboard focus: a clicked button must not keep the line on screen after the pointer left.
    private bool HasKeyboardFocus()
    {
        if (XamlRoot is null) return false;
        if (FocusManager.GetFocusedElement(XamlRoot) is not Control { FocusState: FocusState.Keyboard } focused) return false;
        var owner = (DependencyObject?)_owner ?? this;
        for (DependencyObject? current = focused; current is not null; current = VisualTreeHelper.GetParent(current))
            if (ReferenceEquals(current, owner)) return true;
        return false;
    }
}
