using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Demo;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Transport;
using Xunit;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>Edit cards, heartbeats, task notes, paging, stale approvals and the browser connection.</summary>
public sealed class TranscriptRowsPortTests
{
    private static LocalEventBody Edit(string id) => Call("t1", id, "edit", O(("path", "a.cs")));

    [Fact]
    public void ConsecutiveEditsShareOneSegment()
    {
        var transcript = Reduce([Ev(1, Start("t1")), Ev(2, Edit("c1")), Ev(3, Result("t1", "c1")), Ev(4, Edit("c2")), Ev(5, Call("t1", "c3", "read", Empty))]);
        Assert.Equal([LocalSegmentKind.Edits, LocalSegmentKind.Steps], transcript.Segments.Select(s => s.Kind));
        Assert.Equal(2, transcript.Segments[0].End - transcript.Segments[0].Start);
    }

    [Fact]
    public void HeartbeatsAddNoRows()
    {
        var transcript = Reduce([
            Ev(1, Start("t1")), Ev(2, Call("t1", "c1", "shell", Empty)),
            Ev(3, Call("t1", "c1-heartbeat-1", "shell", Empty)), Ev(4, Result("t1", "c1-heartbeat-1")),
        ]);
        Assert.Single(transcript.Items);
        Assert.Equal(4, transcript.LastSeq);
    }

    [Fact]
    public void TaskNotesAreParsedAndFold()
    {
        var note = LocalTaskNote.Parse("Background task \"dev\" (task_1) stopped with exit code 1.\nlast line");
        Assert.Equal(("dev", "stopped with exit code 1", "last line"), (note.Title, note.Status, note.Detail));
        Assert.True(LocalTaskNote.Failed("Background task \"dev\" (task_1) stopped with exit code 1."));
        Assert.False(LocalTaskNote.Failed("Background task \"dev\" (task_1) finished with exit code 0."));
        var transcript = Reduce([Ev(1, Start("t1")), Ev(2, Call("t1", "c1", "shell", Empty)), Ev(3, new LocalEventBody.TaskNote("task_1", "done"))]);
        Assert.Equal(LocalSegmentKind.Steps, Assert.Single(transcript.Segments).Kind);
    }

    [Fact]
    public void AnEarlierPageGoesInFrontOfATailPage()
    {
        var log = Enumerable.Range(1, 10).Select(i => Ev(i, Text("t1", "e" + i))).ToList();
        var transcript = new LocalTranscript(Sid);
        transcript.Begin(7, hasEarlier: true);
        transcript.Apply(log.Skip(6));
        Assert.False(transcript.HasGap);
        var whole = transcript.Prepending(log.Take(6).ToList(), hasEarlier: false);
        Assert.NotNull(whole);
        Assert.Equal(Enumerable.Range(1, 10).Select(i => (long)i), whole!.Items.Select(i => i.Seq));
        Assert.False(whole.HasEarlier);
        Assert.Null(transcript.Prepending(log.Take(3).ToList(), hasEarlier: false));
    }

    /// <summary>A daemon with one long session, which pages with <c>before_seq</c> and answers approvals "already".</summary>
    private sealed class LongDaemon(int events)
    {
        public List<string> Reads { get; } = [];

        public ScriptedLocalTransport Connect() => new((line, _) =>
        {
            if (Daemons.RequestOf(line) is not { } request) return [];
            string Reply(string json) => $$"""{"jsonrpc":"2.0","id":{{request.Id}},"result":{{json}}}""";
            switch (request.Method)
            {
                case LocalMethod.Hello: return [Reply("""{"protocol":1,"daemon_version":"0.9.0","pid":7}""")];
                case LocalMethod.SessionsList: return [Reply("""{"sessions":[]}""")];
                case LocalMethod.TasksList: return [Reply("""{"tasks":[]}""")];
                case LocalMethod.InboxList: return [Reply("""{"items":[]}""")];
                case LocalMethod.ApprovalsRespond: return [Reply("""{"status":"already_answered"}""")];
                case LocalMethod.EventsList:
                {
                    var before = (int)(request.Params["before_seq"]?.IntValue ?? 0);
                    var after = (int)(request.Params["after_seq"]?.IntValue ?? 0);
                    var limit = (int)(request.Params["limit"]?.IntValue ?? 0);
                    var isPage = request.Params["before_seq"] is not null;
                    var last = before == 0 ? events : before - 1;
                    var first = isPage ? Math.Max(1, last - limit + 1) : after + 1;
                    if (isPage) lock (Reads) Reads.Add($"{before}/{limit}");
                    var page = Enumerable.Range(first, Math.Max(0, (isPage ? last : events) - first + 1))
                        .Select(seq => $$"""{"session_id":"s1","seq":{{seq}},"at":{{seq}},"type":"assistant_text","turn_id":"t","text":"e{{seq}}"}""");
                    return [Reply($$"""{"events":[{{string.Join(",", page)}}],"has_more":{{(isPage && first > 1 ? "true" : "false")}}}""")];
                }
                default: return [Reply("{}")];
            }
        });
    }

