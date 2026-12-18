using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Tests;

/// <summary>Shorthands for building events and JSON in tests, like the Swift tests' literals.</summary>
internal static class T
{
    public const string Sid = "s1";

    /// <summary>An event of session s1 at seq × 1000 ms.</summary>
    public static LocalEvent Ev(long seq, LocalEventBody body, ValueList<string>? agent = null, string sid = Sid) =>
        new(sid, seq, seq * 1000, agent ?? LocalEvent.MainPath, body);

    public static JsonValue O(params (string Key, JsonValue Value)[] members) => JsonValue.Object(members);
    public static JsonValue A(params JsonValue[] items) => JsonValue.Array(items);
    public static readonly JsonValue Empty = JsonValue.Object();

    public static LocalEventBody Msg(string text) => new LocalEventBody.Message(LocalMessageSource.User, text);
    public static LocalEventBody Start(string turn) => new LocalEventBody.TurnStarted(turn);
    public static LocalEventBody Call(string turn, string callId, string name, JsonValue args) => new LocalEventBody.ToolCall(turn, callId, name, args);
    public static LocalEventBody Result(string turn, string callId, string output = "", JsonValue? detail = null, LocalToolStatus status = LocalToolStatus.Ok) =>
        new LocalEventBody.ToolResult(turn, callId, status, output, detail);
    public static LocalEventBody Text(string turn, string text) => new LocalEventBody.AssistantText(turn, text);
    public static LocalEventBody Think(string turn, string text) => new LocalEventBody.Reasoning(turn, text);
    public static LocalEventBody Todo(string turn, params LocalTodoItem[] items) => new LocalEventBody.Todo(turn, items);
    public static LocalEventBody Finish(string turn, LocalWrapUp? wrapUp = null, LocalTurnOutcome outcome = LocalTurnOutcome.Completed) =>
        new LocalEventBody.TurnFinished(turn, outcome, wrapUp, new LocalUsage());
    public static LocalEventBody Rewound(long through) => new LocalEventBody.Rewound(through);

    public static LocalTodoItem Item(string content, LocalTodoStatus status) => new(content, status);

    public static LocalTranscript Reduce(IEnumerable<LocalEvent> events, string sid = Sid)
    {
        var transcript = new LocalTranscript(sid);
        transcript.Apply(events);
        return transcript;
    }

    public static LocalSessionInfo Session(string id, long updated = 0, LocalSessionState state = LocalSessionState.Idle, string title = "", string cwd = "/") => new()
    {
        Id = id, Title = title.Length == 0 ? id : title, Cwd = cwd, State = state, Model = "m", UpdatedAt = updated,
    };

    /// <summary>A small deterministic generator (SplitMix64), as in the Swift tests.</summary>
    public sealed class SplitMix(ulong seed)
    {
        private ulong _state = seed;

        public ulong Next()
        {
            unchecked
            {
                _state += 0x9E37_79B9_7F4A_7C15;
                var z = _state;
                z = (z ^ (z >> 30)) * 0xBF58_476D_1CE4_E5B9;
                z = (z ^ (z >> 27)) * 0x94D0_49BB_1331_11EB;
                return z ^ (z >> 31);
            }
        }

        /// <summary>Fisher–Yates; not Swift's shuffle order, but deterministic.</summary>
        public void Shuffle<TItem>(IList<TItem> list)
        {
            for (var i = list.Count - 1; i > 0; i--)
            {
                var j = (int)(Next() % (ulong)(i + 1));
                (list[i], list[j]) = (list[j], list[i]);
            }
        }
    }
}

/// <summary>
/// A clock tests move by hand: timers (and <c>Task.Delay(…, provider)</c>) fire only in <see cref="Advance"/>,
/// so a test of "nothing happens within N ms" never depends on how busy the machine is.
/// </summary>
internal sealed class ManualTimeProvider : TimeProvider
{
    private readonly object _lock = new();
    private readonly List<ManualTimer> _timers = [];
    private DateTimeOffset _now = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);

    public override DateTimeOffset GetUtcNow() { lock (_lock) return _now; }

    public override long TimestampFrequency => TimeSpan.TicksPerSecond;
    public override long GetTimestamp() => GetUtcNow().UtcTicks;

    /// <summary>Timers waiting to fire.</summary>
    public int PendingTimers { get { lock (_lock) return _timers.Count(t => t.Due is not null); } }

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        var timer = new ManualTimer(this, callback, state);
        timer.Change(dueTime, period);
        return timer;
    }

    /// <summary>Moves the clock and runs every timer that came due, in order.</summary>
    public void Advance(TimeSpan by)
    {
        DateTimeOffset target;
        lock (_lock) target = _now + by;
        while (true)
        {
            ManualTimer? next;
            lock (_lock)
            {
                next = _timers.Where(t => t.Due is { } due && due <= target).OrderBy(t => t.Due).FirstOrDefault();
                if (next is null) { _now = target; return; }
                _now = next.Due!.Value;
                next.Due = next.Period is { } p && p > TimeSpan.Zero ? _now + p : null;
            }
            next.Fire();
        }
    }

    private sealed class ManualTimer(ManualTimeProvider owner, TimerCallback callback, object? state) : ITimer
    {
        public DateTimeOffset? Due;
        public TimeSpan? Period;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            lock (owner._lock)
            {
                if (!owner._timers.Contains(this)) owner._timers.Add(this);
                Due = dueTime == Timeout.InfiniteTimeSpan ? null : owner._now + dueTime;
                Period = period == Timeout.InfiniteTimeSpan ? null : period;
            }
            return true;
        }

        public void Fire() => callback(state);

        public void Dispose()
        {
            lock (owner._lock) owner._timers.Remove(this);
        }

        public ValueTask DisposeAsync()
        {
            Dispose();
            return ValueTask.CompletedTask;
        }
    }
}
