using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>
/// Port of LocalRewindTests.swift: rewound events in the reducer. A tail cut plus the undo of later
/// in-place changes must give exactly the transcript of the events still in effect.
/// </summary>
public class LocalRewindTests
{
    /// <summary>An event is in effect unless a later rewound event has a throughSeq below it. Rewound events never are.</summary>
    private static List<LocalEvent> InEffect(List<LocalEvent> events)
    {
        var rewinds = events.Where(e => e.Body is LocalEventBody.Rewound).Select(e => (At: e.Seq, Through: ((LocalEventBody.Rewound)e.Body).ThroughSeq)).ToList();
        return events.Select(e =>
        {
            var hidden = e.Body is LocalEventBody.Rewound || rewinds.Any(r => r.Through < e.Seq && e.Seq < r.At);
            return hidden ? new LocalEvent(e.SessionId, e.Seq, e.At, new LocalEventBody.Unknown("x")) : e;
        }).ToList();
    }

    /// <summary>Everything the views read off a transcript.</summary>
    internal static void AssertSameView(LocalTranscript a, LocalTranscript b, string message = "")
    {
        Assert.True(a.Items.SequenceEqual(b.Items), $"items {message}");
        Assert.True(a.Segments.SequenceEqual(b.Segments), $"segments {message}");
        Assert.True(Equals(a.Todo, b.Todo), $"todo {message}");
        Assert.True(a.RunningTurnId == b.RunningTurnId, $"running turn {message}");
        Assert.True(a.RunningTurnStartedAt == b.RunningTurnStartedAt, $"running since {message}");
        Assert.True(a.PendingApprovals.SequenceEqual(b.PendingApprovals), $"approvals {message}");
        Assert.True(a.Changes.SequenceEqual(b.Changes), $"changes {message}");
        Assert.True(Equals(a.LatestWrapUp, b.LatestWrapUp), $"wrap-up {message}");
        Assert.True(a.LastSeq == b.LastSeq, $"last seq {message}");
    }

    /// <summary>Two turns with reads, an edit with a diff, an approval, a step list.</summary>
    private static List<LocalEvent> TwoTurns()
    {
        var approval = new LocalApproval("a1", "c3", "shell", "Run", "make");
        return
        [
            Ev(1, Msg("first")),
            Ev(2, Start("t1")),
            Ev(3, Call("t1", "c1", "read", O(("path", "a")))),
            Ev(4, Result("t1", "c1", "A")),
            Ev(5, Todo("t1", Item("one", LocalTodoStatus.InProgress))),
            Ev(6, Text("t1", "one")),
            Ev(7, Todo("t1", Item("one", LocalTodoStatus.Completed))),
            Ev(8, Finish("t1", new LocalWrapUp("done"))),
            Ev(9, Msg("second")),
            Ev(10, Start("t2")),
            Ev(11, Call("t2", "c2", "edit", O(("path", "b")))),
            Ev(12, Result("t2", "c2", "ok", O(("diff", "+b"), ("path", "b")))),
            Ev(13, Call("t2", "c3", "shell", O(("command", "make")))),
            Ev(14, new LocalEventBody.ApprovalRequested("t2", approval)),
            Ev(15, new LocalEventBody.ApprovalResolved("a1", LocalDecision.AllowOnce, LocalMessageSource.User)),
            Ev(16, Result("t2", "c3", "built")),
            Ev(17, Finish("t2")),
        ];
    }

    [Fact]
    public void ARewindLeavesTheTranscriptOfWhatIsStillInEffect()
    {
        var events = TwoTurns();
        events.Add(Ev(18, Rewound(8)));
        var rewound = Reduce(events);
        Assert.Equal([1L, 3, 5, 6, 8], rewound.Items.Select(i => i.Seq));
        Assert.Empty(rewound.Changes);
        Assert.Equal("done", rewound.LatestWrapUp?.Recap);
        AssertSameView(rewound, Reduce(InEffect(events)));

        // The conversation goes on after the rewind.
        events.Add(Ev(19, Msg("second, edited")));
        events.Add(Ev(20, Start("t3")));
        var live = rewound.Clone();
        live.Apply(events.TakeLast(2));
        Assert.Equal("t3", live.RunningTurnId);
        AssertSameView(live, Reduce(InEffect(events)));
        AssertSameView(live, Reduce(events), "live and replayed");
    }