    [Fact]
    public Task ASessionOpensAtItsLatestEventsAndLoadsEarlierOnes() => StoreTesting.OnUi(async ui =>
    {
        var daemon = new LongDaemon(300);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not connected");
        store.Open("s1");
        var state = store.TranscriptState("s1");
        await StoreTesting.Eventually(() => state.IsLoaded, "not loaded");
        Assert.Equal(64, state.Items.Count);
        Assert.Equal(237, state.Items[0].Seq);
        Assert.True(state.Transcript.HasEarlier);

        await store.LoadEarlierAsync("s1");
        Assert.Equal(264, state.Items.Count);
        await store.LoadEarlierAsync("s1");
        Assert.Equal(300, state.Items.Count);
        Assert.False(state.Transcript.HasEarlier);
        Assert.Equal(["0/64", "237/200", "37/200"], daemon.Reads);

        // An answer the daemon no longer waits for is said once, not shown as taken.
        Assert.True(await store.RespondAsync(new LocalApproval("a1", "c1", "shell", "Run", "ls"), "s1", LocalDecision.AllowOnce));
        using (L.Use("en")) Assert.Equal("That request was already answered or has expired.", store.LastError);
        store.Disconnect();
    });

    [Fact]
    public void ClosingAnApprovalTakesItOffThePendingList()
    {
        var transcript = Reduce([Ev(1, Start("t1")), Ev(2, new LocalEventBody.ApprovalRequested("t1", new LocalApproval("a1", "c1", "shell", "Run", "ls")))]);
        Assert.Single(transcript.PendingApprovals);
        Assert.True(transcript.CloseApproval("a1"));
        Assert.Empty(transcript.PendingApprovals);
        Assert.False(transcript.CloseApproval("a1"));
    }

    [Fact]
    public Task ConnectingABrowserShowsTheStepsUntilItAnswers() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not connected");
        var shown = new List<string>();
        store.Browser.Actions = new LocalBrowserActions((_, _) => { }, shown.Add, () => "edge");
        await store.Browser.RefreshAsync();
        await store.Browser.ConnectAsync();
        Assert.True(store.Browser.ShowsManualSteps);
        Assert.Single(shown);
        await store.Browser.RefreshAsync();
        Assert.Equal(["Microsoft Edge"], store.Browser.Connected);
        Assert.False(store.Browser.ShowsManualSteps);
        store.Disconnect();
    });

    [Fact]
    public Task AnOlderDaemonHasNoBrowserConnection() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), withoutMethods: [LocalMethod.ChromeStatus, LocalMethod.ChromeConnect]);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected, "not connected");
        await store.Browser.RefreshAsync();
        Assert.False(store.Browser.IsSupported);
        Assert.Null(store.Browser.Error);
        store.Disconnect();
    });

    [Fact]
    public void ASecondProfileCountsAsTheSameBrowser()
    {
        var chrome = new LocalBrowser("chrome", "Google Chrome", true, true);
        Assert.True(new LocalBrowserStatus(new[] { chrome }.ToValueList(), new[] { "Google Chrome 2" }.ToValueList()).IsConnected(chrome));
        Assert.False(new LocalBrowserStatus(new[] { chrome }.ToValueList(), new[] { "Google Chrome Beta" }.ToValueList()).IsConnected(chrome));
        Assert.Equal("edge", LocalBrowserActions.BrowserIdOfProgId("MSEdgeHTM"));
        Assert.Equal("chrome-beta", LocalBrowserActions.BrowserIdOfProgId("ChromeBHTML.X"));
    }
}
