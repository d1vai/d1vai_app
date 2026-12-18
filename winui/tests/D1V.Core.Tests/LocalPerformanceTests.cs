using System.ComponentModel;
using System.Diagnostics;
using D1V.Core.Client;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Transport;
using D1V.Core.Workbench;
using Xunit;
using Xunit.Abstractions;

namespace D1V.Core.Tests;

/// <summary>
/// Measurements of the local workbench's hot paths through the store (port of the store, streaming,
/// pipeline and decoding parts of LocalPerformanceTests.swift; the view-model parts are in
/// <see cref="WorkbenchPerformanceTests"/>). Every test prints <c>PERF &lt;name&gt; &lt;value&gt; &lt;unit&gt;</c>
/// lines; none has a baseline or a threshold, so they never fail on a slow machine. Sizes can be
/// lowered for a quick run with <c>PERF_EVENTS=&lt;n&gt;</c> and <c>PERF_STORE_RUNS=&lt;n&gt;</c>.
/// </summary>
public sealed class LocalPerformanceTests(ITestOutputHelper output)
{
    private static readonly int EventCount = int.TryParse(Environment.GetEnvironmentVariable("PERF_EVENTS"), out var n) ? n : 50_000;
    private static readonly int StoreRuns = int.TryParse(Environment.GetEnvironmentVariable("PERF_STORE_RUNS"), out var r) ? r : 3;
    private static readonly Lazy<List<LocalEvent>> AllEvents = new(() => PerfFixtures.Events(EventCount));

    private void Perf(string name, double value, string unit)
    {
        var line = FormattableString.Invariant($"PERF {name} {value:0.###} {unit}");
        output.WriteLine(line);
        Console.WriteLine(line);
    }

    private static double Now() => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;

    private static double Median(IEnumerable<double> values)
    {
        var sorted = values.Order().ToArray();
        return sorted.Length == 0 ? 0 : sorted[sorted.Length / 2];
    }

    private static double MedianTime(int runs, Action body)
    {
        body();
        var times = new double[runs];
        for (var i = 0; i < runs; i++)
        {
            var start = Now();
            body();
            times[i] = Now() - start;
        }
        return Median(times);
    }

    private static LocalAgentStore MakeStore(IUiDispatcher ui) => LocalAgentStore.Scripted(() => new ScriptedLocalTransport(), ui);

    private static LocalAgentStore Populated(IUiDispatcher ui, int sessions, int tasks)
    {
        var store = MakeStore(ui);
        foreach (var session in PerfFixtures.Sessions(sessions)) store.Apply(new LocalNotification.SessionChanged(session));
        foreach (var task in PerfFixtures.Tasks(tasks, sessions)) store.Apply(new LocalNotification.TaskChanged(task));
        return store;
    }

    private static readonly HashSet<string> SidebarProperties =
    [
        nameof(LocalAgentStore.Sessions), nameof(LocalAgentStore.ActiveTaskCountBySession), nameof(LocalAgentStore.ActiveTaskCount),
        nameof(LocalAgentStore.Connection),
    ];

    /// <summary>
    /// Counts how often a view would be invalidated: at most once per re-arm, like a SwiftUI view
    /// that re-reads after each change. <c>Recompute</c> runs on each invalidation and is timed.
    /// </summary>
    private sealed class InvalidationCounter
    {
        private bool _fired;
        private readonly Action? _recompute;
        public int Count { get; private set; }
        public double RecomputeSeconds { get; private set; }

        public InvalidationCounter(Action? recompute = null) => _recompute = recompute;

        public void Fire() => _fired = true;

        public void RearmIfNeeded()
        {
            if (!_fired) return;
            _fired = false;
            Count++;
            if (_recompute is null) return;
            var start = Now();
            _recompute();
            RecomputeSeconds += Now() - start;
        }

        public static InvalidationCounter Transcript(LocalTranscriptState state, Action? recompute = null)
        {
            var counter = new InvalidationCounter(recompute);
            state.EventsChanged += (_, _) => counter.Fire();
            state.LiveChanged += (_, _) => counter.Fire();
            return counter;
        }

