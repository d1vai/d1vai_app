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

    /// <summary>
    /// A window's frame (physical pixels) for a size given in DIPs: <paramref name="width"/> x
    /// <paramref name="height"/> scaled by <paramref name="scale"/>, never smaller than the minimum
    /// (also scaled) and never larger than the monitor's work area (the screen without the taskbar)
    /// less a margin, centred in that work area. On a work area smaller than the minimum the work
    /// area wins: the window must not run off the screen.
    /// </summary>
    public static PixelRect FitToWorkArea(double width, double height, double minWidth, double minHeight, double scale, PixelRect workArea, double marginDips = 24)
    {
        var s = SafeScale(scale);
        double Px(double dips) => SafeLength(dips) * s;
        double Fit(double wanted, double min, int available)
        {
            var room = Math.Max(1, available - 2 * Px(marginDips));
            if (available <= 0) return Math.Max(1, Px(wanted));
            return Math.Max(1, Math.Min(Math.Max(Px(wanted), Math.Min(Px(min), room)), room));
        }
        var w = (int)Math.Round(Fit(width, minWidth, workArea.Width));
        var h = (int)Math.Round(Fit(height, minHeight, workArea.Height));
        var x = workArea.X + Math.Max(0, (workArea.Width - w) / 2);
        var y = workArea.Y + Math.Max(0, (workArea.Height - h) / 2);
        return new PixelRect(x, y, w, h);
    }

    /// <summary>The smallest size (physical pixels) a window may be dragged to: the DIP minimum scaled, capped by the work area.</summary>
    public static (int Width, int Height) MinimumSize(double minWidth, double minHeight, double scale, PixelRect workArea)
    {
        var s = SafeScale(scale);
        var w = (int)Math.Round(SafeLength(minWidth) * s);
        var h = (int)Math.Round(SafeLength(minHeight) * s);
        if (workArea.Width > 0) w = Math.Min(w, workArea.Width);
        if (workArea.Height > 0) h = Math.Min(h, workArea.Height);
        return (Math.Max(1, w), Math.Max(1, h));
    }

    /// <summary>Clamps a stored or dragged column width into its range, refusing NaN and infinity.</summary>
    public static double ClampColumn(double value, double min, double max, double fallback) =>
        double.IsFinite(value) ? Math.Clamp(value, min, max) : Math.Clamp(fallback, min, max);
}

/// <summary>The columns of a shell window (DIPs) and whether the side panel has room beside the conversation.</summary>
public readonly record struct ShellColumns(bool Compact, double Sidebar, double Panel, bool PanelFits);

/// <summary>An item of the title bar that may be hidden (or shrunk) when the window is too narrow.</summary>
/// <param name="Key">Identifies the item in the result.</param>
/// <param name="Width">The width it wants, spacing included (DIPs).</param>
/// <param name="Priority">Higher stays longer; the lowest is hidden first (ties: the later item first).</param>
/// <param name="MinWidth">The width it can shrink to before it has to be hidden (its Width when it cannot shrink).</param>
public readonly record struct TitleBarItem(string Key, double Width, int Priority, double MinWidth);

/// <summary>What fits in the title bar: the items to hide and the width given to each shown item.</summary>
public sealed record TitleBarFit(IReadOnlySet<string> Hidden, IReadOnlyDictionary<string, double> Widths);

/// <summary>What a title bar update request should do (see <see cref="TitleBarUpdateGate"/>).</summary>
public enum TitleBarUpdate
{
    /// <summary>The window cannot be measured (minimised, no size): nothing now, but the next measurable request updates.</summary>
    Skip,
    /// <summary>Update the regions now.</summary>
    Update,
    /// <summary>Update now, and again shortly: the previous request was skipped, and the system may report the caption insets late after a restore.</summary>
    UpdateAndRecheck,
}

/// <summary>
/// Makes sure a title bar update skipped while the window was minimised (or had no size) is never
/// lost: the first request in a measurable state afterwards always updates and asks for a recheck.
/// </summary>
public sealed class TitleBarUpdateGate
{
    private bool _skipped = true;

    /// <summary>True while an update is owed (nothing measured yet, or the last request was skipped).</summary>
    public bool IsPending => _skipped;

    public TitleBarUpdate Request(bool canMeasure)
    {
        if (!canMeasure)
        {
            _skipped = true;
            return TitleBarUpdate.Skip;
        }
        var recovered = _skipped;
        _skipped = false;
        return recovered ? TitleBarUpdate.UpdateAndRecheck : TitleBarUpdate.Update;
    }

