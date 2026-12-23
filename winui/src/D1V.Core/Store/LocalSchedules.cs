using D1V.Core.Client;
using D1V.Core.Protocol;

namespace D1V.Core.Store;

// LocalSchedules.swift: the scheduled tasks of the daemon, as the page and notifications see them.

/// <summary>A finished run the person should hear about.</summary>
public sealed record LocalScheduleOutcome(string Name, LocalScheduleRun Run);

/// <summary>Lives on the store's dispatcher thread; raises <see cref="Changed"/> and <see cref="Finished"/> there.</summary>
public sealed class LocalSchedules(LocalClient client, IUiDispatcher ui)
{
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(30);

    /// <summary>Null until the first list: what had finished by then is not news.</summary>
    private HashSet<string>? _running;
    private readonly HashSet<string> _sessions = new(StringComparer.Ordinal);

    public IReadOnlyList<LocalSchedule> All { get; private set; } = [];
    /// <summary>False once the daemon answered <c>method_not_found</c> (an older one).</summary>
    public bool IsSupported { get; private set; } = true;
    public string? Error { get; private set; }
    /// <summary>Sessions of runs seen this launch: their own notification replaces "Turn finished".</summary>
    public bool IsScheduledSession(string sessionId) => _sessions.Contains(sessionId);

    public event Action? Changed;
    public event Action<LocalScheduleOutcome>? Finished;

    public async Task RefreshAsync()
    {
        try
        {
            var list = await client.CallAsync<LocalSchedulesList>(LocalMethod.SchedulesList, w => { w.WriteStartObject(); w.WriteEndObject(); }, Timeout)
                .ConfigureAwait(false);
            await ui.SwitchTo();
            IsSupported = true;
            Apply(list);
        }
        catch (Exception error)
        {
            await ui.SwitchTo();
            if (error.IsMethodNotFound())
            {
                IsSupported = false;
                Changed?.Invoke();
            }
        }
    }

    public void Apply(LocalSchedulesList list)
    {
        var now = list.Schedules.SelectMany(s => s.Runs).Where(r => r.Status == LocalScheduleRunStatus.Running)
            .Select(r => r.SessionId).OfType<string>().ToHashSet(StringComparer.Ordinal);
        _sessions.UnionWith(now);
        var finished = new List<LocalScheduleOutcome>();
        if (_running is { } before)
        {
            var known = All.SelectMany(s => s.Runs).Select(r => r.SessionId).OfType<string>().ToHashSet(StringComparer.Ordinal);
            foreach (var schedule in list.Schedules)
                foreach (var run in schedule.Runs)
                {
                    if (run.Status is LocalScheduleRunStatus.Running or LocalScheduleRunStatus.Skipped || run.SessionId is not { } id) continue;
                    // Also a run so short that it was never seen running.
                    if (!before.Contains(id) && known.Contains(id)) continue;
                    _sessions.Add(id);
                    finished.Add(new(schedule.Spec.Name, run));
                }
        }
        _running = now;
        var changed = !All.SequenceEqual(list.Schedules);
        if (changed) All = list.Schedules;
        foreach (var outcome in finished) Finished?.Invoke(outcome);
        if (changed) Changed?.Invoke();
    }

    /// <summary>Saves a new or changed task; false when the daemon refused (<see cref="Error"/> says why).</summary>
    public Task<bool> SaveAsync(LocalScheduleSpec spec) =>
        ChangeAsync(() => client.CallAsync<LocalScheduleSpec, LocalSchedule>(LocalMethod.SchedulesSave, spec, Timeout));

    public Task<bool> DeleteAsync(string id) =>
        ChangeAsync(() => client.CallAsync<LocalScheduleRef, LocalEmpty>(LocalMethod.SchedulesDelete, new LocalScheduleRef(id), Timeout));

    public Task<bool> RunAsync(string id) =>
        ChangeAsync(() => client.CallAsync<LocalScheduleRef, LocalScheduleRun>(LocalMethod.SchedulesRun, new LocalScheduleRef(id), Timeout));

    private async Task<bool> ChangeAsync(Func<Task> call)
    {
        try
        {
            await call().ConfigureAwait(false);
            await ui.SwitchTo();
        }
        catch (Exception failure)
        {
            await ui.SwitchTo();
            Error = LocalAgentStore.Message(failure);
            Changed?.Invoke();
            return false;
        }
        Error = null;
        Changed?.Invoke();
        await RefreshAsync();
        return true;
    }
}