    [Fact]
    public void ARewindInsideATurnUndoesLaterChangesToEarlierRows()
    {
        var events = TwoTurns();
        events.Add(Ev(18, Rewound(14)));
        var rewound = Reduce(events);
        Assert.Equal(14, rewound.Items[^1].Seq);
        Assert.Equal(["a1"], rewound.PendingApprovals.Select(a => a.Approval.Id));
        var call = Assert.IsType<LocalTranscriptKind.Tool>(rewound.Items.First(i => i.Seq == 13).Kind).Call;
        Assert.Null(call.Result);
        Assert.Equal("t2", rewound.RunningTurnId);
        Assert.Equal(["b"], rewound.Changes.Select(c => c.Path));
        AssertSameView(rewound, Reduce(InEffect(events)));

        // Back into the first turn: the step list's completion goes too.
        var earlier = TwoTurns();
        earlier.Add(Ev(18, Rewound(5)));
        var inFirst = Reduce(earlier);
        var list = Assert.IsType<LocalTranscriptKind.Plan>(inFirst.Items[^1].Kind).List;
        Assert.Equal(LocalTodoStatus.InProgress, list.Items[0].Status);
        Assert.Null(list.EndedAt);
        Assert.Equal(list, inFirst.Todo);
        Assert.Equal("t1", inFirst.RunningTurnId);
        AssertSameView(inFirst, Reduce(InEffect(earlier)));
    }

    [Theory]
    [InlineData(8, 3)]
    [InlineData(8, 19)]
    [InlineData(14, 10)]
    [InlineData(8, 12)]
    [InlineData(8, 0)]
    [InlineData(16, 18)]
    public void NestedAndOverlappingRewinds(long first, long second)
    {
        var events = TwoTurns();
        events.Add(Ev(18, Rewound(first)));
        events.Add(Ev(19, Msg("again")));
        events.Add(Ev(20, Start("t9")));
        events.Add(Ev(21, Call("t9", "c9", "read", O(("path", "z")))));
        events.Add(Ev(22, Result("t9", "c9", "Z")));
        events.Add(Ev(23, Finish("t9")));
        events.Add(Ev(24, Rewound(second)));
        var expected = Reduce(InEffect(events));
        AssertSameView(Reduce(events), expected, $"rewinds to {first} then {second}");
        // One event at a time, as notifications arrive.
        var live = new LocalTranscript(Sid);
        foreach (var e in events) live.Apply(e);
        AssertSameView(live, expected, $"live, rewinds to {first} then {second}");
    }

    /// <summary>
    /// Many random logs, applied whole and in shuffled chunks (the buffer for gaps): the transcript
    /// is always that of the events in effect.
    /// </summary>
    [Fact]
    public void RandomLogsMatchTheDefinition()
    {
        var rng = new SplitMix(0x5EED);
        for (var round = 0; round < 300; round++)
        {
            var events = RandomLog(rng, 20 + (int)(rng.Next() % 60));
            var expected = Reduce(InEffect(events));
            AssertSameView(Reduce(events), expected, $"round {round}");
            var chunked = new LocalTranscript(Sid);
            var chunks = events.Chunk(5).ToList();
            rng.Shuffle(chunks);
            foreach (var chunk in chunks) chunked.Apply(chunk);
            AssertSameView(chunked, expected, $"round {round}, out of order");
        }
    }

