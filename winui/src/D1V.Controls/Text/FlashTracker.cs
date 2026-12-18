namespace D1V.Controls.Text;

/// <summary>
/// The bookkeeping of a short "done" flash on a button (Copy shows a check for a moment): the
/// glyph to restore is the one from before the first flash, however often the button is clicked
/// while it shows the check, and only the latest flash restores it.
/// </summary>
public sealed class FlashTracker
{
    private readonly Dictionary<string, (string Original, int Generation)> _active = new(StringComparer.Ordinal);

    /// <summary>Starts (or extends) a flash of <paramref name="id"/>; <paramref name="current"/> is the glyph shown now.</summary>
    public int Begin(string id, string current)
    {
        var generation = _active.TryGetValue(id, out var active) ? active.Generation + 1 : 1;
        var original = active.Original ?? current;
        _active[id] = (original, generation);
        return generation;
    }

    /// <summary>The glyph to put back when <paramref name="generation"/> is still the latest flash of <paramref name="id"/>; null otherwise.</summary>
    public string? End(string id, int generation)
    {
        if (!_active.TryGetValue(id, out var active) || active.Generation != generation) return null;
        _active.Remove(id);
        return active.Original;
    }

    /// <summary>The buttons were rebuilt (a recycled row): nothing is flashing any more.</summary>
    public void Reset() => _active.Clear();

    public bool IsFlashing(string id) => _active.ContainsKey(id);
}
