using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Core.Localization;

namespace D1V.Core.Tests;

/// <summary>File restore on rewind, importing conversations and scheduled tasks, over the demo daemon.</summary>
public class RewindImportScheduleTests
{
    private static readonly LocalFileRestoreReport Report = new(
        [new LocalFileRestore("/Users/avery/code/bloom-shop/a.ts", LocalFileRestoreAction.Restore),
            new LocalFileRestore("/Users/avery/code/bloom-shop/new.ts", LocalFileRestoreAction.Delete)],
        [new LocalFileSkip("/etc/hosts", LocalFileSkipReason.OutsideRoot)], ShellCommands: 2);

    private static async Task<LocalAgentStore> Connected(DemoLocalDaemon daemon, IUiDispatcher ui)
    {
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await StoreTesting.Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        return store;
    }

    private static T Round<T>(T value) where T : IWire<T>
    {
        var json = Wire.Write(value.Write);
        using var document = System.Text.Json.JsonDocument.Parse(json);
        return T.Read(document.RootElement);
    }

    [Fact]
    public void WireShapes()
    {
        Assert.Equal("""{"session_id":"s","through_seq":3}""", Wire.Write(new LocalSessionsRewindParams("s", 3).Write));
        Assert.Equal("""{"session_id":"s","through_seq":3,"restore":"both"}""",
            Wire.Write(new LocalSessionsRewindParams("s", 3, LocalRewindScope.Both).Write));
        Assert.Equal(Report, Round(Report));
        var spec = new LocalScheduleSpec { Name = "n", Prompt = "p", Cwd = "/c", Rule = new LocalScheduleRule.Daily(9, 30, [1, 5]) };
        Assert.Equal(spec, Round(spec));
        var restored = new LocalEvent("s", 2, 1, new LocalEventBody.FilesRestored(new LocalFilesRestored("r", 1, true, Report)));
        Assert.Equal(restored, Round(restored));
    }

    [Fact]
    public void RewindChoicesFollowWhatIsKnownAboutFiles()
    {
        using var _ = L.Use("en");
        var checking = new RewindOptions(RewindPurpose.Rewind, new RewindFiles.Checking());
        Assert.True(checking.IsAvailable(LocalRewindScope.Conversation));
        Assert.False(checking.IsAvailable(LocalRewindScope.Both));
        Assert.Single(new RewindOptions(RewindPurpose.Rewind, new RewindFiles.Unsupported()).Scopes);
        var known = new RewindOptions(RewindPurpose.Edit, new RewindFiles.Known(Report));
        Assert.True(known.IsAvailable(LocalRewindScope.Files));
        Assert.Null(known.FilesUnavailable);
        Assert.Equal("Restore 1 · Move 1 to D1V's trash · Leave 1 as is", FileRestoreText.Planned(Report));
        Assert.Contains("2 shell commands", FileRestoreText.Unrecorded(Report));
        Assert.Equal("a.ts", FileRestoreText.Shown("/w/a.ts", "/w"));
        Assert.Equal("src/a.ts", FileRestoreText.Shown(@"C:\w\src/a.ts", @"c:\W")[..].Replace('\\', '/'));
    }

    [Fact]
    public Task RewindingFilesAddsARowAndReportsThem() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01)) { FileRewind = Report };
        var store = await Connected(daemon, ui);
        var id = DemoLocalDaemon.DocsSession;
        store.Open(id);
        await StoreTesting.Eventually(() => store.TranscriptItems(id).Count > 0, "transcript did not load");
        var message = store.TranscriptItems(id).First(i => i.Kind is Transcript.LocalTranscriptKind.Message);
        var preview = await store.PreviewRewindAsync(id, message.Seq - 1);
        Assert.Equal(Report, preview.Files);

        var report = await store.RewindSessionAsync(id, message.Seq - 1, LocalRewindScope.Files);

        Assert.Equal(Report, report);
        await StoreTesting.Eventually(() => store.TranscriptItems(id).LastOrDefault()?.Kind is Transcript.LocalTranscriptKind.FilesRestored, "no row");
        store.Disconnect();
    });

    [Fact]
    public Task ImportAllTakesEveryNewConversationOnce() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = await Connected(daemon, ui);
        var model = new SessionImportModel(store);
        await model.LoadAsync();
        Assert.Equal([LocalImportSource.ClaudeCode, LocalImportSource.Codex], model.Detected);
        Assert.Equal(3, model.EverythingNewCount);

        await model.RunAllAsync();

        Assert.Equal(SessionImportPhase.Finished, model.Phase);
        Assert.Equal(3, model.Summary!.Created);
        Assert.Equal(8, store.Sessions.Count);
        Assert.Equal(0, model.EverythingNewCount);
        store.Disconnect();
    });

    [Fact]
    public void ScheduleFormKeepsWhatItDoesNotShow()
    {
        using var _ = L.Use("en");
        var spec = new LocalScheduleSpec
        {
            Id = "sch", Name = "Errors", Prompt = "check", Cwd = "/w", Effort = LocalEffort.High, Enabled = false,
            Rule = new LocalScheduleRule.Once(0),
        };
        var draft = new ScheduleDraft(spec, DateTimeOffset.UnixEpoch);
        var saved = draft.Spec();
        Assert.Equal(LocalEffort.High, saved.Effort);
        Assert.True(saved.Enabled, "saving a one-off again switches it on");
        draft.Kind = ScheduleKind.Every;
        draft.Minutes = 1;
        Assert.Equal(new LocalScheduleRule.Every(ScheduleDraft.MinMinutes), draft.Spec().Rule);
        Assert.Equal("Every 2 hours", ScheduleText.Rule(new LocalScheduleRule.Every(120)));
        Assert.Equal("Mon and Fri 09:05", ScheduleText.Rule(new LocalScheduleRule.Daily(9, 5, [5, 1])));
        Assert.Equal("Claude Code", ScheduleText.ProviderName("agent:claude"));
    }

    [Fact]
    public Task AScheduledRunIsAnnouncedOnce() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.05));
        var store = await Connected(daemon, ui);
        var finished = new List<LocalScheduleOutcome>();
        store.Schedules.Finished += finished.Add;
        await store.Schedules.RefreshAsync();
        Assert.True(await store.Schedules.SaveAsync(new LocalScheduleSpec { Name = "Errors", Prompt = "check", Cwd = "/w" }));
        var saved = Assert.Single(store.Schedules.All);

        Assert.True(await store.Schedules.RunAsync(saved.Id));

        await StoreTesting.Eventually(() => finished.Count == 1, "not announced");
        Assert.Equal("Errors", finished[0].Name);
        Assert.True(store.Schedules.IsScheduledSession(finished[0].Run.SessionId!));
        await store.Schedules.RefreshAsync();
        Assert.Single(finished);
        Assert.True(await store.Schedules.DeleteAsync(saved.Id));
        Assert.Empty(store.Schedules.All);
        store.Disconnect();
    });

    [Fact]
    public Task AnOlderDaemonHasNoScheduledTasks() => StoreTesting.OnUi(async ui =>
    {
        using var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), withoutMethods: [LocalMethod.SchedulesList]);
        var store = await Connected(daemon, ui);
        await StoreTesting.Eventually(() => !store.Schedules.IsSupported, "still supported");
        store.Disconnect();
    });
}
