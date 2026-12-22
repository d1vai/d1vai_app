using System.Globalization;
using System.Text;
using System.Text.Json;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Workbench;

/// <summary>One project folder in the main sidebar, with its sessions.</summary>
/// <param name="Folder">Full path of the folder (ProjectRoot ?? Cwd); also the identity and the tooltip.</param>
/// <param name="Title">The folder's last path component.</param>
/// <param name="Nodes">Top-level sessions, most recently updated first; each carries its child sessions.</param>
/// <param name="LastActivity">Latest UpdatedAt of any session in the group, nested ones included.</param>
public sealed record SessionSidebarGroup(string Folder, string Title, ValueList<SessionSidebarNode> Nodes, long LastActivity)
{
    public string Id => Folder;
}

/// <summary>A session row and the sessions it started (ParentId), nested below it.</summary>
public sealed record SessionSidebarNode(LocalSessionInfo Session, ValueList<SessionSidebarNode> Children)
{
    public string Id => Session.Id;
}

/// <summary>Grouping, ordering, nesting and search of the sessions in the main sidebar. Pure, so it is tested without views.</summary>
public static class SessionSidebarModel
{
    /// <summary>Emoji shown when a session has none yet.</summary>
    public const string FallbackEmoji = "💬";

    public static string Emoji(LocalSessionInfo session) => session.Emoji?.Trim() is { Length: > 0 } emoji ? emoji : FallbackEmoji;

    /// <summary>
    /// True for a text element (one user-perceived character) that shows as an emoji: not a digit or
    /// <c>#</c>, which are emoji components but plain text on their own.
    /// </summary>
    public static bool IsEmoji(string character)
    {
        if (string.IsNullOrEmpty(character)) return false;
        var first = Rune.GetRuneAt(character, 0);
        if (EmojiData.IsEmojiPresentation(first.Value)) return true;
        // Text-default emoji count when they ask for emoji presentation or are combined (keycaps, ZWJ).
        return EmojiData.IsEmoji(first.Value) && character.Length > first.Utf16SequenceLength;
    }

    /// <summary>The group key of a path: without a trailing separator, so <c>/a/b/</c> and <c>/a/b</c> are one folder.</summary>
    public static string NormalizedFolder(string path)
    {
        var trimmed = WorkbenchPaths.TrimTrailingSeparators(path);
        return trimmed.Length == 0 ? "/" : trimmed;
    }

    /// <summary>The title of a folder group: its last path component.</summary>
    public static string FolderTitle(string folder) => WorkbenchPaths.LastComponent(folder);

    private static readonly CompareInfo Compare = CultureInfo.InvariantCulture.CompareInfo;
    private const CompareOptions SearchOptions = CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth;

    /// <summary>
    /// True when <paramref name="query"/> (trimmed, case- and diacritic-insensitive) is part of the
    /// session's title, folder or branch. An empty query matches everything.
    /// </summary>
    public static bool Matches(LocalSessionInfo session, string query)
    {
        query = query.Trim();
        if (query.Length == 0) return true;
        return Compare.IndexOf(session.Title, query, SearchOptions) >= 0
            || Compare.IndexOf(session.Folder, query, SearchOptions) >= 0
            || Compare.IndexOf(session.Cwd, query, SearchOptions) >= 0
            || Compare.IndexOf(session.Branch ?? "", query, SearchOptions) >= 0;
    }

