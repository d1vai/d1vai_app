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
    public const double SidePadding = 24;

    /// <summary>
    /// A row's space above and below beyond the list's even spacing, so the gaps the reader sees
    /// are even: rows of one run sit closer (<paramref name="tight"/>), a quiet one-line button has
    /// its own padding (<paramref name="quietLine"/>), the line of actions under an answer is empty
    /// until pointed at and hugs its answer (<paramref name="actionsOnly"/>), and the one under a
    /// user message takes less room below (<paramref name="userMessage"/>).
    /// </summary>
    public static (double Top, double Bottom) RowOverlap(bool tight, bool quietLine, bool actionsOnly, bool userMessage)
    {
        var top = tight ? -8.0 : actionsOnly ? -12 : quietLine ? -4 : 0;
        var bottom = userMessage ? -10.0 : quietLine ? -4 : 0;
        return (top, bottom);
    }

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

    /// <summary>
    /// The row the reader is looking at and where it is: kept in place when the layout changes.
    /// <see cref="Height"/> is the row's height then; <see cref="Inner"/> the block inside the row
    /// (a paragraph of a long answer) at the viewport's top edge, when one was found.
    /// </summary>
    public readonly record struct Anchor(string Key, double Top, double ViewportWidth)
    {
        public double Height { get; init; }
        public InnerAnchor? Inner { get; init; }
    }

    /// <summary>
    /// A block inside the anchor row: its path from the row (child indexes, "0/2/5") and its top from
    /// the viewport's top edge. A tall row reflows on resize, so keeping only the row's top in place
    /// let the paragraph being read drift by the height its earlier paragraphs gained or lost.
    /// </summary>
    public readonly record struct InnerAnchor(string Path, double Top);

    /// <summary>A block inside a row as the viewport sees it: its child-index path and its extent.</summary>
    public readonly record struct VisibleBlock(string Path, double Top, double Height)
    {
        public double Bottom => Top + Height;
    }

    /// <summary>
    /// The block to anchor on among a row's blocks at one level: the one the viewport's top edge
    /// crosses, else the first that starts below it. Null when none reaches into the viewport.
    /// </summary>
    public static VisibleBlock? PickBlock(IEnumerable<VisibleBlock> blocks, double viewportHeight)
    {
        VisibleBlock? below = null;
        foreach (var block in blocks)
        {
            if (block.Height <= 0.5 || block.Bottom <= 0.5 || block.Top >= viewportHeight) continue;
            if (block.Top <= 0) return block;
            if (below is null || block.Top < below.Value.Top) below = block;
        }
        return below;
    }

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
        return best is { } b ? new Anchor(b.Key, b.Top, viewportWidth) { Height = b.Height } : null;
    }

    /// <summary>The offset that puts the anchor back where it was, given where it is now; null when it did not move.</summary>
    public static double? Restore(Anchor anchor, double anchorTopNow, double offsetNow, double scrollableHeight) =>
        Restore(anchor, anchorTopNow, 0, null, offsetNow, scrollableHeight);

    /// <summary>
    /// The offset that puts back what the reader was reading: the inner block at the same distance
    /// from the viewport's top when it is still there (<paramref name="innerTopNow"/>); else the same
    /// point of the row, as a fraction of its height (<paramref name="rowHeightNow"/>), at the top edge;
    /// else the row's top where it was. Null when nothing moved.
    /// </summary>
    public static double? Restore(Anchor anchor, double rowTopNow, double rowHeightNow, double? innerTopNow, double offsetNow, double scrollableHeight)
    {
        double delta;
        if (anchor.Inner is { } inner && innerTopNow is { } innerTop)
        {
            delta = innerTop - inner.Top;
        }
        else if (anchor.Top < 0 && anchor.Height > 0 && rowHeightNow > 0)
        {
            // The point of the row at the top edge: the same share of its (new) height.
            var fraction = Math.Clamp(-anchor.Top / anchor.Height, 0, 1);
            delta = rowTopNow + fraction * rowHeightNow;
        }
        else
        {
            delta = rowTopNow - anchor.Top;
        }
        if (Math.Abs(delta) < 0.5) return null;
        return Math.Clamp(offsetNow + delta, 0, Math.Max(0, scrollableHeight));
    }

    /// <summary>True when the view is not at the end yet (the list measured rows and the end moved).</summary>
    public static bool NeedsAnotherPass(double offset, double scrollableHeight) => scrollableHeight - offset > 1;
}
