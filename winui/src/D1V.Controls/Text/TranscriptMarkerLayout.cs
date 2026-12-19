namespace D1V.Controls.Text;

/// <summary>
/// The one-line layout of a transcript marker (the rules behind <c>TranscriptMarker</c>, kept apart
/// so they are tested): glyph, text, then the optional "Details" toggle of an error and the optional
/// action button ("Retry"). The line is one grid built with exactly these columns, so each element
/// is added to it once.
/// </summary>
public static class TranscriptMarkerLayout
{
    /// <summary>The grid's column widths for a marker with or without a details toggle and an action.</summary>
    public static string Columns(bool hasDetails, bool hasAction) => (hasDetails, hasAction) switch
    {
        (true, true) => "auto,*,auto,auto",
        (true, false) or (false, true) => "auto,*,auto",
        _ => "auto,*",
    };

    /// <summary>Which column each part goes into (glyph, text, details, action); -1 when the part is absent.</summary>
    public static (int Glyph, int Text, int Details, int Action) Slots(bool hasDetails, bool hasAction) =>
        (0, 1, hasDetails ? 2 : -1, hasAction ? (hasDetails ? 3 : 2) : -1);
}
