using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls;

/// <summary>
/// Hands the vertical mouse wheel over a sideways scroller (code, a table, a diff) to the page
/// around it. A WinUI ScrollViewer with a long line keeps the wheel even when it cannot move up or
/// down, so the conversation stops scrolling while the pointer rests on such a block.
/// </summary>
internal static class WheelPassthrough
{
    public static void Attach(ScrollViewer inner)
    {
        // On the content, which sees the event before the ScrollViewer itself does.
        if (inner.Content is UIElement content) content.PointerWheelChanged += (_, e) => Pass(inner, content, e);
    }

    private static void Pass(ScrollViewer inner, UIElement content, PointerRoutedEventArgs e)
    {
        var wheel = e.GetCurrentPoint(content).Properties;
        // A sideways wheel, or Shift with the wheel, is for the block itself; Ctrl zooms.
        if (wheel.IsHorizontalMouseWheel || e.KeyModifiers != Windows.System.VirtualKeyModifiers.None) return;
        var delta = wheel.MouseWheelDelta;
        var canMove = inner.VerticalScrollMode != ScrollMode.Disabled
            && (delta > 0 ? inner.VerticalOffset > 0.5 : inner.VerticalOffset < inner.ScrollableHeight - 0.5);
        if (canMove) return;
        for (var parent = VisualTreeHelper.GetParent(inner); parent is not null; parent = VisualTreeHelper.GetParent(parent))
        {
            if (parent is not ScrollViewer { ScrollableHeight: > 0 } outer || outer.VerticalScrollMode == ScrollMode.Disabled) continue;
            outer.ChangeView(null, Math.Clamp(outer.VerticalOffset - delta, 0, outer.ScrollableHeight), null, disableAnimation: true);
            e.Handled = true;
            return;
        }
    }
}