        public static InvalidationCounter Sidebar(LocalAgentStore store, Action? recompute = null)
        {
            var counter = new InvalidationCounter(recompute);
            store.PropertyChanged += (_, e) => { if (SidebarProperties.Contains(e.PropertyName!)) counter.Fire(); };
            return counter;
        }
    }

    private static void SidebarRecompute(LocalAgentStore store)
    {
        _ = SessionSidebarModel.Groups(store.Sessions, "");
        _ = store.ActiveTaskCountBySession;
        _ = store.ActiveTaskCount;
    }

    // MARK: Reducers

    /// <summary>50,000 events into a transcript (the pure reducer).</summary>
    [Fact]
    public void ReducerEventsIntoTranscriptValue()
    {
        var events = AllEvents.Value;
        var seconds = new List<double>();
        for (var run = 0; run < 3; run++)
        {
            var start = Now();
            var transcript = new LocalTranscript("s1");
            transcript.Apply(events);
            seconds.Add(Now() - start);
            Assert.Equal(events.Count, transcript.LastSeq);
        }
        Perf($"reducer.value.{events.Count}events", Median(seconds), "s");
        Perf("reducer.value.perEvent", Median(seconds) / events.Count * 1e6, "us");
        var before = GC.GetTotalMemory(forceFullCollection: true);
        var kept = new LocalTranscript("s1");
        kept.Apply(events);
        var after = GC.GetTotalMemory(forceFullCollection: true);
        Perf($"reducer.value.{events.Count}events.retainedMemory", (after - before) / 1048576.0, "MiB");
        GC.KeepAlive(kept);
    }

    /// <summary>
    /// A rewind on a 50,000-event transcript: to the start of the last few turns and to the middle.
    /// Applying it is a tail cut plus undoing what the cut events changed on kept rows, so it costs
    /// the size of the undone part; replaying the whole log is printed beside it for scale.
    /// </summary>
    [Fact]
    public void RewindOnALargeTranscript()
    {
        var events = AllEvents.Value;
        long last = events.Count;
        var baseline = new LocalTranscript("s1");
        baseline.Apply(events);
        var replay = MedianTime(3, () => new LocalTranscript("s1").Apply(events));
        foreach (var (name, through) in new[] { ("recent", last - 200), ("middle", last / 2) })
        {
            var cut = 0;
            var times = new List<double>();
            for (var run = 0; run < 3; run++)
            {
                var transcript = new LocalTranscript("s1");
                transcript.Apply(events);
                var start = Now();
                transcript.Apply(new LocalEvent("s1", last + 1, 0, new LocalEventBody.Rewound(through)));
                times.Add(Now() - start);
                cut = baseline.Items.Count - transcript.Items.Count;
                Assert.True(transcript.Items.All(item => item.Seq <= through));
            }
            Perf($"rewind.{name}.{events.Count}events.rowsCut{cut}", Median(times) * 1000, "ms");
        }
        Perf($"rewind.replayWholeLog.{events.Count}events", replay * 1000, "ms");
    }

