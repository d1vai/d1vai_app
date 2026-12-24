using System.Collections.ObjectModel;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;
using Xunit.Abstractions;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// QA soak (ship blocker): 24 streamed turns of ~38 s each plus switching sessions grew the app from
/// 79 MB to over 1 GB. These drive the same pipeline headless (daemon → store → transcript → rows)
/// and check that what it keeps is bounded by the conversation's text, that a frame of streaming
/// costs the delta and not the whole answer, and that a page that was shown and streamed into is
/// collected once it is closed, with nothing left subscribed to the store.
/// </summary>
public sealed class ConversationMemoryTests(ITestOutputHelper output)
{
    private const int Turns = 24;
    private const int ChunksPerTurn = 40;
    private const int ChunkLength = 950; // 40 × 950 ≈ 38,000 characters per answer

    /// <summary>A store that applies notifications every millisecond, so each delta below is its own "frame".</summary>
    private static async Task<ConversationFixture> StartFastAsync(IUiDispatcher ui)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.005), null, null, true);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui, new LocalAgentStoreTiming { FlushInterval = TimeSpan.FromMilliseconds(1) });
        store.Connect(launchDaemon: false);
        var fixture = new ConversationFixture { Store = store, Daemon = daemon, Center = new ComposerCenter() };
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        return fixture;
    }

    private static string Chunk(int turn, int index)
    {
        // Markdown like an agent writes: paragraphs, a list, now and then a code fence.
        var builder = new StringBuilder();
        builder.Append($"Paragraph {index} of answer {turn}: the parser keeps the **settled** blocks and re-reads only the `tail`. ");
        while (builder.Length < ChunkLength - 80) builder.Append("More words that make the answer long enough to matter. ");
        builder.Append(index % 7 == 3 ? "\n\n```ts\nconst x = 1\n```\n\n" : "\n\n- item one\n- item two\n\n");
        return builder.ToString()[..Math.Min(builder.Length, ChunkLength)].PadRight(ChunkLength, ' ');
    }

    /// <summary>One turn as the daemon streams it: the message, the turn, the deltas one frame at a time, the answer and the end.</summary>
    private static async Task StreamTurnAsync(ConversationFixture f, string sessionId, int turn, ConversationViewModel? model = null)
    {
        var turnId = $"soak{turn}";
        f.Daemon.EmitForTests(sessionId, new LocalEventBody.Message(LocalMessageSource.User, $"Question {turn}"));
        f.Daemon.EmitForTests(sessionId, new LocalEventBody.TurnStarted(turnId));
        f.Daemon.SetStateForTests(sessionId, LocalSessionState.Running);
        var state = f.Store.TranscriptState(sessionId);
        var answer = new StringBuilder();
        for (var i = 0; i < ChunksPerTurn; i++)
        {
            var chunk = Chunk(turn, i);
            answer.Append(chunk);
            f.Daemon.DeltaForTests(sessionId, turnId, chunk);
            var expected = answer.Length;
            await Eventually(() => state.Transcript.Live.Any(l => l.Key.TurnId == turnId && l.Length >= expected), $"delta {i} of turn {turn} not applied");
            // The page mapped this frame's tail (as the view does on LiveChanged).
            if (model is not null) Assert.Contains(model.Rows, s => s.Row is LiveTextRow live && live.Length == expected);
        }
        f.Daemon.EmitForTests(sessionId, new LocalEventBody.AssistantText(turnId, answer.ToString()));
        f.Daemon.EmitForTests(sessionId, new LocalEventBody.TurnFinished(turnId, LocalTurnOutcome.Completed, null, new LocalUsage()));
        f.Daemon.SetStateForTests(sessionId, LocalSessionState.Idle);
        await Eventually(() => state.RunningTurnId is null && state.Transcript.Live.Count == 0, $"turn {turn} did not end");
    }

    private static long Retained()
    {
        for (var i = 0; i < 3; i++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
        }
        return GC.GetTotalMemory(forceFullCollection: true);
    }

    [Fact]
    public Task StreamingTwentyFourLargeTurnsKeepsMemoryBoundedByTheText() => OnUi(async ui =>
    {
        using var f = await StartFastAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        await Eventually(() => !f.Store.IsWorking(id), "docs session busy");
        await StreamTurnAsync(f, id, 0, model); // warm up (JIT, caches)
        var before = Retained();
        var allocatedBefore = GC.GetAllocatedBytesForCurrentThread();

        for (var turn = 1; turn <= Turns; turn++) await StreamTurnAsync(f, id, turn, model);
        await Task.Delay(50);

        var allocated = GC.GetAllocatedBytesForCurrentThread() - allocatedBefore;
        var retained = Retained() - before;
        var textBytes = (long)Turns * ChunksPerTurn * ChunkLength * sizeof(char);
        output.WriteLine($"{Turns} turns × {ChunksPerTurn * ChunkLength:N0} chars streamed in {Turns * ChunksPerTurn} frames: " +
                         $"retained {retained / 1024.0 / 1024:F1} MB for {textBytes / 1024.0 / 1024:F1} MB of answer text " +
                         $"({(double)retained / textBytes:F2}× the text); UI thread allocated {allocated / 1024.0 / 1024:F0} MB in all, " +
                         $"{allocated / (Turns * ChunksPerTurn) / 1024.0:F0} KB per frame; map time {model.TotalMapTime.TotalMilliseconds:F0} ms over {model.MapCount + model.TailMapCount} maps");

        var state = f.Store.TranscriptState(id);
        Assert.Empty(state.Transcript.Live);
        Assert.Null(state.RunningTurnId);
        // What stays is the conversation itself: each answer in the transcript, its parts as rows,
        // and (in this in-process test) the demo daemon's own event log and frames. A few times the
        // text; one leaked copy per frame would be over 20× here.
        Assert.True(retained < 10 * textBytes, $"retained {retained:N0} bytes for {textBytes:N0} bytes of text");
        // Each answer is a handful of rows (its parts), not one per frame.
        Assert.True(model.Rows.Count < 20 + Turns * 12, $"{model.Rows.Count} rows");
        Assert.DoesNotContain(model.Rows, s => s.Row is LiveTextRow or LiveStatusRow or LiveReasoningRow);
    });

    /// <summary>
    /// One frame of streaming as the page handles it: the store applied a delta, the tail rows are
    /// mapped, the slot updates, and the element reads what it has not shown. Measured against the
    /// previous mapping (settled and unsettled text copied into the row, joined again by the element).
    /// </summary>
    [Fact]
    public void AFrameOfStreamingCostsTheDeltaNotTheWholeAnswer()
    {
        const int frames = 400;
        const int delta = 120;
        // Paragraphs, so part of the answer settles as it would in a real one.
        var piece = new string('x', delta - 5) + " ab\n\n";
        var context = new ConversationContext("s1", null, _ => true, true, true, _ => null, _ => null);

        long Run(bool legacy)
        {
            var transcript = new LocalTranscript("s1");
            transcript.Apply(new LocalEvent("s1", 1, 1000, LocalEvent.MainPath, new LocalEventBody.TurnStarted("t1")));
            var slots = new ObservableCollection<RowSlot>();
            var shown = 0;
            string legacyShown = "";
            // Warm up on another transcript so JIT and first-use allocations are not counted.
            var start = GC.GetAllocatedBytesForCurrentThread();
            for (var i = 0; i < frames; i++)
            {
                transcript.Apply(new LocalStreamDelta("s1", "t1", piece));
                if (legacy)
                {
                    var stream = transcript.Live[0];
                    var settled = stream.SettledText;
                    var unsettled = stream.UnsettledText;
                    var text = settled + unsettled; // LiveTextRow.Text, read by the element
                    if (text.StartsWith(legacyShown, StringComparison.Ordinal)) _ = text[legacyShown.Length..];
                    legacyShown = text;
                }
                else
                {
                    RowDiff.Apply(slots, ConversationRowMapper.MapTail(transcript, [], context));
                    var row = (LiveTextRow)slots[0].Row;
                    _ = row.Appended(shown);
                    shown = row.Length;
                }
            }
            return (GC.GetAllocatedBytesForCurrentThread() - start) / frames;
        }

        Run(false);
        Run(true);
        var now = Run(false);
        var before = Run(true);
        var answer = frames * delta;
        output.WriteLine($"{frames} frames of {delta} chars ({answer:N0} chars): {before / 1024.0:F1} KB per frame before (legacy row mapping), {now / 1024.0:F1} KB per frame now");
        // Before: the whole answer copied about three times per frame (the text, its settled and
        // unsettled parts, joined again), 24,000 characters on average here. Now: the delta and the
        // row objects, independent of the answer's length.
        Assert.True(before > 2 * answer, $"legacy baseline {before} bytes per frame");
        Assert.True(now < 8 * 1024, $"{now} bytes per frame");
        Assert.True(now * 20 < before, $"{now} vs {before} bytes per frame");
    }

    /// <summary>
    /// Pages that were shown, streamed into and switched away from are collected, and leave no
    /// handler on the session's transcript, the store or the composer center (the long-lived event
    /// sources a page subscribes to).
    /// </summary>
    [Fact]
    public Task SwitchedPagesAreCollectedWithTheirEventSourcesAttached() => OnUi(async ui =>
    {
        using var f = await StartFastAsync(ui);
        var ids = f.Store.Sessions.Select(s => s.Id).ToList();
        foreach (var id in ids) f.Store.Open(id);
        await Eventually(() => ids.Count(id => f.Store.TranscriptItems(id).Count > 0) >= 3, "transcripts did not load");
        var idle = ids.Where(id => f.Store.TranscriptItems(id).Count > 0 && !f.Store.IsWorking(id)).ToList();
        Assert.NotEmpty(idle);
        var observersBefore = ids.ToDictionary(id => id, id => f.Store.TranscriptState(id).ObserverCount);
        var storeBefore = HandlerCount(f.Store, "PropertyChanged");
        var centerBefore = HandlerCount(f.Center, "PropertyChanged");
        var workingBefore = HandlerCount(f.Store, "WorkingChanged");

        var references = new List<WeakReference>();
        const int switches = 16;
        for (var i = 0; i < switches; i++)
        {
            var id = idle[i % idle.Count];
            references.Add(await VisitAndStreamAsync(f, id, i));
        }
        for (var round = 0; round < 5 && references.Any(r => r.IsAlive); round++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();
            await Task.Delay(20);
        }
        output.WriteLine($"{switches} pages shown, streamed into and closed: {references.Count(r => r.IsAlive)} still alive; " +
                         $"store handlers {storeBefore} → {HandlerCount(f.Store, "PropertyChanged")}, center handlers {centerBefore} → {HandlerCount(f.Center, "PropertyChanged")}");
        Assert.Equal(0, references.Count(r => r.IsAlive));
        foreach (var id in ids) Assert.Equal(observersBefore[id], f.Store.TranscriptState(id).ObserverCount);
        Assert.Equal(storeBefore, HandlerCount(f.Store, "PropertyChanged"));
        Assert.Equal(centerBefore, HandlerCount(f.Center, "PropertyChanged"));
        Assert.Equal(workingBefore, HandlerCount(f.Store, "WorkingChanged"));
    });

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static async Task<WeakReference> VisitAndStreamAsync(ConversationFixture f, string id, int index)
    {
        var model = await f.OpenAsync(id);
        var reference = new WeakReference(model);
        // A few frames of a turn while the page is shown (it maps them), then the page goes mid-stream.
        var turnId = $"visit{index}";
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted(turnId));
        for (var i = 0; i < 3; i++) f.Daemon.DeltaForTests(id, turnId, $"part {i} of the answer. ");
        await Eventually(() => model.Rows.Any(s => s.Row is LiveTextRow), "live text not mapped");
        model.Dispose();
        // The turn ends while nobody shows the session.
        f.Daemon.EmitForTests(id, new LocalEventBody.AssistantText(turnId, "done"));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnFinished(turnId, LocalTurnOutcome.Completed, null, new LocalUsage()));
        await Eventually(() => f.Store.TranscriptState(id).RunningTurnId is null, "turn did not end");
        return reference;
    }

    /// <summary>Handlers of an event backed by a field (test-only reflection: the sources do not expose their invocation lists).</summary>
    private static int HandlerCount(object source, string eventName)
    {
        for (var type = source.GetType(); type is not null; type = type.BaseType)
        {
            if (type.GetField(eventName, BindingFlags.Instance | BindingFlags.NonPublic) is { } field)
                return (field.GetValue(source) as Delegate)?.GetInvocationList().Length ?? 0;
        }
        throw new InvalidOperationException($"no field for {eventName} on {source.GetType()}");
    }
}
