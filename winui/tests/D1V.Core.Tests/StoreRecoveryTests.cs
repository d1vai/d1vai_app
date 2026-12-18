using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>
/// Regression (M5): an exception in the reducer left a session half-applied, and the app only marked
/// the exception handled. Now the store empties that session and reads it again with events.list,
/// and says so (TranscriptFailed), so the app shows its "Something went wrong" bar.
/// </summary>
public sealed class StoreRecoveryTests
{
    [Fact]
    public Task AReducerFailureRebuildsTheSessionFromTheDaemon() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        var id = DemoLocalDaemon.DocsSession;
        store.Open(id);
        await StoreTesting.Eventually(() => store.TranscriptItems(id).Count > 0, "transcript did not load");
        await Task.Delay(100);
        var loaded = store.TranscriptFor(id).LastSeq;

        var failures = new List<(string Session, Exception Error)>();
        store.TranscriptFailed += (session, error) => failures.Add((session, error));
        var state = store.TranscriptState(id);
        var faults = 1;
        // The first new event fails in the reducer, once (as a bug that a fresh read does not hit).
        state.FaultForTests = e => e.Seq > loaded && faults-- > 0;
        var resets = 0;
        state.EventsChanged += (_, _) => { if (state.Items.Count == 0) resets++; };

        store.Send("recover please", id);
        await StoreTesting.Eventually(() => failures.Count == 1, "no failure reported");
        Assert.Equal(id, failures[0].Session);
        Assert.True(StoreFailure.IsFromStore(failures[0].Error));

        // Rebuilt from events.list: the history and the new message, each row once, in order.
        await StoreTesting.Eventually(() => store.UserMessages(id).Contains("recover please"), "the new message did not come back");
        var items = store.TranscriptItems(id);
        Assert.True(store.TranscriptFor(id).LastSeq > loaded);
        Assert.Equal(items.Select(i => i.Seq).Distinct().Count(), items.Count);
        Assert.Equal(items.Select(i => i.Seq).Order(), items.Select(i => i.Seq));
        Assert.Single(store.UserMessages(id), m => m == "recover please");
        Assert.False(store.TranscriptFor(id).HasGap);
        Assert.True(resets >= 1, "the half-applied rows were not dropped first");
        // The other sessions were not touched.
        Assert.Single(failures);
        store.Disconnect();
    });

    [Fact]
    public Task RebuildIsTheSameAsTheFirstLoad() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        var id = DemoLocalDaemon.CheckoutSession;
        store.Open(id);
        await StoreTesting.Eventually(() => store.TranscriptItems(id).Count > 0, "transcript did not load");
        await Task.Delay(100);
        var before = store.TranscriptFor(id).Clone();

        await store.RebuildTranscriptAsync(id);

        var after = store.TranscriptFor(id);
        Assert.Equal(before.LastSeq, after.LastSeq);
        Assert.Equal(before.Items, after.Items);
        Assert.Equal(before.PendingApprovals, after.PendingApprovals);
        store.Disconnect();
    });

    [Fact]
    public void FailuresAreTracedToTheStoreOrTheReducer()
    {
        Exception Throw(Action action)
        {
            try { action(); }
            catch (Exception e) { return e; }
            throw new InvalidOperationException("did not throw");
        }

        // Thrown inside the reducer (a transcript of another session given an event it rejects is
        // not an error, so use a reducer entry point that throws on bad input).
        var fromReducer = Throw(() => new LocalTranscript("s").Apply((IEnumerable<LocalEvent>)null!));
        Assert.True(StoreFailure.IsFromStore(fromReducer));
        Assert.True(StoreFailure.IsFromStore(new AggregateException(fromReducer)));
        var elsewhere = Throw(() => throw new InvalidOperationException("view code"));
        Assert.False(StoreFailure.IsFromStore(elsewhere));
        Assert.False(StoreFailure.IsFromStore(new InvalidOperationException("never thrown")));
    }
}