    /// <summary>
    /// Groups <paramref name="sessions"/> by folder. Groups are ordered by their latest activity; inside a
    /// group, sessions by UpdatedAt, newest first. A session whose parent is in the list is nested
    /// under it (in the parent's group); one whose parent is missing stands on its own. With a
    /// query, only matching sessions are kept, plus the sessions they are nested under.
    /// </summary>
    public static ValueList<SessionSidebarGroup> Groups(IEnumerable<LocalSessionInfo> sessions, string query = "")
    {
        var byId = new Dictionary<string, LocalSessionInfo>(StringComparer.Ordinal);
        foreach (var session in sessions) byId[session.Id] = session;
        var kept = KeptIds(byId, query);
        var all = byId.Values.Where(s => kept.Contains(s.Id)).OrderBy(s => s.Id, StringComparer.Ordinal).ToList();

        var children = new Dictionary<string, List<LocalSessionInfo>>(StringComparer.Ordinal);
        var roots = new List<LocalSessionInfo>();
        foreach (var session in all)
        {
            if (session.ParentId is { } parent && parent != session.Id && kept.Contains(parent))
            {
                if (!children.TryGetValue(parent, out var list)) children[parent] = list = [];
                list.Add(session);
            }
            else roots.Add(session);
        }
        // Sessions in a parent cycle are reachable from no root: show them on their own.
        var reached = new HashSet<string>(StringComparer.Ordinal);
        void Visit(string id)
        {
            var stack = new Stack<string>();
            stack.Push(id);
            while (stack.Count > 0)
            {
                var current = stack.Pop();
                if (!reached.Add(current)) continue;
                if (children.TryGetValue(current, out var kids)) foreach (var kid in kids) stack.Push(kid.Id);
            }
        }
        foreach (var root in roots) Visit(root.Id);
        foreach (var session in all)
        {
            if (reached.Contains(session.Id)) continue;
            if (session.ParentId is { } parent && children.TryGetValue(parent, out var siblings)) siblings.RemoveAll(s => s.Id == session.Id);
            roots.Add(session);
            Visit(session.Id);
        }

        var seen = new HashSet<string>(StringComparer.Ordinal);
        SessionSidebarNode Node(LocalSessionInfo session)
        {
            seen.Add(session.Id);
            var kids = NewestFirst(children.GetValueOrDefault(session.Id) ?? []).Where(k => !seen.Contains(k.Id)).ToList();
            return new SessionSidebarNode(session, kids.Select(Node).ToValueList());
        }

        // Folder spellings of one Windows folder (case, separators) make one group, named as first seen.
        var byFolder = new Dictionary<string, List<LocalSessionInfo>>(WorkbenchPaths.FolderComparer);
        foreach (var root in roots)
        {
            var folder = NormalizedFolder(root.Folder);
            if (!byFolder.TryGetValue(folder, out var members)) byFolder[folder] = members = [];
            members.Add(root);
        }
        var groups = byFolder.Select(pair =>
        {
            var nodes = NewestFirst(pair.Value).Select(Node).ToValueList();
            return new SessionSidebarGroup(pair.Key, FolderTitle(pair.Key), nodes, Latest(nodes));
        }).ToList();
        groups.Sort((a, b) => a.LastActivity != b.LastActivity ? b.LastActivity.CompareTo(a.LastActivity) : string.CompareOrdinal(a.Folder, b.Folder));
        return groups;
    }

    /// <summary>Ids that survive the search: matches and the sessions above them.</summary>
    private static HashSet<string> KeptIds(Dictionary<string, LocalSessionInfo> byId, string query)
    {
        var kept = new HashSet<string>(StringComparer.Ordinal);
        var trimmed = query.Trim();
        foreach (var session in byId.Values)
        {
            if (!Matches(session, trimmed)) continue;
            var current = session;
            while (current is not null && kept.Add(current.Id))
                current = current.ParentId is { } parent ? byId.GetValueOrDefault(parent) : null;
        }
        return kept;
    }

    private static List<LocalSessionInfo> NewestFirst(List<LocalSessionInfo> sessions)
    {
        var sorted = new List<LocalSessionInfo>(sessions);
        sorted.Sort((a, b) => a.UpdatedAt != b.UpdatedAt ? b.UpdatedAt.CompareTo(a.UpdatedAt) : string.CompareOrdinal(a.Id, b.Id));
        return sorted;
    }

    private static long Latest(IEnumerable<SessionSidebarNode> nodes)
    {
        var latest = long.MinValue;
        foreach (var node in nodes) latest = Math.Max(latest, Math.Max(node.Session.UpdatedAt, Latest(node.Children)));
        return latest;
    }

