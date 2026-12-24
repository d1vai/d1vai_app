using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Workbench.Conversation;

namespace D1V.Workbench.Tests;

public class ConversationRound2Tests
{
    [Theory]
    [InlineData("succeeded with exit code 0 after 0.1s", false, "“Build” finished")]
    [InlineData("was stopped after 3s", false, "“Build” was stopped")]
    [InlineData("failed with exit code 1 after 3m 5s", true, "“Build” failed (exit code 1)")]
    [InlineData("failed", true, "“Build” failed")]
    [InlineData("timed out after 10m", true, "“Build” timed out")]
    [InlineData("was lost when the service restarted", true, "Lost track of “Build”")]
    public void ABackgroundTaskIsNamedWithHowItEnded(string status, bool failed, string expected) =>
        Assert.Equal(expected, TaskOutcome.Phrase("Build", status, failed));

    [Fact]
    public void ANoteWithoutANameStaysAsItWas() => Assert.Null(TaskOutcome.Phrase(null, "succeeded", false));

    [Fact]
    public void TheNameReplacesTheUnnamedPartOfTheSummary()
    {
        Assert.Equal("“Build” finished", TaskOutcome.Name("A background task ended", "a background task ended", "“Build” finished"));
        Assert.Equal("Read a, “Build” finished", TaskOutcome.Name("Read a, a background task ended", "a background task ended", "“Build” finished"));
    }

    [Fact]
    public void RowsOverlapSoTheGapsReadEven()
    {
        Assert.Equal((0, 0), TranscriptLayout.RowOverlap(false, false, false, false));
        Assert.Equal((-8, -4), TranscriptLayout.RowOverlap(true, true, false, false));
        Assert.Equal((-4, -4), TranscriptLayout.RowOverlap(false, true, false, false));
        Assert.Equal((-12, 0), TranscriptLayout.RowOverlap(false, false, true, false));
        Assert.Equal((0, -10), TranscriptLayout.RowOverlap(false, false, false, true));
    }

    /// <summary>A turn that died with the daemon: the page hears it from the store's WorkingChanged.</summary>
    [Fact]
    public Task ARestartMidTurnTellsThePageItNoLongerWorks() => ConversationFixture.OnUi(async ui =>
    {
        using var f = await ConversationFixture.StartAsync(ui);
        var id = DemoLocalDaemon.DocsSession;
        using var model = await f.OpenAsync(id);
        var seen = new List<bool>();
        f.Daemon.SetStateForTests(id, LocalSessionState.Running);
        f.Daemon.EmitForTests(id, new LocalEventBody.Message(LocalMessageSource.User, "restart test please"));
        f.Daemon.EmitForTests(id, new LocalEventBody.TurnStarted("t_dead"));
        f.Daemon.DeltaForTests(id, "t_dead", "Restart answer:");
        await ConversationFixture.Eventually(() => model.IsWorking && model.Rows.Any(s => s.Row is LiveTextRow), "the turn did not start");
        model.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(ConversationViewModel.IsWorking)) seen.Add(model.IsWorking); };

        f.Daemon.RestartMidTurnForTests(id);

        await ConversationFixture.Eventually(() => seen.Count > 0 && !seen[^1] && !model.Rows.Any(s => s.Row is LiveTextRow), "the page still says working");
        Assert.False(model.IsWorking);
    });
}
