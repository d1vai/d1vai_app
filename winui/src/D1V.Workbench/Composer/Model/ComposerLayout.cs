using D1V.Workbench.Conversation;

namespace D1V.Workbench.Composer;

/// <summary>Where the session composer's field starts and ends, so it lines up with the transcript's text.</summary>
public static class ComposerLayout
{
    /// <summary>The transcript's column: its text (<paramref name="textWidth"/>) and the padding beside it.</summary>
    /// <param name="width">The composer's own width.</param>
    /// <param name="hostMargin">What the composer's host already insets it by on each side.</param>
    /// <param name="hostMaxWidth">The host's widest; infinity when it has none.</param>
    public static (double Left, double Right) Padding(double width, double hostMargin, double hostMaxWidth, double textWidth)
    {
        // At the host's maximum the pane is wider still: just centre the text's width.
        if (width >= hostMaxWidth - 0.5)
        {
            var inset = Math.Max(Math.Max(0, TranscriptLayout.SidePadding - hostMargin), (width - textWidth) / 2);
            return (inset, inset);
        }
        // Else the host fills the pane but for its margins.
        var pane = width + 2 * hostMargin;
        var (column, right) = TranscriptLayout.Column(pane, textWidth + 2 * TranscriptLayout.SidePadding);
        var side = (pane - column) / 2 - hostMargin;
        return (Math.Max(0, side + TranscriptLayout.SidePadding), Math.Max(0, side + right));
    }
}