    /// <summary>
    /// Sessions in the order they appear on screen, skipping collapsed groups and the children of
    /// collapsed sessions. <paramref name="expandAll"/> (while searching) ignores collapse state.
    /// </summary>
    public static ValueList<string> VisibleOrder(IEnumerable<SessionSidebarGroup> groups, SidebarCollapseState collapse, bool expandAll = false)
    {
        var order = new List<string>();
        void Walk(IEnumerable<SessionSidebarNode> nodes)
        {
            foreach (var node in nodes)
            {
                order.Add(node.Id);
                if (!node.Children.IsEmpty && (expandAll || collapse.IsExpandedSession(node.Id))) Walk(node.Children);
            }
        }
        foreach (var group in groups)
            if (expandAll || collapse.IsExpandedFolder(group.Folder)) Walk(group.Nodes);
        return order;
    }

    /// <summary>
    /// The session to show after <paramref name="id"/> closes: the next one down the list, across projects.
    /// A session on screen is preferred to one in a collapsed project or parent; only when nothing is left
    /// below does it go up. <paramref name="groups"/> still contains the session.
    /// </summary>
    /// <param name="isGone">Marks sessions that are not to be picked.</param>
    public static string? AfterClosing(string id, IReadOnlyList<SessionSidebarGroup> groups, SidebarCollapseState collapse,
        bool expandAll = false, Func<string, bool>? isGone = null)
    {
        var all = groups.SelectMany(group => AllIds(group)).ToList();
        var visible = VisibleOrder(groups, collapse, expandAll).ToHashSet(StringComparer.Ordinal);
        var index = all.IndexOf(id);
        bool Stays(string candidate) => isGone is null || !isGone(candidate);
        var below = all.Skip(index + 1).Where(Stays).ToList();
        var above = Enumerable.Reverse(all.Take(Math.Max(0, index))).Where(Stays).ToList();
        return below.FirstOrDefault(visible.Contains) ?? below.FirstOrDefault()
            ?? above.FirstOrDefault(visible.Contains) ?? above.FirstOrDefault();
    }

    /// <summary>The session ids of a group and everything nested in it.</summary>
    public static ValueList<string> AllIds(SessionSidebarGroup group)
    {
        var ids = new List<string>();
        void Collect(IEnumerable<SessionSidebarNode> nodes)
        {
            foreach (var node in nodes)
            {
                ids.Add(node.Id);
                Collect(node.Children);
            }
        }
        Collect(group.Nodes);
        return ids;
    }
}

/// <summary>Keyboard targets in the sidebar's visible session order.</summary>
public static class SessionSidebarNavigation
{
    /// <summary>The session after <paramref name="current"/>; the first one when nothing in the list is selected. Stays on the last session at the end.</summary>
    public static string? Next(string? current, IReadOnlyList<string> order)
    {
        var index = current is null ? -1 : IndexOf(order, current);
        if (index < 0) return order.Count > 0 ? order[0] : null;
        return order[Math.Min(index + 1, order.Count - 1)];
    }

    /// <summary>The session before <paramref name="current"/>; the last one when nothing in the list is selected. Stays on the first session at the start.</summary>
    public static string? Previous(string? current, IReadOnlyList<string> order)
    {
        var index = current is null ? -1 : IndexOf(order, current);
        if (index < 0) return order.Count > 0 ? order[^1] : null;
        return order[Math.Max(index - 1, 0)];
    }

    /// <summary>The <paramref name="number"/>th visible session, counting from 1 (Ctrl+1…Ctrl+9).</summary>
    public static string? Nth(int number, IReadOnlyList<string> order) => number >= 1 && number <= order.Count ? order[number - 1] : null;

    private static int IndexOf(IReadOnlyList<string> order, string id)
    {
        for (var i = 0; i < order.Count; i++) if (order[i] == id) return i;
        return -1;
    }
}

/// <summary>
/// Which sidebar groups are collapsed and which parent sessions are expanded, persisted as one
/// string in the settings. Folder groups start expanded; child sessions start hidden. Immutable:
/// the changing methods return the new state.
/// </summary>
public sealed record SidebarCollapseState
{
    public const string StorageKey = "workbench.sidebar.collapse";

    public IReadOnlySet<string> CollapsedFolders { get; }
    public IReadOnlySet<string> ExpandedSessions { get; }

