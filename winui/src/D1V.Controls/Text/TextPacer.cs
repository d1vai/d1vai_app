namespace D1V.Controls.Text;

/// <summary>
/// A line of text that stays long enough to be read: a newer one waits its turn, and those
/// replaced meanwhile are left out (PacedText in WorkbenchLiveLine.swift). No timers: the view
/// calls <see cref="Take"/> after the wait <see cref="Offer"/> returns.
/// </summary>
public sealed class TextPacer(TimeSpan hold)
{
    private string? _pending;
    private DateTimeOffset _shownAt = DateTimeOffset.MinValue;

    public string? Shown { get; private set; }

    /// <summary>Offers the newest text. Null when it is shown now (or already is); else how long until it may be.</summary>
    public TimeSpan? Offer(string text, DateTimeOffset now)
    {
        _pending = null;
        if (text == Shown) return null;
        var wait = Shown is null ? TimeSpan.Zero : hold - (now - _shownAt);
        if (wait <= TimeSpan.Zero) { Show(text, now); return null; }
        _pending = text;
        return wait;
    }

    /// <summary>Shows the text that waited; false when a later offer withdrew it.</summary>
    public bool Take(DateTimeOffset now)
    {
        if (_pending is not { } text) return false;
        _pending = null;
        Show(text, now);
        return true;
    }

    public void Reset()
    {
        _pending = null;
        Shown = null;
        _shownAt = DateTimeOffset.MinValue;
    }

    private void Show(string text, DateTimeOffset now)
    {
        Shown = text;
        _shownAt = now;
    }
}
