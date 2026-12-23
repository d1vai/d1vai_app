namespace D1V.Workbench.Conversation;

/// <summary>
/// Whether the transcript keeps the newest row in view (port of TranscriptFollow in
/// WorkbenchTranscriptScrolling.swift). Following while the reader is at the end; scrolling up
/// stops it, and it resumes when the reader comes back to the end, sends a message, queues one,
/// or asks for the latest row. Growth of the content alone never stops it.
/// </summary>
public sealed class TranscriptFollow
{
    /// <summary>Within this of the end (in view pixels) counts as at the end.</summary>
    public const double BottomTolerance = 40;

    /// <summary>Where the scroller is: offset from the top, the offset that shows the end, and the content height.</summary>
    public readonly record struct Position(double Offset, double MaxOffset, double ContentHeight)
    {
        public double DistanceFromBottom => MaxOffset - Offset;
    }

    private Position? _last;

    public bool IsFollowing { get; private set; } = true;

    /// <summary>
    /// Release only while <c>userIsScrolling</c> is set. Windows moves the offset on its own (a
    /// virtualized list swapping estimated heights for measured ones, a view put back on screen),
    /// so the view there reports wheel, scroll bar, key and touch input itself.
    /// </summary>
    public bool RequiresUserInput { get; set; }

    /// <summary>Raised when <see cref="IsFollowing"/> changes.</summary>
    public event Action? Changed;

    /// <summary>Takes a new scroll position. <paramref name="userIsScrolling"/> is true during a touch or pen gesture or its momentum.</summary>
    public void Update(Position position, bool userIsScrolling = false)
    {
        var old = _last;
        _last = position;
        // The reader moving up lets go at once, also within the tolerance: a touchpad moves a few
        // pixels at a time, and pulling each of them back would keep the reader at the end.
        var movedUp = old is { } last && position.Offset < last.Offset - 0.5;
        if (userIsScrolling && movedUp && position.DistanceFromBottom > 1) Set(false);
        else if (position.DistanceFromBottom <= BottomTolerance) Set(true);
        else if (userIsScrolling) Set(false);
        // A mouse wheel, touchpad or the scroll bar moved up while the content kept its height.
        else if (!RequiresUserInput && old is { } previous && position.Offset < previous.Offset - 0.5 && Math.Abs(position.ContentHeight - previous.ContentHeight) < 0.5) Set(false);
    }

    /// <summary>Follows again: the reader sent a message or asked for the latest row.</summary>
    public void Resume() => Set(true);

    /// <summary>Forgets the last position (another session is shown).</summary>
    public void Reset()
    {
        _last = null;
        Set(true);
    }

    private void Set(bool value)
    {
        if (IsFollowing == value) return;
        IsFollowing = value;
        Changed?.Invoke();
    }
}
