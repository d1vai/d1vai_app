using System.Text.Json;
using D1V.Core.Json;
using D1V.Core.Localization;

namespace D1V.Core.Workbench;

/// <summary>The panes of a session's side panel. Stored by their raw names ("changes", "sideChat").</summary>
public enum InspectorPane { Changes, Files, Terminal, Tasks, SideChat }

public static class InspectorPanes
{
    public static readonly ValueList<InspectorPane> All =
        [InspectorPane.Changes, InspectorPane.Files, InspectorPane.Terminal, InspectorPane.Tasks, InspectorPane.SideChat];

    /// <summary>The name a pane is stored under (the Swift raw value).</summary>
    public static string RawValue(this InspectorPane pane) => pane switch
    {
        InspectorPane.Changes => "changes",
        InspectorPane.Files => "files",
        InspectorPane.Terminal => "terminal",
        InspectorPane.Tasks => "tasks",
        _ => "sideChat",
    };

    /// <summary>The pane a stored name means; null for a name this version does not know.</summary>
    public static InspectorPane? FromRawValue(string raw) => raw switch
    {
        "changes" => InspectorPane.Changes,
        "files" => InspectorPane.Files,
        "terminal" => InspectorPane.Terminal,
        "tasks" => InspectorPane.Tasks,
        "sideChat" => InspectorPane.SideChat,
        _ => null,
    };

    /// <summary>The title of the pane's tab.</summary>
    public static string Title(this InspectorPane pane) => pane switch
    {
        InspectorPane.Changes => L.T("Changes"),
        InspectorPane.Files => L.T("Files"),
        InspectorPane.Terminal => L.T("Terminal"),
        InspectorPane.Tasks => L.T("Background Tasks"),
        _ => L.T("Side Chat"),
    };

    /// <summary>The tab's icon key (the Swift app's SF Symbol name); the WinUI layer maps it to a glyph.</summary>
    public static string Symbol(this InspectorPane pane) => pane switch
    {
        InspectorPane.Changes => "plusminus.circle",
        InspectorPane.Files => "folder",
        InspectorPane.Terminal => "apple.terminal",
        InspectorPane.Tasks => "list.bullet.rectangle",
        _ => "bubble.left.and.text.bubble.right",
    };

    /// <summary>"Close Files", the close button's label.</summary>
    public static string CloseTitle(this InspectorPane pane) => L.T("Close {0}", pane.Title());
}

/// <summary>A slash command (<c>/tasks</c>, <c>/btw</c> …) asked for a pane of a session's side panel.</summary>
public sealed record WorkbenchPaneRequest(string SessionId, InspectorPane Pane, int Nonce);

/// <summary>
/// The tabs of a session's side panel, like a browser's: which panes are open, in order, and which
/// one is shown. <c>Selected</c> is null only when no tab is open. Immutable: the changing methods
/// return the new tabs.
/// </summary>
public sealed record InspectorTabs
{
    public ValueList<InspectorPane> Tabs { get; }
    public InspectorPane? Selected { get; }

    public InspectorTabs(IEnumerable<InspectorPane> tabs, InspectorPane? selected)
    {
        // One tab per pane, in the order given.
        var unique = new List<InspectorPane>();
        foreach (var tab in tabs) if (!unique.Contains(tab)) unique.Add(tab);
        Tabs = unique;
        Selected = selected is { } s && unique.Contains(s) ? s : unique.Count > 0 ? unique[0] : null;
    }

    /// <summary>What a session starts with.</summary>
    public static readonly InspectorTabs Initial = new([InspectorPane.Changes, InspectorPane.Terminal], InspectorPane.Changes);

    private int IndexOf(InspectorPane pane)
    {
        for (var i = 0; i < Tabs.Count; i++) if (Tabs[i] == pane) return i;
        return -1;
    }

    /// <summary>Selects <paramref name="pane"/>'s tab, or adds it after the selected tab and selects it.</summary>
    public InspectorTabs Open(InspectorPane pane)
    {
        if (IndexOf(pane) >= 0) return new(Tabs, pane);
        var tabs = Tabs.ToList();
        var index = Selected is { } selected ? IndexOf(selected) + 1 : tabs.Count;
        tabs.Insert(index, pane);
        return new(tabs, pane);
    }

    /// <summary>Selects an open tab; does nothing for a pane that has none.</summary>
    public InspectorTabs Select(InspectorPane pane) => IndexOf(pane) >= 0 ? new(Tabs, pane) : this;

    /// <summary>Closes <paramref name="pane"/>'s tab. Closing the selected tab selects the one after it, or the one before when it was the last.</summary>
    public InspectorTabs Close(InspectorPane pane)
    {
        var index = IndexOf(pane);
        if (index < 0) return this;
        var tabs = Tabs.ToList();
        tabs.RemoveAt(index);
        var selected = Selected;
        if (selected == pane) selected = tabs.Count == 0 ? null : tabs[Math.Min(index, tabs.Count - 1)];
        return new(tabs, selected);
    }

    internal void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WritePropertyName("tabs");
        w.WriteStartArray();
        foreach (var tab in Tabs) w.WriteStringValue(tab.RawValue());
        w.WriteEndArray();
        if (Selected is { } selected) w.WriteString("selected", selected.RawValue());
        w.WriteEndObject();
    }

    /// <summary>Reads stored tabs. Panes this version does not know (written by a later one) are left out.</summary>
    internal static InspectorTabs Read(JsonElement e)
    {
        var tabs = e.Strings("tabs").Select(InspectorPanes.FromRawValue).OfType<InspectorPane>();
        var selected = e.OptStr("selected") is { } raw ? InspectorPanes.FromRawValue(raw) : null;
        return new(tabs, selected);
    }
}

