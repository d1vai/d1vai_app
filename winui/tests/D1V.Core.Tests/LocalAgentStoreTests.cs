using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Threading.Channels;
using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Core.Transport;
using D1V.Core.Workbench;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>Runs test bodies on a store thread, like Swift's @MainActor tests.</summary>
internal static class StoreTesting
{
    public static async Task OnUi(Func<SingleThreadDispatcher, Task> body)
    {
        using var ui = new SingleThreadDispatcher("test main");
        await ui.Run(() => body(ui));
    }

    /// <summary>Polls <paramref name="condition"/> on the calling (store) thread until it holds.</summary>
    public static async Task Eventually(Func<bool> condition, string message = "condition not met", double timeout = 5)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            if (clock.Elapsed.TotalSeconds > timeout) Assert.Fail(message);
            await Task.Delay(5);
        }
    }

    public static async Task Eventually(double timeout, string message, Func<bool> condition) => await Eventually(condition, message, timeout);

    public static int Messages(this LocalAgentStore store, string text, string sessionId) =>
        store.TranscriptItems(sessionId).Count(item => item.Kind is LocalTranscriptKind.Message m && m.Text == text);
}

/// <summary>The store over the scripted demo daemon: the same path the app takes in demo mode (LocalAgentStoreTests.swift).</summary>
public sealed class LocalAgentStoreTests
{
    private static (LocalAgentStore Store, DemoLocalDaemon Daemon) MakeStore(IUiDispatcher ui, double stepDelay = 0.01, double? titleDelay = null,
        bool supportsInbox = true)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(stepDelay), null, titleDelay is { } t ? TimeSpan.FromSeconds(t) : null, supportsInbox);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        return (store, daemon);
    }

    private static Task Eventually(Func<bool> condition, string message = "condition not met", double timeout = 5) =>
        StoreTesting.Eventually(condition, message, timeout);

    [Fact]
    public Task APreloadedPageOpensAtOnce() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.TranscriptState("ses_checkout").IsLoaded, "not loaded");
        await store.PreloadAsync("ses_docs");
        await Eventually(() => store.IsWarm("ses_docs"), "not preloaded");
        Assert.False(store.TranscriptStates.ContainsKey("ses_docs")); // no state until it is selected
        store.SelectedSessionId = "ses_docs";
        // The rows are there without a round trip.
        Assert.Equal(store.Session("ses_docs")!.LastSeq, store.TranscriptFor("ses_docs").LastSeq);
        await Eventually(() => store.TranscriptState("ses_docs").IsLoaded, "not opened");
        Assert.False(store.IsWarm("ses_docs"));
    });

    [Fact]
    public Task AFailedFirstReadOffersRetryAndIsReadOnTheNextConnection() => StoreTesting.OnUi(async ui =>
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.SelectedSessionId = "ses_checkout";
        var state = store.TranscriptState("ses_checkout");
        await Eventually(() => state.LoadError is not null, "no load error");
        Assert.False(state.IsLoaded);
        store.Connect(launchDaemon: false);
        await Eventually(() => state.IsLoaded, "not read after connecting");
        Assert.Null(state.LoadError);
        Assert.Equal(19, state.Transcript.LastSeq);
    });

    /// <summary>The composer asks for a folder's models while the store is already reading them: both get the list, not "failed".</summary>
    [Fact]
    public Task ASecondReadOfAModelListWaitsForTheOneUnderWay() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count > 0, "not connected");
        var folder = store.Session("ses_checkout")!.Cwd;
        var first = store.LoadCatalogAsync(folder, force: true);
        var second = store.LoadCatalogAsync(folder);
        Assert.NotNull(await second);
        Assert.NotNull(await first);
    });

    [Fact]
    public Task LoadsTheDemoScenario() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Sessions.Count == 5 && store.Tasks.Count == 6, "scenario not loaded");
        Assert.Equal(["ses_checkout", "ses_docs", "ses_explore", "ses_release", "ses_emails"], store.Sessions.Select(s => s.Id)); // most recently updated first
        Assert.Equal("ses_checkout", store.Session("ses_explore")?.ParentId);
        Assert.Equal(3, store.Sessions.Select(s => s.Folder).Distinct().Count()); // three project folders
        Assert.True(store.Sessions.All(s => s.Emoji is not null && s.Branch is not null));
        Assert.Equal(4, store.ActiveTaskCount);
        Assert.Equal("ses_checkout", store.SelectedSessionId); // the first session opens by itself
        await Eventually(() => store.TranscriptFor("ses_checkout").PendingApprovals.Count == 1, "history not replayed");
        var transcript = store.TranscriptFor("ses_checkout");
        Assert.Equal(19, transcript.LastSeq);
        Assert.Equal(4, transcript.Todo?.Items.Count);
        Assert.Contains(transcript.Items, item => item.IsFromSubagent);
        Assert.Equal("src/lib/**", transcript.PendingApprovals[0].Approval.GrantPattern);

        var groups = TaskBoardModel.Groups(store.Tasks, store.Sessions, TaskFilter.None, TaskGrouping.Session);
        Assert.Equal(["ses_checkout", "ses_docs"], groups.Select(g => g.SessionId));
        Assert.Equal(["task_build"], groups[0].Finished.Select(t => t.Id));
        Assert.Equal(["main", "explore#2"], store.Board["task_vitest"]?.Origin.AgentPath);
        store.Disconnect();
    });

    [Fact]
    public Task ApprovalPlaysThroughToARecap() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.TranscriptFor("ses_checkout").PendingApprovals.Count == 1);
        var approval = store.TranscriptFor("ses_checkout").PendingApprovals[0].Approval;
        store.Respond(approval, "ses_checkout", LocalDecision.AllowOnce);
        await Eventually(() => store.TranscriptFor("ses_checkout").LatestWrapUp is not null, "no recap");
        var transcript = store.TranscriptFor("ses_checkout");
        Assert.Empty(transcript.PendingApprovals);
        Assert.Equal(["Add the file", "Not now"], transcript.LatestWrapUp!.Actions);
        Assert.Equal("src/lib/components/PayButtons.svelte", transcript.Changes[0].Path);
        Assert.Empty(transcript.Live); // streamed text was replaced by the final event
        Assert.Equal(4, transcript.Todo?.CompletedCount);
        await Eventually(() => store.Board["task_explore"]?.State == LocalTaskState.Succeeded);
        await Eventually(() => store.Session("ses_checkout")?.State == LocalSessionState.Idle);
        store.Disconnect();
    });

    [Fact]
    public Task RejectingWithANoteLetsTheAgentContinueWithIt() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.TranscriptFor("ses_checkout").PendingApprovals.Count == 1);
        var approval = store.TranscriptFor("ses_checkout").PendingApprovals[0].Approval;
        store.Respond(approval, "ses_checkout", LocalDecision.Reject, feedback: "  Put it under the order summary instead ");
        await Eventually(() => store.TranscriptFor("ses_checkout").LatestWrapUp is not null, "no recap");
        var replies = store.TranscriptFor("ses_checkout").Items.Select(i => (i.Kind as LocalTranscriptKind.Assistant)?.Text).OfType<string>().ToList();
        Assert.Contains("“Put it under the order summary instead”", replies[^1]); // the daemon got the trimmed note
        store.Disconnect();
    });

    [Fact]
    public Task FeedbackOnlyGoesWithARejection() => StoreTesting.OnUi(async ui =>
    {
        // The note only goes with a rejection.
        var (store, daemon) = MakeStore(ui);
        await Eventually(() => store.TranscriptFor("ses_checkout").PendingApprovals.Count == 1);
        var approval = store.TranscriptFor("ses_checkout").PendingApprovals[0].Approval;
        store.Respond(approval, "ses_checkout", LocalDecision.AllowOnce, feedback: "ignored");
        await Eventually(() => daemon.ReceivedParams<LocalApprovalsRespondParams>(LocalMethod.ApprovalsRespond).Count == 1);
        Assert.Null(daemon.ReceivedParams<LocalApprovalsRespondParams>(LocalMethod.ApprovalsRespond)[0].Feedback);
        store.Disconnect();
    });

    [Fact]
    public Task DemoHasABackgroundResult() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.TranscriptFor("ses_checkout").LastSeq == 19);
        var results = store.TranscriptFor("ses_checkout").Items
            .Select(i => i.Kind is LocalTranscriptKind.Message m ? LocalBackgroundResult.Parse(m.Text) : null).OfType<LocalBackgroundResult>().ToList();
        Assert.Single(results);
        Assert.Equal("explore#1", results[0].Name);
        Assert.Equal("completed", results[0].Status);
        Assert.StartsWith("The shop pins", results[0].Body);
        store.Disconnect();
    });

    [Fact]
    public Task TaskActionsAndTail() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Tasks.Count == 6);
        store.StopTask("task_dev_shop");
        await Eventually(() => store.Board["task_dev_shop"]?.State == LocalTaskState.Stopped);
        Assert.Equal(3, store.ActiveTaskCount);
        store.RestartTask("task_dev_shop");
        await Eventually(() => store.Board["task_dev_shop"]?.State == LocalTaskState.Running);
        store.SetPinned(true, "task_dev_shop");
        await Eventually(() => store.Board["task_dev_shop"]?.Lifetime == LocalLifetime.Pinned);
        store.StopAllTasks("ses_docs");
        await Eventually(() => store.Board["task_dev_docs"]?.State == LocalTaskState.Stopped);

        var output = new TaskOutputBuffer();
        if (await store.TailAsync("task_build", null) is { } first) output.Append(first);
        Assert.Contains("built in", output.Text);
        if (await store.TailAsync("task_build", output.NextOffset) is { } next) output.Append(next);
        Assert.Single(output.Lines("built")); // reading from next_offset adds nothing twice
        store.Disconnect();
    });

    [Fact]
    public Task ReconnectDoesNotDuplicateTheTranscript() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui);
        await Eventually(() => store.TranscriptFor("ses_checkout").LastSeq == 19);
        var before = store.TranscriptFor("ses_checkout").Items.ToList();
        var opened = daemon.OpenedConnectionCount;
        daemon.DropConnections();
        // The store applies notifications once per frame, so a quick reconnect may never show
        // as disconnected there: wait for the new connection itself.
        await Eventually(() => daemon.OpenedConnectionCount > opened && store.Connection.IsConnected, "did not reconnect");
        store.Send("Keep going", "ses_checkout");
        await Eventually(() => store.TranscriptFor("ses_checkout").LastSeq > 18 && store.TranscriptFor("ses_checkout").RunningTurnId is null
            && store.Messages("Keep going", "ses_checkout") == 1, "reply not received");
        var after = store.TranscriptFor("ses_checkout").Items;
        Assert.Equal(before, after.Take(before.Count));
        Assert.Equal(1, store.Messages("Keep going", "ses_checkout"));
        store.Disconnect();
    });

    [Fact]
    public Task CreatingASessionSelectsIt() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        await store.CreateSessionAsync("/Users/avery/code/new-app");
        Assert.Equal(DemoLocalDaemon.PlaceholderTitle, store.SelectedSession?.Title); // the daemon names the session
        Assert.Equal(LocalTitleSource.Placeholder, store.SelectedSession?.TitleSource);
        Assert.Equal("/Users/avery/code/new-app", store.SelectedSession?.Folder);
        Assert.Equal(6, store.Sessions.Count);
        store.Disconnect();
    });

    [Fact]
    public Task NewSessionTitleGoesFromPlaceholderToGenerated() => StoreTesting.OnUi(async ui =>
    {
        // The heuristic title only shows until the generated one arrives: with a short delay a
        // busy machine could step over it between two polls, so it stays for a full second.
        var (store, _) = MakeStore(ui, titleDelay: 1.5);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        await store.CreateSessionAsync("/Users/avery/code/new-app");
        var id = store.SelectedSessionId;
        await Eventually(() => store.SelectedSession?.Title == "Work in new-app", "no heuristic title");
        Assert.Equal(LocalTitleSource.Auto, store.SelectedSession?.TitleSource);
        await Eventually(() => store.SelectedSession?.Title == "Get new-app running", "no generated title", timeout: 6);
        Assert.Equal("🚀", store.SelectedSession?.Emoji);
        Assert.Equal(id, store.SelectedSessionId);
        store.Disconnect();
    });

    [Fact]
    public Task RenameMakesTheTitleTheUsersAndStopsRegeneration() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, titleDelay: 0.3);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        await store.CreateSessionAsync("/Users/avery/code/new-app");
        Assert.True(daemon.PendingRetitles > 0, "the daemon did not plan a generated title"); // otherwise the wait below proves nothing
        var id = store.SelectedSessionId ?? throw new Xunit.Sdk.XunitException("no session");
        store.Rename(id, "  My own title  ");
        Assert.Equal("My own title", store.Session(id)?.Title); // shown at once
        Assert.Equal(LocalTitleSource.User, store.Session(id)?.TitleSource);
        store.SetEmoji(id, "🐛");
        Assert.Equal("🐛", store.Session(id)?.Emoji);
        // Past the generated title's time (every planned title has had its turn), and read back
        // from the daemon: it kept the user's title.
        await Eventually(() => daemon.PendingRetitles == 0, "generated titles still pending");
        await store.ReloadAsync();
        Assert.Equal("My own title", store.Session(id)?.Title);
        Assert.Equal(LocalTitleSource.User, store.Session(id)?.TitleSource);
        Assert.Equal("🐛", store.Session(id)?.Emoji);
        store.Rename(id, "   ");
        Assert.Equal("My own title", store.Session(id)?.Title); // an empty title is ignored
        store.Disconnect();
    });

    [Fact]
    public Task FirstMessageRetitlesASessionTheUserHasNotNamed() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, titleDelay: 0.2);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        store.Send("fix the crash on launch please", "ses_emails");
        await Eventually(() => store.Session("ses_emails")?.Title == "Fix the crash on launch", "no generated title");
        Assert.Equal("🐛", store.Session("ses_emails")?.Emoji);
        // A session the user named keeps its title.
        store.Send("Another first message", "ses_docs");
        // The daemon has handled the message (a generated title would be planned by now) and every
        // planned title has had its turn; then the daemon's copy is read back.
        await Eventually(() => daemon.ReceivedParams<LocalSessionsSendParams>(LocalMethod.SessionsSend).Any(p => p.SessionId == "ses_docs"), "not sent");
        await Eventually(() => daemon.PendingRetitles == 0, "generated titles still pending");
        await store.ReloadAsync();
        Assert.Equal("Fix docs links", store.Session("ses_docs")?.Title);
        store.Disconnect();
    });

    [Fact]
    public Task DefaultFolderAndTaskCountsPerSession() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Sessions.Count == 5 && store.Tasks.Count == 6);
        Assert.Equal(3, store.ActiveTaskCountBySession["ses_checkout"]);
        Assert.Equal(1, store.ActiveTaskCountBySession["ses_docs"]);
        Assert.False(store.ActiveTaskCountBySession.ContainsKey("ses_release"));
        store.SelectedSessionId = "ses_release";
        Assert.Equal("/Users/avery/code/bloom-cli", store.DefaultFolder);
        store.Disconnect();
    });

    /// <summary>
    /// A stale <c>session.changed</c> (the echo of an earlier <c>sessions.update</c>) arriving after a
    /// newer local change must not put the earlier values back on screen.
    /// </summary>
    [Fact]
    public Task StaleSessionEchoDoesNotUndoANewerLocalChange() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var gate = new UpdateGate(daemon);
        var store = LocalAgentStore.Scripted(gate.Connect, ui);
        store.Connect(launchDaemon: false);
        await Eventually(() => store.Connection.IsConnected && store.Session("ses_docs") is not null);
        var original = store.Session("ses_docs")!;
        var shown = new List<LocalSessionInfo>();
        void Look() { if (store.Session("ses_docs") is { } session) shown.Add(session); }

        // Two changes in a row; neither request has an answer yet.
        store.SetModel("ses_docs", new LocalModelChoice("openrouter", "qwen/qwen3-coder"));
        store.SetModel("ses_docs", new LocalModelChoice("openrouter", "openai/gpt-5.1", LocalEffort.Medium));
        await Eventually(() => gate.Held.Count == 2, "updates not sent");
        Look();

        // The first update's echo arrives after the second change.
        var echo1 = original with { Provider = "openrouter", Model = "qwen/qwen3-coder", UpdatedAt = original.UpdatedAt + 1 };
        store.Apply(new LocalNotification.SessionChanged(echo1));
        Look();
        gate.Answer(0);
        await Eventually(() => store.SettledUpdates == 1, "first reply not handled");
        Look();

        var echo2 = echo1 with { Model = "openai/gpt-5.1", Effort = LocalEffort.Medium, UpdatedAt = echo1.UpdatedAt + 1 };
        store.Apply(new LocalNotification.SessionChanged(echo2));
        gate.Answer(1);
        await Eventually(() => store.SettledUpdates == 2, "second reply not handled");
        Look();
        Assert.NotEmpty(shown);
        foreach (var session in shown)
        {
            Assert.Equal("openrouter", session.Provider);
            Assert.Equal("openai/gpt-5.1", session.Model); // the stale echo put the earlier model back
            Assert.Equal(LocalEffort.Medium, session.Effort);
        }

        // Settled: the daemon decides again.
        var later = echo2 with { Model = "deepseek-v3.2", Provider = null, UpdatedAt = echo2.UpdatedAt + 1 };
        store.Apply(new LocalNotification.SessionChanged(later));
        Assert.Equal("deepseek-v3.2", store.Session("ses_docs")?.Model);

        // A failed update goes back to the daemon's value; other fields the daemon changed meanwhile stay.
        store.SetPreset("ses_docs", LocalPermissionPreset.ReadOnly);
        Assert.Equal(LocalPermissionPreset.ReadOnly, store.Session("ses_docs")?.Preset); // shown at once
        await Eventually(() => gate.Held.Count == 3, "update not sent");
        var renamed = later with { Title = "Docs links, renamed elsewhere", UpdatedAt = later.UpdatedAt + 1 };
        store.Apply(new LocalNotification.SessionChanged(renamed));
        Assert.Equal(LocalPermissionPreset.ReadOnly, store.Session("ses_docs")?.Preset); // still pending
        Assert.Equal("Docs links, renamed elsewhere", store.Session("ses_docs")?.Title);
        gate.Answer(2, failing: "preset rejected");
        await Eventually(() => store.Session("ses_docs")?.Preset == original.Preset, "not rolled back");
        Assert.Equal("Docs links, renamed elsewhere", store.Session("ses_docs")?.Title);
        Assert.Equal("preset rejected", store.LastError);
        store.Disconnect();
    });

    // MARK: Pending messages

    [Fact]
    public Task AQueuedMessageShowsAsPendingThenRunsAfterTheTurnWithoutShowingTwice() => StoreTesting.OnUi(async ui =>
    {
        // Slow steps, so the turn is still running while the message is queued.
        var (store, _) = MakeStore(ui, stepDelay: 0.08);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        const string id = DemoLocalDaemon.EmailsSession;
        store.Open(id);
        store.Send("Look at the crash", id);
        await Eventually(() => store.Session(id)?.State == LocalSessionState.Running, "no turn");
        store.Send("Then add a test", id, LocalDelivery.Queue);
        await Eventually(() => store.PendingMessagesFor(id).Select(p => p.Text).SequenceEqual(["Then add a test"]), "not shown as pending");
        Assert.Equal(LocalDelivery.Queue, store.PendingMessagesFor(id)[0].Delivery);
        Assert.Equal(0, store.Messages("Then add a test", id)); // not sent yet
        // Until the next turn takes it, it is pending or sent, never both.
        var both = false;
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed.TotalSeconds < 8 && store.Messages("Then add a test", id) == 0)
        {
            await Task.Delay(2);
            if (store.PendingMessagesFor(id).Count > 0 && store.Messages("Then add a test", id) > 0) both = true;
        }
        if (store.PendingMessagesFor(id).Count > 0 && store.Messages("Then add a test", id) > 0) both = true;
        Assert.False(both, "the pending row and the sent message showed together");
        Assert.Equal(1, store.Messages("Then add a test", id));
        Assert.Empty(store.PendingMessagesFor(id));
        Assert.Null(store.LastError);
        store.Disconnect();
    });

    [Fact]
    public Task CancelGivesTheMessageBackAndItNeverRuns() => StoreTesting.OnUi(async ui =>
    {
        var (store, _) = MakeStore(ui);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        // The release session's turn keeps running in the demo.
        const string id = DemoLocalDaemon.ReleaseSession;
        store.Open(id);
        store.Send("Draft the notes in French", id, LocalDelivery.Queue);
        await Eventually(() => store.PendingMessagesFor(id).Count == 1);
        var pending = store.PendingMessagesFor(id)[0];
        var outcome = await store.CancelPendingAsync(pending.Id, id);
        var cancelled = Assert.IsType<LocalPendingOutcome.Done>(outcome).Entry;
        Assert.Equal("Draft the notes in French", cancelled.Text);
        Assert.Empty(store.PendingMessagesFor(id)); // gone at once
        var again = await store.CancelPendingAsync(pending.Id, id);
        Assert.Equal(LocalPendingOutcome.Sent, again); // a second cancel is too late

        // Back into the composer: into an empty field as is, before a started draft otherwise.
        var composer = new ComposerCenter().State(id, store);
        composer.RestoreCancelled(cancelled);
        Assert.Equal("Draft the notes in French", composer.Exported.Text);
        composer.SetPlainText("and keep it short");
        composer.RestoreCancelled(cancelled);
        Assert.Equal("Draft the notes in French\n\nand keep it short", composer.Exported.Text);
        composer.Clear();
        Assert.Equal(0, store.Messages("Draft the notes in French", id));
        store.Disconnect();
    });

    [Fact]
    public Task SendNowTurnsAQueuedMessageIntoOneTheTurnReads() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        const string id = DemoLocalDaemon.ReleaseSession;
        store.Open(id);
        store.Send("Bump the version too", id, LocalDelivery.Queue);
        await Eventually(() => store.PendingMessagesFor(id).Count == 1);
        var pending = store.PendingMessagesFor(id)[0];
        Assert.True(store.IsWorking(id)); // Send now is offered
        var promoted = Assert.IsType<LocalPendingOutcome.Done>(await store.PromotePendingAsync(pending.Id, id)).Entry;
        Assert.Equal(LocalDelivery.Steer, promoted.Delivery);
        Assert.Equal([pending.Id], daemon.ReceivedParams<LocalInboxItemRef>(LocalMethod.InboxPromote).Select(r => r.Id));
        await Eventually(() => store.Messages("Bump the version too", id) == 1, "not read by the turn");
        await Eventually(() => store.PendingMessagesFor(id).Count == 0);
        var late = await store.PromotePendingAsync(pending.Id, id);
        Assert.Equal(LocalPendingOutcome.Sent, late);
        store.Disconnect();
    });

    [Fact]
    public Task AnOlderDaemonShowsNoPendingRowsAndNoError() => StoreTesting.OnUi(async ui =>
    {
        var (store, daemon) = MakeStore(ui, supportsInbox: false);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5);
        const string id = DemoLocalDaemon.ReleaseSession;
        store.Open(id);
        await Eventually(() => daemon.ReceivedParams<LocalSessionRef>(LocalMethod.InboxList).Count > 0, "inbox.list not tried");
        await Eventually(() => !store.InboxSupported);
        store.Send("Anything", id, LocalDelivery.Queue);
        await Eventually(() => store.Messages("Anything", id) == 1);
        Assert.Empty(store.PendingMessages);
        Assert.Null(store.LastError);
        store.Disconnect();
    });

    private static LocalSessionInfo Session(string id, LocalSessionState state) => new()
    {
        Id = id, Title = "T", Cwd = "/x", State = state, Preset = LocalPermissionPreset.Ask, Engine = LocalEngine.Native, Model = "m", Color = 4,
        LastSeq = 0, CreatedAt = 1, UpdatedAt = 2,
    };

    [Fact]
    public Task PendingRowsDoNotFlashForAnIdleSessionAndLeaveWithTheirMessage() => StoreTesting.OnUi(async ui =>
    {
        var clock = new ManualTimeProvider();
        var store = LocalAgentStore.Scripted(() => new ScriptedLocalTransport(), ui, new LocalAgentStoreTiming { Time = clock });
        store.Apply(new LocalNotification.SessionChanged(Session("idle", LocalSessionState.Idle)));
        store.Apply(new LocalNotification.SessionChanged(Session("busy", LocalSessionState.Running)));
        var item = new LocalInboxEntry { Id = "inb_1", Text = "next", CreatedAt = 100 };

        // An idle session takes a message at once: it does not show as pending first…
        store.Apply(new LocalNotification.InboxChanged(new LocalInboxChanged("idle", [item])));
        Assert.Empty(store.PendingMessagesFor("idle"));
        store.Apply(new LocalNotification.Event(new LocalEvent("idle", 1, 120, new LocalEventBody.Message(LocalMessageSource.User, "next"))));
        store.Apply(new LocalNotification.InboxChanged(new LocalInboxChanged("idle", [])));
        // Past the reveal delay on the test's clock; the delayed check has run, and showed nothing.
        clock.Advance(LocalAgentStoreTiming.Default.PendingRevealDelay + TimeSpan.FromMilliseconds(150));
        await Eventually(() => store.RevealChecks == 1, "the delayed check did not run");
        Assert.Empty(store.PendingMessagesFor("idle"));
        // …but one it does not take shows after a moment.
        store.Apply(new LocalNotification.InboxChanged(new LocalInboxChanged("idle", [item])));
        Assert.Empty(store.PendingMessagesFor("idle")); // not at once
        clock.Advance(LocalAgentStoreTiming.Default.PendingRevealDelay);
        await Eventually(() => store.PendingMessagesFor("idle").SequenceEqual([item]), "held message not shown");

        // While working, at once; the message event removes it before `inbox.changed` does.
        var system = new LocalInboxEntry { Id = "inb_s", Text = "<note>", Source = LocalMessageSource.System, CreatedAt = 100 };
        store.Apply(new LocalNotification.InboxChanged(new LocalInboxChanged("busy", [item, system])));
        Assert.Equal([item], store.PendingMessagesFor("busy")); // only the user's messages
        // A replayed older message with the same text is not this one.
        store.Apply(new LocalNotification.Event(new LocalEvent("busy", 1, 50, new LocalEventBody.Message(LocalMessageSource.User, "next"))));
        Assert.Equal([item], store.PendingMessagesFor("busy"));
        store.Apply(new LocalNotification.Event(new LocalEvent("busy", 2, 150, new LocalEventBody.Message(LocalMessageSource.User, "next"))));
        Assert.Empty(store.PendingMessagesFor("busy"));
        Assert.Equal(2, store.TranscriptItems("busy").Count);
    });

    [Fact]
    public Task AppliesNotificationsDirectly() => StoreTesting.OnUi(ui =>
    {
        var store = LocalAgentStore.Scripted(() => new ScriptedLocalTransport(), ui);
        var task = new LocalTaskInfo { Id = "k", Kind = LocalTaskKind.Shell, Title = "t", Origin = new LocalOrigin("s"), State = LocalTaskState.Running, CreatedAt = 0 };
        store.Apply(new LocalNotification.TaskChanged(task));
        store.Apply(new LocalNotification.Event(new LocalEvent("s", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi"))));
        store.Apply(new LocalNotification.Event(new LocalEvent("s", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi"))));
        store.Apply(new LocalNotification.StreamDelta(new LocalStreamDelta("s", "t1", "x")));
        store.Apply(new LocalNotification.Unknown("later"));
        Assert.Equal(1, store.ActiveTaskCount);
        Assert.Single(store.TranscriptFor("s").Items);
        Assert.Equal("x", store.TranscriptFor("s").Live[0].Text);
        return Task.CompletedTask;
    });

    // MARK: Windows additions: batching and change notification

    [Fact]
    public Task ABatchRaisesEachPropertyOnceAndTranscriptStatesOnce() => StoreTesting.OnUi(ui =>
    {
        var store = LocalAgentStore.Scripted(() => new ScriptedLocalTransport(), ui);
        var state = store.TranscriptState("s");
        var raised = new List<string>();
        store.PropertyChanged += (_, e) => raised.Add(e.PropertyName!);
        var eventsChanged = 0;
        var liveChanged = 0;
        state.EventsChanged += (_, _) => eventsChanged++;
        state.LiveChanged += (_, _) => liveChanged++;
        var batch = new List<LocalNotification>();
        for (var i = 0; i < 50; i++)
        {
            batch.Add(new LocalNotification.TaskChanged(new LocalTaskInfo
            {
                Id = $"k{i}", Kind = LocalTaskKind.Shell, Title = "t", Origin = new LocalOrigin("s"), State = LocalTaskState.Running, CreatedAt = 0,
            }));
            batch.Add(new LocalNotification.StreamDelta(new LocalStreamDelta("s", "t1", "x")));
        }
        batch.Add(new LocalNotification.Event(new LocalEvent("s", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi"))));
        store.Apply(batch);
        Assert.Equal(50, store.ActiveTaskCount);
        Assert.Single(raised, name => name == nameof(LocalAgentStore.ActiveTaskCount));
        Assert.Single(raised, name => name == nameof(LocalAgentStore.Tasks));
        Assert.Equal(1, eventsChanged);
        Assert.Equal(1, liveChanged);
        return Task.CompletedTask;
    });

    [Fact]
    public void MessagesForFailures()
    {
        using var _ = Localization.L.Use("en");
        Assert.Equal("The local agent is not connected.", LocalAgentStore.Message(LocalClientException.NotConnected()));
        Assert.Equal("The local agent is not connected.", LocalAgentStore.Message(LocalClientException.Disconnected()));
        Assert.Equal("The local agent did not answer in time.", LocalAgentStore.Message(LocalClientException.TimedOut("tasks.stop")));
        Assert.Equal("nope", LocalAgentStore.Message(LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.Conflict, "nope"))));
    }
}

/// <summary>
/// Passes every request to the demo daemon except <c>sessions.update</c>, which it holds until the
/// test answers it. Held updates never reach the daemon, so it sends no <c>session.changed</c> for
/// them either: the test delivers those itself, in the order it wants.
/// </summary>
internal sealed class UpdateGate(DemoLocalDaemon daemon)
{
    private readonly object _lock = new();
    private readonly List<long> _requests = [];
    private int _answers;
    private GateTransport? _transport;

    public IReadOnlyList<long> Held { get { lock (_lock) return _requests.ToArray(); } }
    public int Answered { get { lock (_lock) return _answers; } }

    public ILocalTransport Connect()
    {
        var transport = new GateTransport(daemon.Connect(), this);
        lock (_lock) _transport = transport;
        return transport;
    }

    public void Hold(long id) { lock (_lock) _requests.Add(id); }

    public void Answer(int index, string? failing = null)
    {
        long id;
        GateTransport? transport;
        lock (_lock)
        {
            id = _requests[index];
            transport = _transport;
            _answers++;
        }
        var line = failing is null
            ? LocalFrameEncoder.Response(id, LocalEmpty.Instance)
            : LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(LocalErrorCode.Internal, failing));
        transport?.Inject(line);
    }
}

internal sealed class GateTransport : ILocalTransport
{
    private readonly ScriptedLocalTransport _inner;
    private readonly UpdateGate _gate;
    private readonly Channel<string> _lines = Channel.CreateUnbounded<string>();

    public GateTransport(ScriptedLocalTransport inner, UpdateGate gate)
    {
        _inner = inner;
        _gate = gate;
        _ = Task.Run(async () =>
        {
            try
            {
                await foreach (var line in inner.ReadLinesAsync()) _lines.Writer.TryWrite(line);
                _lines.Writer.TryComplete();
            }
            catch (Exception e)
            {
                _lines.Writer.TryComplete(e);
            }
        });
    }

    public void Inject(string line) => _lines.Writer.TryWrite(line);

    public Task SendAsync(string line, CancellationToken cancellationToken = default)
    {
        try
        {
            var frame = LocalFrame.Classify(line);
            if (frame.Kind == LocalFrameKind.Request && frame.Method == LocalMethod.SessionsUpdate)
            {
                _gate.Hold(frame.Id);
                return Task.CompletedTask;
            }
        }
        catch (Exception) { }
        return _inner.SendAsync(line, cancellationToken);
    }

    public async IAsyncEnumerable<string> ReadLinesAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        while (await _lines.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false))
            while (_lines.Reader.TryRead(out var line)) yield return line;
    }

    public void Close() => _inner.Close();
}
