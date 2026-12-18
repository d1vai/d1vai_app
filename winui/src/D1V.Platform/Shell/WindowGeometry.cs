namespace D1V.Platform.Shell;

/// <summary>A rectangle in physical pixels (RectInt32 without the WinRT type, so it can be tested anywhere).</summary>
public readonly record struct PixelRect(int X, int Y, int Width, int Height);

/// <summary>
/// The arithmetic of the custom title bar and of the window's adaptive layout, kept apart from
/// XAML so it can be tested with the values a minimised or half-created window reports: a size of
/// zero, garbage insets, a rasterization scale of 0, NaN or infinity. GridLength and RectInt32
/// throw on negative, NaN or infinite values, and an exception in an AppWindow.Changed handler ends
/// the process, so every length a window computes goes through <see cref="SafeLength"/>.
/// </summary>
public static class WindowGeometry
{
    /// <summary>The largest length (in DIPs or pixels) a window ever uses; anything beyond is garbage.</summary>
    public const double MaxLength = 100_000;

    /// <summary>A length GridLength accepts: finite, at least 0, at most <see cref="MaxLength"/>; anything else is <paramref name="fallback"/>.</summary>
    public static double SafeLength(double value, double fallback = 0)
    {
        if (double.IsNaN(value) || double.IsInfinity(value)) return Math.Clamp(fallback, 0, MaxLength);
        return Math.Clamp(value, 0, MaxLength);
    }

    /// <summary>A usable rasterization scale: finite and positive, else 1.</summary>
    public static double SafeScale(double scale) => double.IsFinite(scale) && scale > 0.01 ? scale : 1;

    /// <summary>
    /// True when the title bar regions can be measured: the window is not minimised and has a size.
    /// A minimised window reports a size of 0 (or a sentinel position) and insets that mean nothing.
    /// </summary>
    public static bool CanMeasure(bool minimized, int width, int height) => !minimized && width > 0 && height > 0;

    /// <summary>
    /// The widths (in DIPs) of the title bar's columns kept free for the system caption buttons,
    /// from the insets the system reports in physical pixels.
    /// </summary>
    public static (double Left, double Right) CaptionInsets(double leftInset, double rightInset, double scale)
    {
        var s = SafeScale(scale);
        return (SafeLength(leftInset / s), SafeLength(rightInset / s));
    }

    /// <summary>
    /// A passthrough region in physical pixels from an element's bounds in DIPs, or null when the
    /// bounds are not usable (NaN, infinite, empty or beyond any screen).
    /// </summary>
    public static PixelRect? ToPixels(double x, double y, double width, double height, double scale)
    {
        if (!double.IsFinite(x) || !double.IsFinite(y) || !double.IsFinite(width) || !double.IsFinite(height)) return null;
        if (width <= 0 || height <= 0) return null;
        var s = SafeScale(scale);
        double px = Math.Round(x * s), py = Math.Round(y * s), pw = Math.Round(width * s), ph = Math.Round(height * s);
        if (Math.Abs(px) > MaxLength || Math.Abs(py) > MaxLength || pw > MaxLength || ph > MaxLength) return null;
        if (pw < 1 || ph < 1) return null;
        return new PixelRect((int)px, (int)py, (int)pw, (int)ph);
    }

    /// <summary>
    /// Below this window width (in DIPs) the main window's sidebar stops taking a column and becomes
    /// an overlay the hamburger opens (NavigationView's Minimal mode), so the conversation keeps its
    /// width. 640 is where a 200-DIP sidebar would leave the conversation less than its 380-DIP minimum
    /// plus margins.
    /// </summary>
    public const double CompactWidth = 640;

    /// <summary>True when the window is too narrow for the sidebar beside the conversation.</summary>
    public static bool IsCompact(double windowWidth) => double.IsFinite(windowWidth) && windowWidth > 0 && windowWidth < CompactWidth;

    /// <summary>Clamps a stored or dragged column width into its range, refusing NaN and infinity.</summary>
    public static double ClampColumn(double value, double min, double max, double fallback) =>
        double.IsFinite(value) ? Math.Clamp(value, min, max) : Math.Clamp(fallback, min, max);
}