/// <summary>
/// The side panel tabs of every session, kept in the settings so they survive relaunches. Safe to
/// call from any thread; <see cref="Changed"/> is raised on the caller's thread with the session id.
/// </summary>
public sealed class InspectorTabStore
{
    /// <summary>The settings key: a JSON list of sessions' tabs, the most recently changed last.</summary>
    public const string SettingsKey = "localWorkbench.inspectorTabs";
    /// <summary>Sessions remembered at most; the least recently changed are forgotten first.</summary>
    public const int Limit = 300;

    private readonly ISettingsStore _settings;
    private readonly object _gate = new();
    private readonly Dictionary<string, InspectorTabs> _sessions = new(StringComparer.Ordinal);
    /// <summary>Session ids, least recently changed first.</summary>
    private readonly List<string> _order = [];

    public event Action<string>? Changed;

    public InspectorTabStore(ISettingsStore settings)
    {
        _settings = settings;
        if (settings.Get(SettingsKey) is not { Length: > 0 } json) return;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return;
            var entries = new List<(string Id, InspectorTabs Tabs)>();
            foreach (var entry in doc.RootElement.EnumerateArray()) entries.Add((entry.Str("id"), InspectorTabs.Read(entry.Member("tabs"))));
            foreach (var (id, tabs) in entries)
            {
                if (_sessions.ContainsKey(id)) continue;
                _sessions[id] = tabs;
                _order.Add(id);
            }
        }
        catch (Exception e) when (e is JsonException or WireFormatException or InvalidOperationException)
        {
            _sessions.Clear();
            _order.Clear();
        }
    }

    public InspectorTabs TabsFor(string sessionId)
    {
        lock (_gate) return _sessions.GetValueOrDefault(sessionId) ?? InspectorTabs.Initial;
    }

    public void Open(InspectorPane pane, string sessionId) => Update(sessionId, t => t.Open(pane));
    public void Select(InspectorPane pane, string sessionId) => Update(sessionId, t => t.Select(pane));
    public void Close(InspectorPane pane, string sessionId) => Update(sessionId, t => t.Close(pane));

    /// <summary>Back to the tabs a new session starts with.</summary>
    public void Forget(string sessionId)
    {
        lock (_gate)
        {
            if (!_sessions.Remove(sessionId)) return;
            _order.Remove(sessionId);
            Save();
        }
        Changed?.Invoke(sessionId);
    }

    /// <summary>A slash command asked for a pane: open its tab.</summary>
    public void Apply(WorkbenchPaneRequest request) => Open(request.Pane, request.SessionId);

    private void Update(string sessionId, Func<InspectorTabs, InspectorTabs> change)
    {
        lock (_gate)
        {
            var known = _sessions.TryGetValue(sessionId, out var before);
            before ??= InspectorTabs.Initial;
            var after = change(before);
            if (after == before && known) return;
            _sessions[sessionId] = after;
            _order.Remove(sessionId);
            _order.Add(sessionId);
            if (_order.Count > Limit)
            {
                var drop = _order.Count - Limit;
                foreach (var id in _order.Take(drop)) _sessions.Remove(id);
                _order.RemoveRange(0, drop);
            }
            Save();
        }
        Changed?.Invoke(sessionId);
    }

    private void Save() => _settings.Set(SettingsKey, Wire.Write(w =>
    {
        w.WriteStartArray();
        foreach (var id in _order)
        {
            if (!_sessions.TryGetValue(id, out var tabs)) continue;
            w.WriteStartObject();
            w.WriteString("id", id);
            w.WritePropertyName("tabs");
            tabs.Write(w);
            w.WriteEndObject();
        }
        w.WriteEndArray();
    }));
}

/// <summary>
/// The widths of the side panel's tabs. Tabs are as wide as their titles while there is room; past
/// that the selected tab keeps its title if it can and the others share the rest, the widest giving
/// way first, down to their icon. Never wider than offered.
/// </summary>
public static class InspectorTabStripLayout
{
    /// <summary>Icon only.</summary>
    public const double MinimumWidth = 30;
    /// <summary>Icon and ×.</summary>
    public const double SelectedMinimumWidth = 46;

    /// <summary>
    /// The tabs' widths: their ideal widths when they fit in <paramref name="available"/>, else the
    /// selected tab's ideal (as far as the others' minimums allow), and the rest shared out,
    /// narrowest first, none below its minimum.
    /// </summary>
    public static double[] Widths(IReadOnlyList<double> ideals, int? selected, double available)
    {
        if (ideals.Sum() <= available) return ideals.ToArray();
        var minimums = ideals.Select((ideal, i) => Math.Min(ideal, i == selected ? SelectedMinimumWidth : MinimumWidth)).ToArray();
        var widths = (double[])minimums.Clone();
        var remaining = available;
        var others = Enumerable.Range(0, ideals.Count).ToList();
        if (selected is { } s && s >= 0 && s < ideals.Count)
        {
            others.Remove(s);
            var othersMinimum = others.Sum(i => minimums[i]);
            widths[s] = Math.Max(minimums[s], Math.Min(ideals[s], remaining - othersMinimum));
            remaining -= widths[s];
        }
        // Stable, as the Swift sort is in practice for distinct ideals.
        others = others.OrderBy(i => ideals[i]).ToList();
        for (var position = 0; position < others.Count; position++)
        {
            var index = others[position];
            var share = remaining / (others.Count - position);
            widths[index] = Math.Max(minimums[index], Math.Min(ideals[index], share));
            remaining -= widths[index];
        }
        return widths;
    }
}
