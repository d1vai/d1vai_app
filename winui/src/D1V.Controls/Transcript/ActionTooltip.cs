using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;

namespace D1V.Controls;

/// <summary>
/// The quick caption of small action buttons: a dark bubble with a title and an optional
/// description, shown 350 ms after the pointer rests on the element (the system ToolTip waits
/// about a second and cannot be styled with two text styles). Also shown on keyboard focus.
/// Narrator reads the title as the element's name and the description as its help text, so the
/// bubble itself is hidden from UI Automation.
/// <para>Use: <c>ActionTooltip.Attach(button, "Rewind", "Goes back to before this message…")</c>.</para>
/// </summary>
public static class ActionTooltip
{
    public static TimeSpan Delay { get; set; } = TimeSpan.FromMilliseconds(350);
    /// <summary>After one bubble closed, the next shows at once within this window (moving along a bar).</summary>
    public static TimeSpan Grace { get; set; } = TimeSpan.FromMilliseconds(400);

    private sealed class Caption
    {
        public string Title = "";
        public string? Detail;
    }

    private static readonly DependencyProperty CaptionProperty =
        DependencyProperty.RegisterAttached("D1VCaption", typeof(object), typeof(ActionTooltip), new PropertyMetadata(null));

    private static Popup? _popup;
    private static FrameworkElement? _target;
    private static DispatcherTimer? _timer;
    private static DateTimeOffset _lastHidden = DateTimeOffset.MinValue;

    /// <summary>Attaches (or updates) the caption of <paramref name="element"/>.</summary>
    public static void Attach(FrameworkElement element, string title, string? detail = null)
    {
        AutomationProperties.SetName(element, title);
        AutomationProperties.SetHelpText(element, detail ?? "");
        if (element.GetValue(CaptionProperty) is Caption existing)
        {
            existing.Title = title;
            existing.Detail = detail;
            if (_target == element && _popup?.IsOpen == true) Show(element);
            return;
        }
        element.SetValue(CaptionProperty, new Caption { Title = title, Detail = detail });
        element.PointerEntered += OnEntered;
        element.PointerExited += OnExited;
        element.PointerCanceled += OnExited;
        element.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(OnPressed), true);
        element.GotFocus += OnGotFocus;
        element.LostFocus += (s, _) => { if (ReferenceEquals(_target, s)) Hide(); };
        element.Unloaded += (s, _) => { if (ReferenceEquals(_target, s)) Hide(); };
    }

    private static void OnEntered(object sender, PointerRoutedEventArgs e)
    {
        if (e.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Touch) return;
        var element = (FrameworkElement)sender;
        _target = element;
        if (DateTimeOffset.Now - _lastHidden < Grace)
        {
            Show(element);
            return;
        }
        _timer ??= new DispatcherTimer();
        _timer.Stop();
        _timer.Interval = Delay;
        _timer.Tick -= OnTick;
        _timer.Tick += OnTick;
        _timer.Start();
    }

    private static void OnTick(object? sender, object e)
    {
        _timer?.Stop();
        if (_target is { } target) Show(target);
    }

    private static void OnExited(object sender, PointerRoutedEventArgs e)
    {
        if (ReferenceEquals(_target, sender)) Hide();
    }

    private static void OnPressed(object sender, PointerRoutedEventArgs e) => Hide(resetGrace: true);

    private static void OnGotFocus(object sender, RoutedEventArgs e)
    {
        var element = (FrameworkElement)sender;
        // Only keyboard focus shows the caption; a click focuses too and must not.
        if (element.FocusState == FocusState.Keyboard)
        {
            _target = element;
            Show(element);
        }
    }

    /// <summary>Closes the bubble (an action ran, a list scrolled).</summary>
    public static void Hide() => Hide(false);

    /// <summary>Shows the element's tooltip at once (galleries, tests).</summary>
    public static void ShowNow(FrameworkElement element) => Show(element);

    /// <summary>The open bubble (gallery screenshots render it separately: popups are not part of the page).</summary>
    internal static UIElement? OpenBubble => _popup is { IsOpen: true } popup ? popup.Child : null;

    private static void Hide(bool resetGrace)
    {
        _timer?.Stop();
        if (_popup is { IsOpen: true })
        {
            _popup.IsOpen = false;
            _lastHidden = resetGrace ? DateTimeOffset.MinValue : DateTimeOffset.Now;
        }
        _target = null;
    }

    private static void Show(FrameworkElement element)
    {
        if (element.XamlRoot is null || element.GetValue(CaptionProperty) is not Caption caption) return;
        var p = D1VPalette.For(element.ActualTheme);
        var stack = new StackPanel { Spacing = 1, MaxWidth = 320 };
        stack.Children.Add(UI.Text(caption.Title, 12, p.TooltipText, D1VTypography.Medium));
        if (!string.IsNullOrEmpty(caption.Detail))
            stack.Children.Add(UI.Text(caption.Detail, 11.5, p.TooltipDetail, wrap: true));
        var bubble = new Border
        {
            Child = stack,
            Background = p.TooltipBackground,
            BorderBrush = p.TooltipBorder,
            BorderThickness = new Thickness(0.5),
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(9, 6, 9, 7),
            Translation = new System.Numerics.Vector3(0, 0, 16),
            Shadow = new ThemeShadow(),
        };
        AutomationProperties.SetAccessibilityView(bubble, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);

        _popup ??= new Popup { IsHitTestVisible = false, ShouldConstrainToRootBounds = false };
        _popup.IsOpen = false;
        _popup.XamlRoot = element.XamlRoot;
        _popup.Child = bubble;

        bubble.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var size = bubble.DesiredSize;
        var origin = element.TransformToVisual(null).TransformPoint(new Windows.Foundation.Point(0, 0));
        var root = element.XamlRoot.Size;
        // Below the element, centred; above it when there is no room below; kept inside the window.
        var x = origin.X + element.ActualWidth / 2 - size.Width / 2;
        var y = origin.Y + element.ActualHeight + 6;
        if (y + size.Height > root.Height - 4) y = origin.Y - size.Height - 6;
        x = Math.Clamp(x, 4, Math.Max(4, root.Width - size.Width - 4));
        if (element.FlowDirection == FlowDirection.RightToLeft) x = Math.Clamp(origin.X - element.ActualWidth / 2 - size.Width / 2, 4, Math.Max(4, root.Width - size.Width - 4));
        _popup.HorizontalOffset = x;
        _popup.VerticalOffset = y;
        _popup.IsOpen = true;

        if (SystemTheme.AnimationsEnabled)
        {
            bubble.Opacity = 0;
            var fade = new DoubleAnimation { From = 0, To = 1, Duration = TimeSpan.FromMilliseconds(90) };
            Storyboard.SetTarget(fade, bubble);
            Storyboard.SetTargetProperty(fade, "Opacity");
            var storyboard = new Storyboard();
            storyboard.Children.Add(fade);
            storyboard.Begin();
        }
    }
}