    public SidebarCollapseState(IEnumerable<string>? collapsedFolders = null, IEnumerable<string>? expandedSessions = null)
    {
        CollapsedFolders = new HashSet<string>(collapsedFolders ?? [], WorkbenchPaths.FolderComparer);
        ExpandedSessions = new HashSet<string>(expandedSessions ?? [], StringComparer.Ordinal);
    }

    /// <summary>Reads a stored string; anything unreadable is the default state.</summary>
    public static SidebarCollapseState FromStorage(string? storage)
    {
        if (string.IsNullOrEmpty(storage)) return new();
        try
        {
            using var doc = JsonDocument.Parse(storage);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new();
            return new(root.Strings("collapsedFolders"), root.Strings("expandedSessions"));
        }
        catch (Exception e) when (e is JsonException or WireFormatException)
        {
            return new();
        }
    }

    /// <summary>The string to store: stable (sorted) so an unchanged state writes the same value.</summary>
    public string Storage => Wire.Write(w =>
    {
        w.WriteStartObject();
        w.WritePropertyName("collapsedFolders");
        w.WriteStartArray();
        foreach (var folder in CollapsedFolders.Order(StringComparer.Ordinal)) w.WriteStringValue(folder);
        w.WriteEndArray();
        w.WritePropertyName("expandedSessions");
        w.WriteStartArray();
        foreach (var session in ExpandedSessions.Order(StringComparer.Ordinal)) w.WriteStringValue(session);
        w.WriteEndArray();
        w.WriteEndObject();
    });

    public bool IsExpandedFolder(string folder) => !CollapsedFolders.Contains(SessionSidebarModel.NormalizedFolder(folder));
    public bool IsExpandedSession(string sessionId) => ExpandedSessions.Contains(sessionId);

    public SidebarCollapseState SetFolderExpanded(string folder, bool expanded)
    {
        var key = SessionSidebarModel.NormalizedFolder(folder);
        var folders = new HashSet<string>(CollapsedFolders, WorkbenchPaths.FolderComparer);
        if (expanded) folders.Remove(key); else folders.Add(key);
        return new(folders, ExpandedSessions);
    }

    public SidebarCollapseState SetSessionExpanded(string sessionId, bool expanded)
    {
        var sessions = new HashSet<string>(ExpandedSessions, StringComparer.Ordinal);
        if (expanded) sessions.Add(sessionId); else sessions.Remove(sessionId);
        return new(CollapsedFolders, sessions);
    }

    /// <summary>Drops entries for sessions and folders that no longer exist, so the stored value does not grow forever.</summary>
    public SidebarCollapseState Pruned(IEnumerable<string> keepingFolders, IEnumerable<string> sessions)
    {
        var folders = new HashSet<string>(keepingFolders, WorkbenchPaths.FolderComparer);
        var ids = new HashSet<string>(sessions, StringComparer.Ordinal);
        return new(CollapsedFolders.Where(folders.Contains), ExpandedSessions.Where(ids.Contains));
    }

    /// <summary>Makes <paramref name="sessionId"/> visible: expands its group and every session above it.</summary>
    public SidebarCollapseState Reveal(string sessionId, IEnumerable<SessionSidebarGroup> groups)
    {
        static List<string>? PathTo(string id, IEnumerable<SessionSidebarNode> nodes)
        {
            foreach (var node in nodes)
            {
                if (node.Id == id) return [];
                if (PathTo(id, node.Children) is { } below)
                {
                    below.Insert(0, node.Id);
                    return below;
                }
            }
            return null;
        }
        foreach (var group in groups)
        {
            if (PathTo(sessionId, group.Nodes) is not { } ancestors) continue;
            var state = SetFolderExpanded(group.Folder, true);
            foreach (var ancestor in ancestors) state = state.SetSessionExpanded(ancestor, true);
            return state;
        }
        return this;
    }

    public bool Equals(SidebarCollapseState? other) =>
        other is not null && CollapsedFolders.SetEquals(other.CollapsedFolders) && ExpandedSessions.SetEquals(other.ExpandedSessions);

    public override int GetHashCode() => HashCode.Combine(CollapsedFolders.Count, ExpandedSessions.Count);

    public override string ToString() => Storage;
}
