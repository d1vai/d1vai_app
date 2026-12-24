using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace D1V.App.Shell;

/// <summary>
/// A thin vertical splitter between two columns. Drag with the mouse/pen/touch, or focus it (Tab)
/// and use Left/Right (Shift for bigger steps); double-click or Enter resets. Reports deltas in
/// layout direction, so it works mirrored in right-to-left layouts.
/// </summary>
public sealed partial class SplitterHandle : Grid
{
    private readonly Rectangle _line;
    private bool _dragging;
    private double _lastX;

    public SplitterHandle()
    {
        Width = 8;
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        IsTabStop = true;
        // The system frame around this 8 DIP grid reads as a thick bar: the thin line is the focus mark.
        UseSystemFocusVisuals = false;
        _line = new Rectangle { Width = 2, HorizontalAlignment = HorizontalAlignment.Center, Opacity = 0, RadiusX = 1, RadiusY = 1 };
        _line.Fill = (Brush)Application.Current.Resources["AccentFillColorDefaultBrush"];
        Children.Add(_line);
        // The accent differs per theme; follow the window's theme when it changes at run time.
        ActualThemeChanged += (_, _) => _line.Fill = WindowChrome.ThemeResource<Brush>(this, "AccentFillColorDefaultBrush");
        Loaded += (_, _) => _line.Fill = WindowChrome.ThemeResource<Brush>(this, "AccentFillColorDefaultBrush");
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        AutomationProperties.SetAutomationControlType(this, Microsoft.UI.Xaml.Automation.Peers.AutomationControlType.Thumb);

        // Only Tab and arrow keys bring focus here, never a menu or dialog handing it back.
        GettingFocus += (_, e) => { if (e.FocusState == FocusState.Programmatic) e.TryCancel(); };
        PointerEntered += (_, _) => _line.Opacity = 1;
        PointerExited += (_, _) => { if (!_dragging) _line.Opacity = 0; };
        // Only keyboard focus shows the line: focus that lands here by pointer or programmatically
        // (a window activated, a page closed) must not leave a bright bar on the sidebar's edge.
        GotFocus += (_, _) => _line.Opacity = FocusState == FocusState.Keyboard ? 1 : 0;
        LostFocus += (_, _) => _line.Opacity = 0;
        PointerPressed += OnPressed;
        PointerMoved += OnMoved;
        PointerReleased += OnReleased;
        PointerCaptureLost += (_, _) => EndDrag();
        DoubleTapped += (_, _) => Reset?.Invoke();
        KeyDown += OnKeyDown;
    }

    /// <summary>The pointer moved by this many DIPs in reading direction (positive = towards the end side).</summary>
    public event Action<double>? Dragged;
    public event Action? Reset;
    public event Action? DragCompleted;

    private void OnPressed(object sender, PointerRoutedEventArgs e)
    {
        _dragging = CapturePointer(e.Pointer);
        _lastX = e.GetCurrentPoint(null).Position.X;
        e.Handled = true;
    }

    private void OnMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging) return;
        var x = e.GetCurrentPoint(null).Position.X;
        var delta = x - _lastX;
        _lastX = x;
        if (FlowDirection == FlowDirection.RightToLeft) delta = -delta;
        if (delta != 0) Dragged?.Invoke(delta);
        e.Handled = true;
    }

    private void OnReleased(object sender, PointerRoutedEventArgs e)
    {
        ReleasePointerCapture(e.Pointer);
        EndDrag();
        e.Handled = true;
    }

    private void EndDrag()
    {
        if (!_dragging) return;
        _dragging = false;
        _line.Opacity = 0;
        DragCompleted?.Invoke();
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        var step = (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0 ? 40 : 10;
        var rtl = FlowDirection == FlowDirection.RightToLeft;
        switch (e.Key)
        {
            case VirtualKey.Left: Dragged?.Invoke(rtl ? step : -step); DragCompleted?.Invoke(); e.Handled = true; break;
            case VirtualKey.Right: Dragged?.Invoke(rtl ? -step : step); DragCompleted?.Invoke(); e.Handled = true; break;
            case VirtualKey.Enter: Reset?.Invoke(); e.Handled = true; break;
        }
    }
}
