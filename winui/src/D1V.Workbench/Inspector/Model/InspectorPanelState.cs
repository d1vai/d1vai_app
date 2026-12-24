using D1V.Core.Workbench;

namespace D1V.Workbench.Inspector;

/// <summary>How a session's side panel shows (InspectorTabs.Mode on the Mac).</summary>
public enum InspectorMode { Hidden, Split, Expanded }

/// <summary>
/// Each session's side panel mode. A session that never opened its panel has it closed; only the
/// sessions with an open panel are stored, the least recently changed forgotten first.
/// </summary>
internal sealed class InspectorModeStore
{
    internal const string Key = "localWorkbench.inspectorModes";
    internal const int Limit = 300;

    private readonly ISettingsStore _settings;
    // Oldest change first.
    private readonly List<(string Id, InspectorMode Mode)> _open = [];

    public InspectorModeStore(ISettingsStore settings)
    {
        _settings = settings;
        foreach (var line in (settings.Get(Key) ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = line.Split('\t');
            if (parts.Length == 2 && Enum.TryParse<InspectorMode>(parts[1], out var mode) && mode != InspectorMode.Hidden)
                _open.Add((parts[0], mode));
        }
    }

    public InspectorMode ModeFor(string sessionId)
    {
        foreach (var (id, mode) in _open)
            if (id == sessionId) return mode;
        return InspectorMode.Hidden;
    }

    /// <summary>True when the mode changed.</summary>
    public bool SetMode(InspectorMode mode, string sessionId)
    {
        if (ModeFor(sessionId) == mode) return false;
        _open.RemoveAll(entry => entry.Id == sessionId);
        if (mode != InspectorMode.Hidden) _open.Add((sessionId, mode));
        if (_open.Count > Limit) _open.RemoveRange(0, _open.Count - Limit);
        _settings.Set(Key, _open.Count == 0 ? null : string.Join('\n', _open.Select(e => $"{e.Id}\t{e.Mode}")));
        return true;
    }
}

/// <summary>The side panel's widths (DIPs): the conversation keeps a comfortable reading width beside it.</summary>
public static class InspectorSizing
{
    public const double MinWidth = 320;
    public const double MaxWidth = 720;
    /// <summary>The narrowest the conversation gets beside the panel; with less room the panel opens over it.</summary>
    public const double MinReadingWidth = 440;
    /// <summary>The stored width nobody has dragged: the panel then follows the window.</summary>
    public const double AutomaticWidth = 540;

    /// <summary>The width the panel would like in <paramref name="available"/> DIPs (the window without its sidebar).</summary>
    public static double Ideal(double available, double requested)
    {
        if (!double.IsFinite(requested) || requested <= 0 || requested == AutomaticWidth)
            return double.IsFinite(available) && available > 0 ? Math.Clamp(Math.Round(available * 0.45), 360, 560) : AutomaticWidth;
        return Math.Clamp(requested, MinWidth, MaxWidth);
    }

    /// <summary>The panel's width beside the conversation, and whether it has room there. An unmeasured window decides later.</summary>
    public static (double Width, bool Fits) Beside(double available, double requested)
    {
        if (!double.IsFinite(available) || available <= 0) return (Ideal(available, requested), true);
        var room = available - MinReadingWidth;
        return room >= MinWidth ? (Math.Min(Ideal(available, requested), room), true) : (0, false);
    }

    /// <summary>The panel's width over the conversation in a narrow window: a strip of the conversation stays in sight.</summary>
    public static double Over(double clientWidth, double requested) =>
        double.IsFinite(clientWidth) && clientWidth > 0 ? Math.Max(0, Math.Min(Ideal(clientWidth, requested), clientWidth - 40)) : 0;
}
