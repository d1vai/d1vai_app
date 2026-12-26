using D1V.Core.Protocol;
using D1V.Core.Transcript;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>Port of LocalTranscriptTests.swift: transcript, session list, task board.</summary>
public class LocalTranscriptTests
{
    /// <summary>A short turn: message, tool call and result, approval, todo.</summary>
    private static List<LocalEvent> Turn()
    {
        var approval = new LocalApproval("a1", "c2", "edit_file", "Edit x", "x.ts", "+a", "*.ts");
        return
        [
            Ev(1, Msg("do it")),
            Ev(2, Start("t1")),
            Ev(3, Call("t1", "c1", "run", O(("command", "ls")))),
            Ev(4, Result("t1", "c1", "a b")),
            Ev(5, Call("t1", "c2", "edit_file", O(("path", "x.ts")))),
            Ev(6, new LocalEventBody.ApprovalRequested("t1", approval)),
            Ev(7, Todo("t1", Item("edit", LocalTodoStatus.InProgress))),
        ];
    }

    [Fact]
    public void SessionBusMessagesAndCalls()
    {
        var transcript = new LocalTranscript(Sid);
        const string notice = "<session-idle session=\"s2\" title=\"Helper\" state=\"idle\" outcome=\"completed\">\\nidle\\n</session-idle>";
        transcript.Apply([
            Ev(1, new LocalEventBody.Message(LocalMessageSource.Session("s2", "Helper"), "What is 2+2?")),
            Ev(2, Start("t1")),
            Ev(3, Call("t1", "c1", "sessions_list", Empty)),
            Ev(4, Result("t1", "c1", "1 other session:", O(("sessions", A(O(("id", "s2"), ("title", "Helper"), ("state", "idle"))))))),
            Ev(5, Call("t1", "c2", "session_send", O(("to", "s2"), ("message", "It is 4.")))),
        ]);
        Assert.Equal([1L, 3, 5], transcript.Items.Select(i => i.Seq));
        var message = Assert.IsType<LocalTranscriptKind.Message>(transcript.Items[0].Kind);
        Assert.Equal(LocalMessageSource.Session("s2", "Helper"), message.Source);
        Assert.False(message.Source.CanAuthorize);
        Assert.Equal("What is 2+2?", message.Text);
        Assert.Null(LocalSessionIdleNotice.Parse(message.Text));

        var list = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[1].Kind).Call;
        Assert.Equal(new LocalSessionBusCall.List(1), list.SessionBus);
        var pending = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[2].Kind).Call;
        Assert.Equal(new LocalSessionBusCall.Send("s2", null, LocalSessionBusDelivery.Pending, "It is 4."), pending.SessionBus);

        transcript.Apply([
            Ev(6, Result("t1", "c2", "Delivered", O(("to", "s2"), ("to_title", "Helper"), ("delivery", "queued"), ("notify_when_idle", true)))),
            Ev(7, Finish("t1")),
            Ev(8, new LocalEventBody.Message(LocalMessageSource.System, notice)),
        ]);
        var sent = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[2].Kind).Call;
        Assert.Equal(new LocalSessionBusCall.Send("s2", "Helper", LocalSessionBusDelivery.Queued, "It is 4."), sent.SessionBus);
        var last = Assert.IsType<LocalTranscriptKind.Message>(transcript.Items[^1].Kind);
        Assert.Equal(LocalMessageSourceKind.System, last.Source.Kind);
        Assert.Equal(new LocalSessionIdleNotice("s2", "Helper", LocalSessionIdleState.Idle, "completed"), LocalSessionIdleNotice.Parse(last.Text));
    }

    [Fact]
    public void SessionBusCallsWithoutAMessageOrThatFailed()
    {
        var subscribe = new LocalToolCallEntry("c", "t", "session_send", O(("to", "s3"), ("notify_when_idle", true)),
            new LocalToolCallEntry.Outcome(LocalToolStatus.Ok, "ok", O(("to", "s3"), ("to_title", "Build"), ("delivery", "subscribed"))));
        Assert.Equal(new LocalSessionBusCall.Send("s3", "Build", LocalSessionBusDelivery.Subscribed, null), subscribe.SessionBus);
        var refused = new LocalToolCallEntry("c", "t", "session_send", O(("to", "ses_nope"), ("message", "hi")),
            new LocalToolCallEntry.Outcome(LocalToolStatus.Error, "No session", null));
        Assert.Equal(new LocalSessionBusCall.Send("ses_nope", null, LocalSessionBusDelivery.Failed, "hi"), refused.SessionBus);
        Assert.Null(new LocalToolCallEntry("c", "t", "read", Empty).SessionBus);
        Assert.Equal(new LocalSessionBusCall.List(null), new LocalToolCallEntry("c", "t", "sessions_list", Empty).SessionBus);
    }

    [Fact]
    public void ReducesATurn()
    {
        var transcript = Reduce(Turn());
        Assert.Equal(7, transcript.LastSeq);
        Assert.Equal("t1", transcript.RunningTurnId);
        // turn_started adds no row; the step list is a row of its own; the call and its result share one row.
        Assert.Equal([1L, 3, 5, 6, 7], transcript.Items.Select(i => i.Seq));
        var ls = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[1].Kind).Call;
        Assert.Equal("run", ls.Name);
        Assert.Equal("ls", ls.Subject);
        Assert.Equal("a b", ls.Result?.Output);
        Assert.False(ls.IsRunning);
        var edit = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[2].Kind).Call;
        Assert.True(edit.IsRunning);
        Assert.Equal(["a1"], transcript.PendingApprovals.Select(a => a.Approval.Id));
        Assert.Equal(LocalTodoStatus.InProgress, transcript.Todo?.Items[0].Status);

        transcript.Apply([
            Ev(8, new LocalEventBody.ApprovalResolved("a1", LocalDecision.AllowOnce, LocalMessageSource.User)),
            Ev(9, Result("t1", "c2", "edited", O(("path", "x.ts"), ("diff", "--- a\n+++ b\n+new\n-old\n+more")))),
            Ev(10, Todo("t1", Item("edit", LocalTodoStatus.Completed))),
            Ev(11, Text("t1", "Done")),
            Ev(12, Finish("t1", new LocalWrapUp("All good", null, ["Ship"]))),
        ]);
        Assert.Empty(transcript.PendingApprovals);
        var resolved = Assert.IsType<LocalTranscriptKind.Approval>(transcript.Items[3].Kind).Entry;
        Assert.Equal(LocalDecision.AllowOnce, resolved.Decision);
        Assert.Equal(LocalMessageSource.User, resolved.DecidedBy);
        Assert.Null(transcript.RunningTurnId);
        Assert.Equal(1, transcript.Todo?.CompletedCount);
        Assert.Equal(["Ship"], transcript.LatestWrapUp?.Actions);
        Assert.Equal(["x.ts"], transcript.Changes.Select(c => c.Path));
        Assert.Equal(2, transcript.Changes[0].Stats.Added);
        Assert.Equal(1, transcript.Changes[0].Stats.Removed);
    }

    [Fact]
    public void DuplicateEventsAfterReconnectAreDropped()
    {
        var transcript = Reduce(Turn());
        var before = transcript.Clone();
        // The replay after a reconnect, and the same events through the all-sessions subscription.
        transcript.Apply(Turn());
        transcript.Apply(Turn()[3]);
        Assert.True(transcript.SameAs(before));
        Assert.False(transcript.Apply(Turn()[0]));
    }

    [Fact]
    public void EventsAheadOfAGapWaitUntilItIsFilled()
    {
        var transcript = new LocalTranscript(Sid);
        var events = Turn();
        // The live subscription delivers 6 and 7 before the replay of 1…5 arrives.
        Assert.False(transcript.Apply(events[5]));
        Assert.False(transcript.Apply(events[6]));
        Assert.True(transcript.HasGap);
        Assert.Equal(0, transcript.LastSeq);
        Assert.Empty(transcript.Items);
        transcript.Apply(events.Take(5));
        Assert.False(transcript.HasGap);
        Assert.Equal(7, transcript.LastSeq);
        Assert.Single(transcript.PendingApprovals);
        Assert.True(transcript.SameAs(Reduce(events)));
    }

    [Fact]
    public void EventsOfOtherSessionsAreIgnored()
    {
        var transcript = new LocalTranscript(Sid);
        Assert.False(transcript.Apply(new LocalEvent("s2", 1, 0, new LocalEventBody.Error("x"))));
        Assert.Equal(0, transcript.LastSeq);
    }

    [Fact]
    public void UnknownEventTypesAdvanceTheSequence()
    {
        var transcript = Reduce([Ev(1, Msg("hi")), Ev(2, new LocalEventBody.Unknown("file_snapshot")), Ev(3, Text("t1", "yo"))]);
        Assert.Equal(3, transcript.LastSeq);
        Assert.Equal(1, transcript.UnknownEventCount);
        Assert.Equal([1L, 3], transcript.Items.Select(i => i.Seq));
    }

    [Fact]
    public void DeltasThenEventMergeIntoOneMessage()
    {
        var transcript = new LocalTranscript(Sid);
        transcript.Apply(Ev(1, Start("t1")));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", "Hel"));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", "lo"));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", "think", LocalStreamChannel.Reasoning));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", ["main", "explore#2"], LocalStreamChannel.Text, "sub"));
        Assert.Equal(["Hello", "think", "sub"], transcript.Live.Select(l => l.Text));
        // The complete text arrives as an event: the live copy goes, the event's text stays.
        transcript.Apply(Ev(2, Text("t1", "Hello")));
        Assert.Equal(["think", "sub"], transcript.Live.Select(l => l.Text));
        transcript.Apply(Ev(3, Think("t1", "think")));
        Assert.Equal(["sub"], transcript.Live.Select(l => l.Text));
        transcript.Apply(Ev(4, Finish("t1"), ["main", "explore#2"]));
        Assert.Empty(transcript.Live);
        Assert.Equal("t1", transcript.RunningTurnId); // a subagent finishing does not end the main turn
        Assert.Equal(["Hello"], transcript.Items.Select(i => i.Kind).OfType<LocalTranscriptKind.Assistant>().Select(a => a.Text));
    }

    [Fact]
    public void DeltaForAnotherSessionOrEmptyIsIgnored()
    {
        var transcript = new LocalTranscript(Sid);
        transcript.Apply(new LocalStreamDelta("s2", "t1", "x"));
        transcript.Apply(new LocalStreamDelta(Sid, "t1", ""));
        Assert.Empty(transcript.Live);
    }

    [Fact]
    public void LiveSnapshotAfterReconnectContinuesWithDeltas()
    {
        var transcript = new LocalTranscript(Sid);
        // History not loaded yet: the snapshot has no turn id.
        transcript.SetLiveSnapshot("Partial ans");
        transcript.Apply(new LocalStreamDelta(Sid, "t9", "wer"));
        Assert.Equal(["Partial answer"], transcript.Live.Select(l => l.Text));
        Assert.Equal("t9", transcript.Live[0].Key.TurnId);
        // A new snapshot replaces the text rather than appending to it.
        transcript.SetLiveSnapshot("Partial answer, more");
        Assert.Equal(["Partial answer, more"], transcript.Live.Select(l => l.Text));
        transcript.SetLiveSnapshot("");
        Assert.Empty(transcript.Live);
    }

    [Fact]
    public void ToolResultWithoutItsCallStillShows()
    {
        var transcript = Reduce([Ev(1, Result("t1", "c9", "", O(("task_id", "k1")), LocalToolStatus.Interrupted))]);
        var call = Assert.IsType<LocalTranscriptKind.Tool>(transcript.Items[0].Kind).Call;
        Assert.Null(call.Name);
        Assert.Equal(LocalToolStatus.Interrupted, call.Result?.Status);
        Assert.Equal("k1", call.TaskId);
    }

    [Fact]
    public void MarkersAndNotes()
    {
        var transcript = Reduce([
            Ev(1, new LocalEventBody.Compacted(0, "earlier")),
            Ev(2, new LocalEventBody.TaskNote("k1", "done")),
            Ev(3, new LocalEventBody.TaskNote("k2", "other")),
            Ev(4, new LocalEventBody.Error("boom")),
        ]);
        Assert.Equal([2L], transcript.Notes("k1").Select(i => i.Seq));
        Assert.Equal(4, transcript.Items.Count);
        Assert.Null(transcript.LatestWrapUp);
    }

    [Fact]
    public void SessionDirectorySortsAndIgnoresStaleUpdates()
    {
        var directory = new LocalSessionDirectory([Session("a", 10), Session("b", 30), Session("c", 20, LocalSessionState.Archived)]);
        Assert.Equal(["b", "a"], directory.Sorted.Select(s => s.Id));
        directory.Upsert(Session("a", 40, LocalSessionState.Running));
        Assert.Equal(["a", "b"], directory.Sorted.Select(s => s.Id));
        directory.Upsert(Session("a", 35));
        Assert.Equal(LocalSessionState.Running, directory["a"]?.State); // an older copy does not overwrite a newer one
        // A list that crossed a newer session.changed keeps the newer copy.
        directory.ReplaceAll([Session("a", 39), Session("b", 30)]);
        Assert.Equal(40, directory["a"]?.UpdatedAt);
        Assert.Null(directory["c"]);
    }

    private static LocalTaskInfo Task(string id, LocalTaskKind kind, string title, LocalOrigin origin, LocalTaskState state, int? exitCode = null) =>
        new() { Id = id, Kind = kind, Title = title, Origin = origin, State = state, ExitCode = exitCode };

    [Fact]
    public void A_task_note_and_the_message_that_wakes_the_session_are_one_row()
    {
        const string text = "Background task \"Run tests\" (task_01a) succeeded with exit code 0 after 27.7s.\nLast output:\nBUILD SUCCESSFUL";
        var transcript = new LocalTranscript("s1");
        transcript.Apply([
            Ev(1, new LocalEventBody.TaskNote("task_01a", text)),
            Ev(2, new LocalEventBody.Message(LocalMessageSource.System, text)),
        ]);
        var note = Assert.IsType<LocalTranscriptKind.TaskNote>(Assert.Single(transcript.Items).Kind);
        Assert.Equal("task_01a", note.TaskId);
    }

    [Fact]
    public void TaskBoard()
    {
        var origin = new LocalOrigin("a");
        var board = new LocalTaskBoard([
            Task("1", LocalTaskKind.Shell, "x", origin, LocalTaskState.Running),
            Task("2", LocalTaskKind.Build, "y", new LocalOrigin("b"), LocalTaskState.Succeeded),
        ]);
        Assert.Equal(1, board.ActiveCount);
        board.Upsert(Task("1", LocalTaskKind.Shell, "x", origin, LocalTaskState.Failed, 2));
        board.Upsert(Task("3", LocalTaskKind.DevServer, "z", origin, LocalTaskState.Queued));
        Assert.Equal(1, board.ActiveCount);
        Assert.Equal(2, board["1"]?.ExitCode);
        Assert.Equal(new HashSet<string> { "1", "3" }, board.TasksOf("a").Select(t => t.Id).ToHashSet());
        board.ReplaceAll([]);
        Assert.Empty(board.All);
    }
}
