using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Store;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>"Is this session working" has one answer: the header's, the composer's and the rows' must not part.</summary>
public sealed class SessionWorkingTests
{
    private const string Id = DemoLocalDaemon.DocsSession;

    /// <summary>The store over the demo daemon with one session mid-turn, and what its composer last drew.</summary>
    private sealed class Scene : IDisposable
    {
        public readonly DemoLocalDaemon Daemon = new(TimeSpan.FromSeconds(0.01));
        public LocalAgentStore Store = null!;
        public ComposerSessionState Composer = null!;
        /// <summary>IsTurnRunning as of the last notification ConversationComposerView redraws its buttons on.</summary>
        public bool Drawn;

        public async Task StartAsync(SingleThreadDispatcher ui)
        {
            Store = LocalAgentStore.Scripted(Daemon.Connect, ui);
            Store.Connect(launchDaemon: false);
            await StoreTesting.Eventually(() => Store.Connection.IsConnected && Store.Sessions.Count == 5, "not connected");
            Store.Open(Id);
            await StoreTesting.Eventually(() => Store.TranscriptItems(Id).Count > 0, "transcript did not load");
            Composer = new ComposerCenter().State(Id, Store);
            Composer.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName is nameof(ComposerSessionState.CanSend) or nameof(ComposerSessionState.IsEmpty)) Drawn = Composer.IsTurnRunning;
            };
            Store.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName is nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.Connection)) Drawn = Composer.IsTurnRunning;
            };
        }

        public async Task RunTurnAsync()
        {
            Daemon.EmitForTests(Id, new LocalEventBody.Message(LocalMessageSource.User, "restart test please"));
            Daemon.EmitForTests(Id, new LocalEventBody.TurnStarted("t_dead"));
            Daemon.SetStateForTests(Id, LocalSessionState.Running);
            Daemon.DeltaForTests(Id, "t_dead", "Restart answer:");
            await StoreTesting.Eventually(() => Store.RunningTurnIdOf(Id) == "t_dead" && Drawn, "the turn did not start");
        }

        public void Dispose()
        {
            Store.Disconnect();
            Daemon.Dispose();
        }
    }

    [Fact]
    public Task AfterADaemonRestartNothingSaysWorking() => StoreTesting.OnUi(async ui =>
    {
        using var scene = new Scene();
        await scene.StartAsync(ui);
        await scene.RunTurnAsync();

        scene.Daemon.RestartMidTurnForTests(Id);

        await StoreTesting.Eventually(() => scene.Store.TranscriptFor(Id).InterruptedTurn is not null, "the turn was not ended");
        await Task.Delay(150);
        Assert.Equal(LocalSessionState.Interrupted, scene.Store.Session(Id)!.State);
        Assert.False(scene.Store.IsWorking(Id));
        Assert.False(scene.Composer.IsTurnRunning);
        Assert.False(scene.Drawn, "the composer still shows Stop and the steer placeholder");
    });

    /// <summary>What the daemon does at its next start: the unfinished tool calls are closed in the log, no turn_finished.</summary>
    [Fact]
    public Task ARestartClosesTheDeadTurnsQuestionAndKeepsNoStopButton() => StoreTesting.OnUi(async ui =>
    {
        using var scene = new Scene();
        await scene.StartAsync(ui);
        await scene.RunTurnAsync();
        var approval = new LocalApproval("apr_dead", "c1", "shell", "rm build", "rm build");
        scene.Daemon.EmitForTests(Id, new LocalEventBody.ApprovalRequested("t_dead", approval));
        scene.Daemon.SetStateForTests(Id, LocalSessionState.Waiting);
        await StoreTesting.Eventually(() => scene.Store.TranscriptFor(Id).PendingApprovals.Count == 1, "no question");
        var changes = new List<bool>();
        scene.Store.WorkingChanged += id => { if (id == Id) changes.Add(scene.Store.IsWorking(Id)); };

        scene.Daemon.RestartMidTurnForTests(Id);

        await StoreTesting.Eventually(() => scene.Store.TranscriptFor(Id).InterruptedTurn is not null && !scene.Drawn, "still working");
        Assert.Empty(scene.Store.TranscriptFor(Id).PendingApprovals);
        Assert.Empty(scene.Store.TranscriptState(Id).PendingApprovals);
        Assert.False(scene.Composer.IsTurnRunning);
        Assert.Equal([false], changes);
    });

    [Fact]
    public Task AReconnectWithTheTurnStillRunningStaysWorking() => StoreTesting.OnUi(async ui =>
    {
        using var scene = new Scene();
        await scene.StartAsync(ui);
        await scene.RunTurnAsync();
        var drops = 0;
        scene.Store.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(LocalAgentStore.Connection) && !scene.Store.Connection.IsConnected) drops++; };

        scene.Daemon.DropConnections();

        await StoreTesting.Eventually(() => drops > 0 && scene.Store.Connection.IsConnected, "did not reconnect");
        await Task.Delay(200);
        Assert.True(scene.Store.IsWorking(Id));
        Assert.True(scene.Composer.IsTurnRunning);
        Assert.True(scene.Drawn);
        Assert.Null(scene.Store.TranscriptFor(Id).InterruptedTurn);
    });

    [Fact]
    public Task ATurnThatStartedWhileDisconnectedIsWorking() => StoreTesting.OnUi(async ui =>
    {
        using var scene = new Scene();
        await scene.StartAsync(ui);
        Assert.False(scene.Store.IsWorking(Id));

        scene.Daemon.DropConnections();
        scene.Daemon.EmitForTests(Id, new LocalEventBody.TurnStarted("t_away"));
        scene.Daemon.SetStateForTests(Id, LocalSessionState.Running);

        await StoreTesting.Eventually(() => scene.Store.RunningTurnIdOf(Id) == "t_away" && scene.Drawn, "the turn is not shown");
        Assert.True(scene.Store.IsWorking(Id));
    });

    /// <summary>The daemon's state wins only when it knows at least as much as the transcript.</summary>
    [Theory]
    [InlineData(2, false)]
    [InlineData(1, true)]
    public Task AStoppedSessionOverridesATurnOnlyWhenItIsNoOlder(long sessionSeq, bool working) => StoreTesting.OnUi(ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Apply(new LocalNotification.SessionChanged(new LocalSessionInfo { Id = "s", Title = "s", Cwd = "/s", Model = "m", State = LocalSessionState.Interrupted, LastSeq = sessionSeq }));
        store.Apply(new LocalNotification.Event(new LocalEvent("s", 1, 1, new LocalEventBody.Message(LocalMessageSource.User, "go"))));
        store.Apply(new LocalNotification.Event(new LocalEvent("s", 2, 2, new LocalEventBody.TurnStarted("t"))));
        Assert.Equal(working, store.IsWorking("s"));
        Assert.Equal(working, store.RunningTurn("s"));
        return Task.CompletedTask;
    });

    [Fact]
    public void AFailedTurnThatNewerTurnsFollowOffersNoRetry()
    {
        var failed = new[] { T.Ev(1, T.Msg("offline retry please")), T.Ev(2, T.Start("t1")), T.Ev(3, T.Finish("t1", outcome: LocalTurnOutcome.Failed)) };
        var items = T.Reduce(failed).Items;
        Assert.Equal("offline retry please", D1V.Core.Transcript.LocalTranscript.RetryMessage(items, items.Count - 1));
        // The newer turn died with the daemon: it has a message and no end of its own.
        var later = T.Reduce([.. failed, T.Ev(4, T.Msg("restart test please")), T.Ev(5, T.Start("t2"))]).Items;
        Assert.Null(D1V.Core.Transcript.LocalTranscript.RetryMessage(later, items.Count - 1));
    }
}