    /// <summary>
    /// 50,000 events through <c>LocalAgentStore.Apply</c>, the path every notification takes, with a
    /// reader of this session, a reader of another session and a sidebar reader re-armed after each event.
    /// </summary>
    [Fact]
    public Task ReducerEventsThroughStore() => StoreTesting.OnUi(ui =>
    {
        var events = AllEvents.Value;
        var times = new List<double>();
        for (var run = 0; run < StoreRuns; run++)
        {
            var store = MakeStore(ui);
            store.Apply(new LocalNotification.Event(new LocalEvent("other", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi"))));
            var own = InvalidationCounter.Transcript(store.TranscriptState("s1"));
            var other = InvalidationCounter.Transcript(store.TranscriptState("other"));
            var sidebar = InvalidationCounter.Sidebar(store);
            var start = Now();
            foreach (var e in events)
            {
                store.Apply(new LocalNotification.Event(e));
                own.RearmIfNeeded();
                other.RearmIfNeeded();
                sidebar.RearmIfNeeded();
            }
            times.Add(Now() - start);
            Assert.Equal(events.Count, store.TranscriptFor("s1").LastSeq);
            if (run == 0)
            {
                Perf("store.events.invalidations.ownTranscript", own.Count, "count");
                Perf("store.events.invalidations.otherSessionTranscript", other.Count, "count");
                Perf("store.events.invalidations.sidebar", sidebar.Count, "count");
            }
        }
        Perf($"store.events.{events.Count}events", Median(times), "s");
        Perf("store.events.perEvent", Median(times) / events.Count * 1e6, "us");
        return Task.CompletedTask;
    });

    /// <summary>
    /// 2,000 <c>task.changed</c> (one second at 2,000/s) over 200 running tasks, with 500 sessions and
    /// 1,000 tasks on the board; every invalidation of the sidebar recomputes its groups.
    /// </summary>
    [Fact]
    public Task TaskChangedThroughStore() => StoreTesting.OnUi(ui =>
    {
        var times = new List<double>();
        var sidebarCounts = new List<double>();
        var recompute = new List<double>();
        for (var run = 0; run < 3; run++)
        {
            var store = Populated(ui, 500, 1_000);
            var running = store.Tasks.Where(t => t.State.IsActive()).OrderBy(t => t.Id, StringComparer.Ordinal).Take(200).ToList();
            var updates = Enumerable.Range(0, 2_000)
                .Select(index => running[index % running.Count] with { Cpu = index % 97 / 3.0, Rss = running[index % running.Count].Rss + index }).ToList();
            var sidebar = InvalidationCounter.Sidebar(store, () => SidebarRecompute(store));
            var transcriptReader = InvalidationCounter.Transcript(store.TranscriptState("s1"));
            var start = Now();
            foreach (var task in updates)
            {
                store.Apply(new LocalNotification.TaskChanged(task));
                sidebar.RearmIfNeeded();
                transcriptReader.RearmIfNeeded();
            }
            times.Add(Now() - start);
            sidebarCounts.Add(sidebar.Count);
            recompute.Add(sidebar.RecomputeSeconds);
            Assert.Equal(0, transcriptReader.Count);
        }
        Perf("store.taskChanged.2000.applyPlusSidebar", Median(times), "s");
        Perf("store.taskChanged.2000.sidebarInvalidations", Median(sidebarCounts), "count");
        Perf("store.taskChanged.2000.sidebarRecompute", Median(recompute), "s");
        return Task.CompletedTask;
    });

    /// <summary>2,000 <c>session.changed</c> over 500 sessions; every sidebar invalidation recomputes its groups.</summary>
    [Fact]
    public Task SessionChangedThroughStore() => StoreTesting.OnUi(ui =>
    {
        var times = new List<double>();
        var counts = new List<double>();
        for (var run = 0; run < 3; run++)
        {
            var store = Populated(ui, 500, 1_000);
            var sessions = PerfFixtures.Sessions(500);
            var sidebar = InvalidationCounter.Sidebar(store, () => SidebarRecompute(store));
            var start = Now();
            for (var index = 0; index < 2_000; index++)
            {
                var slot = index * 7919 % sessions.Count;
                sessions[slot] = sessions[slot] with
                {
                    UpdatedAt = sessions[slot].UpdatedAt + 10_000_000,
                    State = index % 2 == 0 ? LocalSessionState.Running : LocalSessionState.Idle,
                };
                store.Apply(new LocalNotification.SessionChanged(sessions[slot]));
                sidebar.RearmIfNeeded();
            }
            times.Add(Now() - start);
            counts.Add(sidebar.Count);
        }
        Perf("store.sessionChanged.2000.applyPlusSidebar", Median(times), "s");
        Perf("store.sessionChanged.2000.sidebarInvalidations", Median(counts), "count");
        return Task.CompletedTask;
    });

    // MARK: Streaming

    /// <summary>
    /// 6,000 deltas of 20 characters (200/s for 30 s) into a session with 2,000 rows, applied back to
    /// back: time per delta at the start and the end of the stream (growth means the live text is
    /// copied on every delta), and which readers each delta invalidates.
    /// </summary>
    [Fact]
    public Task StreamingDeltasThroughStore() => StoreTesting.OnUi(ui =>
    {
        const string chunk = "Apple Pay goes next ";
        Assert.Equal(20, chunk.Length);
        var totals = new List<double>();
        var firsts = new List<double>();
        var lasts = new List<double>();
        for (var run = 0; run < 3; run++)
        {
            var store = MakeStore(ui);
            foreach (var e in PerfFixtures.Events(2_000)) store.Apply(new LocalNotification.Event(e));
            store.Apply(new LocalNotification.Event(new LocalEvent("s2", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi"))));
            const string turnId = "t_live";
            store.Apply(new LocalNotification.Event(new LocalEvent("s1", 2_001, 0, new LocalEventBody.TurnStarted(turnId))));
            var own = InvalidationCounter.Transcript(store.TranscriptState("s1"));
            var other = InvalidationCounter.Transcript(store.TranscriptState("s2"));
            var sidebar = InvalidationCounter.Sidebar(store);
            var perDelta = new List<double>(6_000);
            var start = Now();
            for (var i = 0; i < 6_000; i++)
            {
                var t0 = Now();
                store.Apply(new LocalNotification.StreamDelta(new LocalStreamDelta("s1", turnId, chunk)));
                perDelta.Add(Now() - t0);
                own.RearmIfNeeded();
                other.RearmIfNeeded();
                sidebar.RearmIfNeeded();
            }
            totals.Add(Now() - start);
            firsts.Add(Median(perDelta.Take(500)));
            lasts.Add(Median(perDelta.TakeLast(500)));
            Assert.Equal(6_000 * 20, store.TranscriptFor("s1").Live[0].Text.Length);
            if (run == 0)
            {
                Perf("stream.invalidations.ownTranscript.per6000", own.Count, "count");
                Perf("stream.invalidations.otherSessionTranscript.per6000", other.Count, "count");
                Perf("stream.invalidations.sidebar.per6000", sidebar.Count, "count");
            }
        }
        Perf("stream.6000deltas.total", Median(totals), "s");
        Perf("stream.perDelta.first500.median", Median(firsts) * 1e6, "us");
        Perf("stream.perDelta.last500.median", Median(lasts) * 1e6, "us");
        return Task.CompletedTask;
    });

    // MARK: Real-time pipeline

    /// <summary>Measures how long the store's thread is busy with what is posted to it.</summary>
    private sealed class MeasuringDispatcher(SingleThreadDispatcher inner) : IUiDispatcher
    {
        private long _busyTicks;
        public double BusySeconds => Interlocked.Read(ref _busyTicks) / (double)Stopwatch.Frequency;
        public bool HasThreadAccess => inner.HasThreadAccess;

        public void Post(Action action) => inner.Post(() =>
        {
            var start = Stopwatch.GetTimestamp();
            try { action(); }
            finally { Interlocked.Add(ref _busyTicks, Stopwatch.GetTimestamp() - start); }
        });
    }

    private static async Task Until(IUiDispatcher ui, Func<bool> condition, string message, double timeout = 10)
    {
        var clock = Stopwatch.StartNew();
        while (!await ui.InvokeAsync(condition))
        {
            if (clock.Elapsed.TotalSeconds > timeout) Assert.Fail(message);
            await Task.Delay(5);
        }
    }

    private static async Task PushPaced(IReadOnlyList<string> lines, int perSecond, ScriptedLocalTransport transport)
    {
        var clock = Stopwatch.StartNew();
        var sent = 0;
        while (sent < lines.Count)
        {
            var due = Math.Min(lines.Count, (int)(clock.Elapsed.TotalSeconds * perSecond) + 1);
            while (sent < due) transport.Push(lines[sent++]);
            await Task.Delay(1);
        }
    }

    /// <summary>
    /// The real pipeline: lines pushed into the transport at 200 deltas/s for 2 s, decoded by the
    /// client, batched and applied by the store. A transcript reader re-reads the live text (its
    /// settled and unsettled parts, as the live row does) on every invalidation.
    /// </summary>
    [Fact]
    public async Task StreamingPipelineRealTime()
    {
        using var thread = new SingleThreadDispatcher("perf store");
        var ui = new MeasuringDispatcher(thread);
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        ScriptedLocalTransport? captured = null;
        var store = LocalAgentStore.Scripted(() => captured = daemon.Connect(), ui);
        store.Connect(launchDaemon: false);
        await Until(ui, () => store.TranscriptFor("ses_checkout").LastSeq == 19, "not loaded");
        var lines = Enumerable.Range(0, 400).Select(_ => LocalFrameEncoder.Notification(LocalNotificationMethod.StreamDelta,
            new LocalStreamDelta("ses_checkout", "t1", "Apple Pay goes next "))).ToList();
        var (reader, other, sidebar) = await ui.InvokeAsync(() =>
        {
            var state = store.TranscriptState("ses_checkout");
            var readerCounter = new InvalidationCounter(() => { foreach (var s in state.Transcript.Live) { _ = s.SettledText; _ = s.UnsettledText; } });
            state.LiveChanged += (_, _) => { readerCounter.Fire(); readerCounter.RearmIfNeeded(); };
            var otherCounter = new InvalidationCounter();
            store.TranscriptState("ses_docs").LiveChanged += (_, _) => { otherCounter.Fire(); otherCounter.RearmIfNeeded(); };
            var sidebarCounter = new InvalidationCounter(() => SidebarRecompute(store));
            store.PropertyChanged += (_, e) => { if (SidebarProperties.Contains(e.PropertyName!)) { sidebarCounter.Fire(); sidebarCounter.RearmIfNeeded(); } };
            return (readerCounter, otherCounter, sidebarCounter);
        });
        var busyStart = ui.BusySeconds;
        var processStart = Process.GetCurrentProcess().TotalProcessorTime;
        var wallStart = Now();
        await PushPaced(lines, 200, captured!);
        await Until(ui, () => (store.TranscriptFor("ses_checkout").Live.FirstOrDefault()?.Text.Length ?? 0) >= 400 * 20, "deltas not applied");
        await Task.Delay(100);
        Perf("pipeline.stream.400deltas.wall", Now() - wallStart, "s");
        Perf("pipeline.stream.storeThreadBusy", ui.BusySeconds - busyStart, "s");
        Perf("pipeline.stream.processCPU", (Process.GetCurrentProcess().TotalProcessorTime - processStart).TotalSeconds, "s");
        Perf("pipeline.stream.transcriptInvalidations", reader.Count, "count");
        Perf("pipeline.stream.liveTextReread", reader.RecomputeSeconds, "s");
        Perf("pipeline.stream.otherSessionInvalidations", other.Count, "count");
        Perf("pipeline.stream.sidebarInvalidations", sidebar.Count, "count");
        store.Disconnect();
    }

    /// <summary>
    /// The real pipeline: 2,000 <c>task.changed</c> lines over 200 running tasks in one second, with the
    /// sidebar and the background-tasks page (1,000 tasks, 500 sessions) recomputed on each invalidation.
    /// </summary>
    [Fact]
    public async Task TaskChangedPipelineRealTime()
    {
        using var thread = new SingleThreadDispatcher("perf store");
        var ui = new MeasuringDispatcher(thread);
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        ScriptedLocalTransport? captured = null;
        var store = LocalAgentStore.Scripted(() => captured = daemon.Connect(), ui);
        store.Connect(launchDaemon: false);
        await Until(ui, () => store.Tasks.Count == 6, "not loaded");
        var transport = captured!;
        var sessions = PerfFixtures.Sessions(500);
        var tasks = PerfFixtures.Tasks(1_000, 500);
        foreach (var session in sessions) transport.Push(LocalFrameEncoder.Notification(LocalNotificationMethod.SessionChanged, session));
        foreach (var task in tasks) transport.Push(LocalFrameEncoder.Notification(LocalNotificationMethod.TaskChanged, task));
        await Until(ui, () => store.Tasks.Count == 1_006 && store.Sessions.Count == 505, "tasks not loaded");
        var running = tasks.Where(t => t.State.IsActive()).Take(200).ToList();
        var lines = Enumerable.Range(0, 2_000).Select(index =>
        {
            var task = running[index % running.Count];
            return LocalFrameEncoder.Notification(LocalNotificationMethod.TaskChanged, task with { Cpu = index % 97 / 3.0, Rss = task.Rss + index });
        }).ToList();
        var last = running[1_999 % running.Count];
        var (sidebar, page) = await ui.InvokeAsync(() =>
        {
            var sidebarCounter = new InvalidationCounter(() => SidebarRecompute(store));
            var pageCounter = new InvalidationCounter(() => TaskBoardModel.Groups(store.Tasks, store.Sessions, TaskFilter.None, TaskGrouping.Session));
            store.PropertyChanged += (_, e) =>
            {
                if (SidebarProperties.Contains(e.PropertyName!)) { sidebarCounter.Fire(); sidebarCounter.RearmIfNeeded(); }
                if (e.PropertyName is nameof(LocalAgentStore.Tasks) or nameof(LocalAgentStore.Sessions)) { pageCounter.Fire(); pageCounter.RearmIfNeeded(); }
            };
            return (sidebarCounter, pageCounter);
        });
        var busyStart = ui.BusySeconds;
        var processStart = Process.GetCurrentProcess().TotalProcessorTime;
        var wallStart = Now();
        await PushPaced(lines, 2_000, transport);
        await Until(ui, () => store.Board[last.Id]?.Rss == last.Rss + 1_999, "updates not applied", timeout: 120);
        await Task.Delay(100);
        Perf("pipeline.tasks.2000updates.wall", Now() - wallStart, "s");
        Perf("pipeline.tasks.storeThreadBusy", ui.BusySeconds - busyStart, "s");
        Perf("pipeline.tasks.processCPU", (Process.GetCurrentProcess().TotalProcessorTime - processStart).TotalSeconds, "s");
        Perf("pipeline.tasks.sidebarInvalidations", sidebar.Count, "count");
        Perf("pipeline.tasks.sidebarRecompute", sidebar.RecomputeSeconds, "s");
        Perf("pipeline.tasks.pageInvalidations", page.Count, "count");
        Perf("pipeline.tasks.pageRecompute", page.RecomputeSeconds, "s");
        store.Disconnect();
    }

    // MARK: Decoding

    [Fact]
    public void Decoding()
    {
        var events = PerfFixtures.Events(500);
        var toolResult = events.First(e => e.Body is LocalEventBody.ToolResult);
        var eventLine = LocalFrameEncoder.Notification(LocalNotificationMethod.Event, toolResult);
        var deltaLine = LocalFrameEncoder.Notification(LocalNotificationMethod.StreamDelta, new LocalStreamDelta("s1", "t1", "Apple Pay goes next "));
        var taskLine = LocalFrameEncoder.Notification(LocalNotificationMethod.TaskChanged, PerfFixtures.Tasks(1, 1)[0]);
        var page = LocalFrameEncoder.Response(7, new LocalEventsListResult(events.ToValueList(), true));
        Perf("decode.eventLine.bytes", System.Text.Encoding.UTF8.GetByteCount(eventLine), "B");
        Perf("decode.page500.bytes", System.Text.Encoding.UTF8.GetByteCount(page), "B");

        double LineCost(string line) => MedianTime(5, () => { for (var i = 0; i < 500; i++) _ = LocalClient.DecodeIncoming(line); }) / 500 * 1e6;
        Assert.IsType<LocalNotification.Event>(LocalClient.DecodeIncoming(eventLine));
        Perf("decode.eventLine.client", LineCost(eventLine), "us");
        Perf("decode.deltaLine.client", LineCost(deltaLine), "us");
        Perf("decode.taskLine.client", LineCost(taskLine), "us");
        Perf("decode.eventLine.classifyOnly", MedianTime(5, () => { for (var i = 0; i < 500; i++) _ = LocalFrame.Classify(eventLine); }) / 500 * 1e6, "us");
        Perf("decode.eventLine.paramsOnly", MedianTime(5, () => { for (var i = 0; i < 500; i++) _ = LocalFrameReader.Params<LocalEvent>(eventLine); }) / 500 * 1e6, "us");
        Perf("decode.page500.result", MedianTime(5, () => _ = LocalFrameReader.Result<LocalEventsListResult>(page)) * 1e3, "ms");
        Perf("decode.page500.classifyPlusResult", MedianTime(5, () =>
        {
            _ = LocalFrame.Classify(page);
            _ = LocalFrameReader.Result<LocalEventsListResult>(page);
        }) * 1e3, "ms");
    }
}
