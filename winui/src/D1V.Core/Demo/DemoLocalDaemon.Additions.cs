using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Core.Demo;

// The demo daemon's file restore, session import and scheduled tasks.
public sealed partial class DemoLocalDaemon
{
    /// <summary>What a rewind preview answers, and a rewind with files then reports.</summary>
    public LocalFileRestoreReport FileRewind { get; set; } = LocalFileRestoreReport.Empty;

    private readonly List<LocalSchedule> _schedules = [];
    /// <summary>Source ids imported so far, with their session.</summary>
    private readonly Dictionary<(LocalImportSource, string), string> _imported = [];

    private bool Plays(string method) => !_without.Contains(method);

    private string[]? HandleAdditions(string method, string line)
    {
        var id = LocalFrame.Classify(line).Id;
        string[] Reply<R>(R result) where R : IWire<R> => [LocalFrameEncoder.Response(id, result)];
        string[] Fail(LocalErrorCode code, string message) => [LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(code, message))];
        P? Params<P>() where P : class, IWire<P>
        {
            try { return LocalFrameReader.Params<P>(line); }
            catch (Exception) { return null; }
        }

        switch (method)
        {
            case LocalMethod.SessionsRewindPreview:
            {
                if (Params<LocalSessionsRewindPreviewParams>() is not { } preview) return Fail(LocalErrorCode.InvalidParams, "through_seq is required");
                if (Find(preview.SessionId) is null) return Fail(LocalErrorCode.NotFound, "no such session");
                return Reply(new LocalSessionsRewindPreview(preview.ThroughSeq, true, FileRewind));
            }
            case LocalMethod.SessionsImportScan:
            {
                if (Params<LocalImportScanParams>() is not { } scan) return Fail(LocalErrorCode.InvalidParams, "source");
                return Reply(new LocalImportScanResult(ImportCandidates(scan.Source).ToValueList()));
            }
            case LocalMethod.SessionsImport:
            {
                if (Params<LocalSessionsImportParams>() is not { } request) return Fail(LocalErrorCode.InvalidParams, "source_ids");
                var results = new List<LocalImportOutcome>();
                foreach (var sourceId in request.SourceIds)
                {
                    var candidate = ImportCandidates(request.Source).FirstOrDefault(c => c.SourceId == sourceId);
                    if (candidate is null) { results.Add(new(sourceId, LocalImportStatus.Failed, Error: "no such conversation")); continue; }
                    if (candidate.SessionId is { } existing) { results.Add(new(sourceId, LocalImportStatus.Unchanged, existing)); continue; }
                    _counter++;
                    var now = Now();
                    var session = new LocalSessionInfo
                    {
                        Id = $"ses_{_counter}", Title = candidate.Title, Cwd = candidate.Cwd, State = LocalSessionState.Idle,
                        Preset = LocalPermissionPreset.Ask, Model = request.Model ?? "d1v-coder", Provider = request.Provider,
                        ProjectRoot = candidate.Cwd, CreatedAt = now, UpdatedAt = now,
                    };
                    _sessions.Add(session);
                    _events[session.Id] = [];
                    _imported[(request.Source, sourceId)] = session.Id;
                    results.Add(new(sourceId, LocalImportStatus.Created, session.Id, 2));
                }
                return Reply(new LocalSessionsImportResult(results.ToValueList()));
            }
            case LocalMethod.SchedulesList:
                return Reply(new LocalSchedulesList(_schedules.ToValueList()));
            case LocalMethod.SchedulesSave:
            {
                if (Params<LocalScheduleSpec>() is not { } spec) return Fail(LocalErrorCode.InvalidParams, "name, prompt, rule and cwd are required");
                var index = _schedules.FindIndex(s => s.Id == spec.Id);
                if (spec.Id is not null && index < 0) return Fail(LocalErrorCode.NotFound, "no such task");
                var stored = spec.Id is null ? spec with { Id = $"sch_{++_counter}" } : spec;
                var saved = new LocalSchedule(stored, index < 0 ? Now() : _schedules[index].CreatedAt, stored.Enabled ? Now() + 3_600_000 : null,
                    index < 0 ? ValueList<LocalScheduleRun>.Empty : _schedules[index].Runs);
                if (index < 0) _schedules.Add(saved);
                else _schedules[index] = saved;
                BroadcastSchedules();
                return Reply(saved);
            }
            case LocalMethod.SchedulesDelete:
            {
                if (Params<LocalScheduleRef>() is not { } r || _schedules.RemoveAll(s => s.Id == r.Id) == 0) return Fail(LocalErrorCode.NotFound, "no such task");
                BroadcastSchedules();
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.SchedulesRun:
            {
                if (Params<LocalScheduleRef>() is not { } r || _schedules.FindIndex(s => s.Id == r.Id) is var index && index < 0)
                    return Fail(LocalErrorCode.NotFound, "no such task");
                var run = new LocalScheduleRun(Now(), LocalScheduleRunStatus.Running, $"ses_run{++_counter}");
                var runs = _schedules[index].Runs.Append(run).ToValueList();
                _schedules[index] = _schedules[index] with { Runs = runs };
                BroadcastSchedules();
                After(_stepDelay, () =>
                {
                    var at = _schedules.FindIndex(s => s.Id == r.Id);
                    if (at < 0) return;
                    var done = run with { Status = LocalScheduleRunStatus.Succeeded, FinishedAt = Now() };
                    _schedules[at] = _schedules[at] with { Runs = _schedules[at].Runs.Select(x => x.SessionId == run.SessionId ? done : x).ToValueList() };
                    BroadcastSchedules();
                });
                return Reply(run);
            }
            default:
                return null;
        }
    }

    private void BroadcastSchedules() => Broadcast(LocalNotificationMethod.SchedulesChanged, new LocalSchedulesList(_schedules.ToValueList()));

    /// <summary>Claude Code and Codex are "installed" in the demo; the other agents have nothing.</summary>
    private List<LocalImportCandidate> ImportCandidates(LocalImportSource source)
    {
        (string Id, string Title, string Folder)[] found = source switch
        {
            LocalImportSource.ClaudeCode => [("cc-1", "Add a sitemap to the shop", "bloom-shop"), ("cc-2", "Explain the deploy script", "bloom-docs")],
            LocalImportSource.Codex => [("cx-1", "Speed up the product list", "bloom-shop")],
            _ => [],
        };
        return found.Select((f, i) => new LocalImportCandidate(f.Id, f.Title, DemoPath(f.Folder), Now() - (i + 1) * 3_600_000L,
            _imported.GetValueOrDefault((source, f.Id)), _imported.ContainsKey((source, f.Id)) ? 0 : null)).ToList();
    }
}