    private static List<LocalEvent> RandomLog(SplitMix rng, int length)
    {
        var events = new List<LocalEvent>();
        long seq = 0;
        var turn = 0;
        string? openTurn = null;
        var openCalls = new List<(string Id, string Turn, ValueList<string> Agent)>();
        string? openApproval = null;
        var todoStep = 0;
        void Add(LocalEventBody body, ValueList<string>? agent = null)
        {
            seq++;
            events.Add(Ev(seq, body, agent));
        }
        while (events.Count < length)
        {
            switch (rng.Next() % 11)
            {
                case 0:
                    if (openTurn is null)
                    {
                        Add(Msg($"m{seq}"));
                        turn++;
                        openTurn = $"t{turn}";
                        Add(Start(openTurn));
                    }
                    break;
                case 1 or 2:
                {
                    if (openTurn is not { } t) continue;
                    var id = $"c{seq}";
                    ValueList<string> agent = rng.Next() % 4 == 0 ? ["main", "explore#1"] : ["main"];
                    string[] names = ["read", "grep", "edit", "shell"];
                    Add(Call(t, id, names[(int)(rng.Next() % 4)], O(("path", $"p{seq}"))), agent);
                    openCalls.Add((id, t, agent));
                    break;
                }
                case 3 or 4:
                {
                    if (openCalls.Count == 0) continue;
                    var index = (int)(rng.Next() % (ulong)openCalls.Count);
                    var call = openCalls[index];
                    openCalls.RemoveAt(index);
                    JsonValue? detail = rng.Next() % 3 == 0 ? O(("diff", "+x"), ("path", $"f{seq}")) : null;
                    Add(Result(call.Turn, call.Id, "o", detail), call.Agent);
                    break;
                }
                case 5:
                {
                    if (openTurn is not { } t || openApproval is not null) continue;
                    var id = $"a{seq}";
                    Add(new LocalEventBody.ApprovalRequested(t, new LocalApproval(id, "x", "shell", "s", "c")));
                    openApproval = id;
                    break;
                }
                case 6:
                    if (openApproval is not { } approvalId) continue;
                    Add(new LocalEventBody.ApprovalResolved(approvalId, LocalDecision.AllowOnce, LocalMessageSource.User));
                    openApproval = null;
                    break;
                case 7:
                {
                    if (openTurn is not { } t) continue;
                    todoStep++;
                    Add(Todo(t, Item("a", todoStep % 2 == 0 ? LocalTodoStatus.Completed : LocalTodoStatus.InProgress), Item("b", LocalTodoStatus.Pending)));
                    break;
                }
                case 8:
                {
                    if (openTurn is not { } t) continue;
                    Add(rng.Next() % 2 == 0 ? Text(t, "x") : Think(t, "r"));
                    break;
                }
                case 9:
                {
                    if (openTurn is not { } t) continue;
                    Add(Finish(t, rng.Next() % 2 == 0 ? new LocalWrapUp($"r{seq}") : null));
                    openTurn = null;
                    break;
                }
                default:
                    if (seq == 0) continue;
                    Add(Rewound((long)(rng.Next() % (ulong)seq)));
                    break;
            }
        }
        return events;
    }

    [Fact]
    public void RewoundEventsRoundTripAndOlderClientsSeeAnUnknownKind()
    {
        const string json = """{"session_id":"s1","seq":9,"at":5,"agent_path":["main"],"type":"rewound","through_seq":4}""";
        var e = Wire.Decode<LocalEvent>(json);
        Assert.Equal(new LocalEventBody.Rewound(4), e.Body);
        Assert.Equal(e, Wire.Decode<LocalEvent>(Wire.Encode(e)));
        // A kind this client does not know still decodes, and advances the transcript.
        const string future = """{"session_id":"s1","seq":1,"at":5,"agent_path":["main"],"type":"rewound_v2","through_seq":4}""";
        var unknown = Wire.Decode<LocalEvent>(future);
        Assert.Equal(new LocalEventBody.Unknown("rewound_v2"), unknown.Body);
        var transcript = new LocalTranscript("s1");
        transcript.Apply(unknown);
        Assert.Equal(1, transcript.LastSeq);
    }
}