    /// <summary>An update failed or was undone: the next measurable request updates (and rechecks) again.</summary>
    public void Invalidate() => _skipped = true;
}

public static class WindowLayout
{
    /// <summary>The narrowest the conversation column gets beside the sidebar and the side panel (DIPs).</summary>
    public const double MinContentWidth = 380;

    /// <summary>
    /// Decides the shell's columns from the window's client width (DIPs), never from the root grid's
    /// width (the columns themselves would hold that open). Order of giving way as the window narrows:
    /// the sidebar shrinks towards its minimum, the side panel is hidden when it no longer fits beside
    /// a conversation of <see cref="MinContentWidth"/>, and below <see cref="WindowGeometry.CompactWidth"/>
    /// the sidebar becomes an overlay. The sidebar and panel never add up to more than the window
    /// minus <see cref="MinContentWidth"/>, so the root grid is never wider than the window.
    /// </summary>
    /// <param name="clientWidth">The window's client width in DIPs (XamlRoot.Size).</param>
    /// <param name="hasSidebar">The window has a sidebar (the main window).</param>
    /// <param name="sidebarWanted">The user wants the sidebar shown (Settings).</param>
    /// <param name="sidebarWidth">The sidebar's chosen width, already clamped to its range.</param>
    /// <param name="minSidebar">The sidebar's minimum width.</param>
    /// <param name="panelWanted">The side panel would show (a session page and the user wants it).</param>
    /// <param name="panelWidth">The panel's chosen width, already clamped to its range.</param>
    /// <param name="minPanel">The panel's minimum width.</param>
    public static ShellColumns DecideColumns(double clientWidth, bool hasSidebar, bool sidebarWanted, double sidebarWidth, double minSidebar,
        bool panelWanted, double panelWidth, double minPanel)
    {
        sidebarWidth = WindowGeometry.SafeLength(sidebarWidth);
        panelWidth = WindowGeometry.SafeLength(panelWidth);
        // Not measured yet (a window being created): the chosen widths, decided again once it has a size.
        if (!double.IsFinite(clientWidth) || clientWidth <= 0)
            return new ShellColumns(false, hasSidebar && sidebarWanted ? sidebarWidth : 0, panelWanted ? panelWidth : 0, true);
        var compact = hasSidebar && WindowGeometry.IsCompact(clientWidth);
        var sidebar = hasSidebar && !compact && sidebarWanted
            ? Math.Min(sidebarWidth, Math.Max(minSidebar, clientWidth - MinContentWidth)) : 0;
        var room = clientWidth - sidebar - MinContentWidth;
        var fits = room >= minPanel;
        var panel = panelWanted && fits ? Math.Min(panelWidth, room) : 0;
        return new ShellColumns(compact, WindowGeometry.SafeLength(sidebar), WindowGeometry.SafeLength(panel), fits);
    }

    /// <summary>
    /// Fits the title bar's optional items into <paramref name="available"/> DIPs (the width between
    /// the always-shown start and the caption buttons' inset). Items are hidden lowest priority first,
    /// as few as possible; shrinkable items then give up width (lowest priority first) until the rest
    /// fits. The result never exceeds <paramref name="available"/> unless every item is hidden.
    /// </summary>
    public static TitleBarFit FitTitleBar(double available, IReadOnlyList<TitleBarItem> items)
    {
        available = double.IsFinite(available) ? Math.Max(0, available) : 0;
        // Indices in the order they give way: lowest priority first, later items before earlier ones.
        var order = Enumerable.Range(0, items.Count)
            .OrderBy(i => items[i].Priority).ThenByDescending(i => i).ToList();
        static double W(double v) => double.IsFinite(v) ? Math.Max(0, v) : 0;
        for (var drop = 0; drop <= items.Count; drop++)
        {
            var hidden = new HashSet<string>(order.Take(drop).Select(i => items[i].Key));
            var shown = order.Skip(drop).ToList();
            var min = shown.Sum(i => Math.Min(W(items[i].MinWidth), W(items[i].Width)));
            if (min > available && drop < items.Count) continue;
            var widths = shown.ToDictionary(i => items[i].Key, i => W(items[i].Width));
            var excess = widths.Values.Sum() - available;
            foreach (var i in shown)
            {
                if (excess <= 0) break;
                var key = items[i].Key;
                var give = Math.Min(excess, widths[key] - Math.Min(W(items[i].MinWidth), widths[key]));
                widths[key] -= give;
                excess -= give;
            }
            return new TitleBarFit(hidden, widths);
        }
        return new TitleBarFit(new HashSet<string>(items.Select(i => i.Key)), new Dictionary<string, double>());
    }
}
