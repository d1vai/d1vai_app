using D1V.Core.Protocol;

namespace D1V.Core.Transcript;

/// <summary>The session list (LocalSessionDirectory in LocalTranscript.swift).</summary>
public sealed class LocalSessionDirectory
{
    private Dictionary<string, LocalSessionInfo> _byId = new(StringComparer.Ordinal);

    public LocalSessionDirectory(IEnumerable<LocalSessionInfo>? sessions = null)
    {
        if (sessions is not null) ReplaceAll(sessions);
    }

    public IReadOnlyDictionary<string, LocalSessionInfo> ById => _byId;

    public LocalSessionDirectory Clone() => new() { _byId = new Dictionary<string, LocalSessionInfo>(_byId, StringComparer.Ordinal) };

    /// <summary>Replaces the list with a fresh sessions.list, keeping a newer copy received meanwhile.</summary>
    public void ReplaceAll(IEnumerable<LocalSessionInfo> sessions)
    {
        var next = new Dictionary<string, LocalSessionInfo>(StringComparer.Ordinal);
        foreach (var session in sessions)
            next[session.Id] = _byId.TryGetValue(session.Id, out var current) && current.UpdatedAt > session.UpdatedAt ? current : session;
        _byId = next;
    }

    /// <summary>Applies session.changed; an older copy than the one held is ignored. Returns whether it was taken.</summary>
    public bool Upsert(LocalSessionInfo session)
    {
        if (_byId.TryGetValue(session.Id, out var current) && current.UpdatedAt > session.UpdatedAt) return false;
        _byId[session.Id] = session;
        return true;
    }

    public LocalSessionInfo? this[string id] => _byId.GetValueOrDefault(id);

    /// <summary>The open side questions of a session, oldest first.</summary>
    public IReadOnlyList<LocalSessionInfo> SideSessions(string parentId) =>
        _byId.Values.Where(s => s.SideOf == parentId && s.State != LocalSessionState.Archived)
            .OrderBy(s => s.CreatedAt).ThenBy(s => s.Id, StringComparer.Ordinal).ToList();

    /// <summary>
    /// Changes a held session in place, without a version check: an optimistic edit shown until
    /// the daemon's session.changed replaces it. Returns the copy before.
    /// </summary>
    public LocalSessionInfo? Patch(string id, Func<LocalSessionInfo, LocalSessionInfo> change)
    {
        if (!_byId.TryGetValue(id, out var session)) return null;
        _byId[id] = change(session);
        return session;
    }

    /// <summary>Visible sessions, most recently updated first. Side questions only show in their parent's side panel.</summary>
    public IReadOnlyList<LocalSessionInfo> Sorted =>
        _byId.Values.Where(s => s.State != LocalSessionState.Archived && s.SideOf is null)
            .OrderByDescending(s => s.UpdatedAt).ThenBy(s => s.Id, StringComparer.Ordinal).ToList();
}

/// <summary>Every task across sessions, updated from tasks.list and task.changed.</summary>
public sealed class LocalTaskBoard
{
    private Dictionary<string, LocalTaskInfo> _byId = new(StringComparer.Ordinal);

    public LocalTaskBoard(IEnumerable<LocalTaskInfo>? tasks = null)
    {
        if (tasks is not null) ReplaceAll(tasks);
    }

    public IReadOnlyDictionary<string, LocalTaskInfo> ById => _byId;

    /// <summary>Replaces the board with a fresh tasks.list. TaskInfo carries no version, so the list wins.</summary>
    public void ReplaceAll(IEnumerable<LocalTaskInfo> tasks)
    {
        var next = new Dictionary<string, LocalTaskInfo>(StringComparer.Ordinal);
        foreach (var task in tasks) next[task.Id] = task;
        _byId = next;
    }

    public void Upsert(LocalTaskInfo task) => _byId[task.Id] = task;

    public LocalTaskInfo? this[string id] => _byId.GetValueOrDefault(id);

    public IReadOnlyList<LocalTaskInfo> All => _byId.Values.ToList();

    /// <summary>Tasks started by one session.</summary>
    public IReadOnlyList<LocalTaskInfo> TasksOf(string sessionId) => _byId.Values.Where(t => t.Origin.SessionId == sessionId).ToList();

    /// <summary>Queued, running and waiting tasks: the number on the sidebar badge.</summary>
    public int ActiveCount => _byId.Values.Count(t => t.State.IsActive());

    /// <summary>Active tasks per session, for the counts on the sidebar's session rows.</summary>
    public IReadOnlyDictionary<string, int> ActiveCountBySession
    {
        get
        {
            var counts = new Dictionary<string, int>(StringComparer.Ordinal);
            foreach (var task in _byId.Values)
                if (task.State.IsActive()) counts[task.Origin.SessionId] = counts.GetValueOrDefault(task.Origin.SessionId) + 1;
            return counts;
        }
    }
}
