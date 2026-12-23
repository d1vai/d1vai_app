using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>Rewinding files from a message: what is offered, the row it leaves, and Undo.</summary>
public sealed class RewindFilesTests
{
    private const string FixLinks = "Fix the broken links in the docs and tell me what's left.";

    private static readonly LocalFileRestoreReport Report = new(
        [new LocalFileRestore("/Users/avery/code/bloom-docs/README.md", LocalFileRestoreAction.Restore)], []);

    [Fact]
    public Task RestoringFilesOnlyKeepsTheConversationAndAddsARow() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        f.Daemon.FileRewind = Report;
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        await Eventually(() => model.RowList().OfType<UserMessageRow>().Any(r => r.Text == FixLinks), "no message");
        var row = model.Single<UserMessageRow>(r => r.Text == FixLinks);
        var files = Assert.IsType<RewindFiles.Known>(await model.CheckRewindFilesAsync(row));
        Assert.Equal(Report, files.Report);
        var composer = f.Center.State(DemoLocalDaemon.DocsSession, f.Store);

        Assert.True(await model.RewindAsync(row, LocalRewindScope.Files));

        await Eventually(() => model.RowList().OfType<FilesRestoredRow>().Any(), "no restore row");
        Assert.Equal(1, f.Store.UserMessages(DemoLocalDaemon.DocsSession).Count(m => m == FixLinks));
        Assert.True(composer.IsEmpty);
        var restored = model.Single<FilesRestoredRow>();
        Assert.True(restored.CanUndo);
        Assert.True(await model.UndoFileRestoreAsync(restored.Item.Seq));
    });
}
