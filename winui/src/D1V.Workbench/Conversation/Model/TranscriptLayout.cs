namespace D1V.Workbench.Conversation;

/// <summary>
/// The geometry decisions of the transcript's scroller, kept free of WinUI so they can be tested:
/// how wide the reading column is in a given viewport, which row anchors the view across a resize,
/// and whether "scroll to the end" has to try again after the list measured more rows.
/// </summary>
public static class TranscriptLayout
{
    /// <summary>Room kept at the right edge for the scroll bar when the column reaches the edge (the bar overlays content).</summary>
    public const double ScrollBarGutter = 16;

    /// <summary>Padding inside the column on each side.</summary>
    public const double SidePadding = 28;

    /// <summary>How many times "scroll to the end" checks again after the list measured rows it had only estimated.</summary>
    public const int SettlePasses = 8;

    /// <summary>
    /// The column's width and its right padding in a viewport <paramref name="viewportWidth"/> wide.
    /// The column never gets wider than the viewport (a row measured wider than the space it is given
    /// is arranged past its slot: right-aligned bubbles then run off to the left, under the sidebar),
    /// and when it reaches the right edge its text keeps clear of the scroll bar.
    /// </summary>
    public static (double Width, double RightPadding) Column(double viewportWidth, double maxWidth)
    {
        var available = Math.Max(0, viewportWidth);
        var width = Math.Min(maxWidth, available);
        var margin = (available - width) / 2;
        var right = SidePadding + Math.Max(0, ScrollBarGutter - margin);
        // A very narrow window still leaves the text some room.
        if (width - SidePadding - right < 120) right = Math.Max(8, Math.Min(right, width - SidePadding - 120));
        return (width, right);
    }

    /// <summary>A realized row as the viewport sees it: <paramref name="Top"/> from the viewport's top edge.</summary>
    public readonly record struct VisibleRow(string Key, double Top, double Height)
    {
        public double Bottom => Top + Height;
    }

    /// <summary>The row the reader is looking at and where it is: kept in place when the layout changes.</summary>
    public readonly record struct Anchor(string Key, double Top, double ViewportWidth);

    /// <summary>
    /// The anchor among the realized rows: the first one that reaches into the viewport (its bottom
    /// below the top edge), so the line the reader was reading stays where it was.
    /// </summary>
    public static Anchor? Pick(IEnumerable<VisibleRow> rows, double viewportHeight, double viewportWidth)
    {
        VisibleRow? best = null;
        foreach (var row in rows)
        {
            if (row.Bottom <= 0.5 || row.Top >= viewportHeight) continue;
            if (best is null || row.Top < best.Value.Top) best = row;
        }
        return best is { } b ? new Anchor(b.Key, b.Top, viewportWidth) : null;
    }

    /// <summary>The offset that puts the anchor back where it was, given where it is now; null when it did not move.</summary>
    public static double? Restore(Anchor anchor, double anchorTopNow, double offsetNow, double scrollableHeight)
    {
        var delta = anchorTopNow - anchor.Top;
        if (Math.Abs(delta) < 0.5) return null;
        return Math.Clamp(offsetNow + delta, 0, Math.Max(0, scrollableHeight));
    }

    /// <summary>True when the view is not at the end yet (the list measured rows and the end moved).</summary>
    public static bool NeedsAnotherPass(double offset, double scrollableHeight) => scrollableHeight - offset > 1;
}
