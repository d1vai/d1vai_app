using System.Collections.Specialized;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Composer;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>Rewind, edit, pending messages and the composer's keys, end to end against the demo daemon.</summary>
public sealed class ConversationFlowTests
{
    private const string FixLinks = "Fix the broken links in the docs and tell me what's left.";

    [Fact]
    public Task RewindTakesTheConversationBackAndRestoresTheMessageBeforeTheDraft() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var composer = f.Center.State(DemoLocalDaemon.DocsSession, f.Store);
        composer.SetPlainText("my draft");
        await Eventually(() => model.RowList().OfType<UserMessageRow>().Any(r => r.Text == FixLinks),
            "fix-links message did not render");
        var row = model.Single<UserMessageRow>(r => r.Text == FixLinks);

        Assert.True(await model.RewindAsync(row));

        // The message and everything after it went; the message is back in the field, before the draft.
        Assert.Equal(0, f.Store.UserMessages(DemoLocalDaemon.DocsSession, FixLinks));
        Assert.DoesNotContain(model.RowList(), r => r is TurnEndRow);
        Assert.Equal(FixLinks + "\n\nmy draft", composer.Exported.Text);
        Assert.False(model.Busy);
    });

    [Fact]
    public Task RewindIsRefusedWhileTheAgentWorks() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.IsWorking);
        model.Refresh();
        var row = model.RowList().OfType<UserMessageRow>().Last();
        Assert.False(await model.RewindAsync(row));
        Assert.True(f.Store.UserMessages(DemoLocalDaemon.ReleaseSession, row.Text) > 0);
        Assert.False(model.CanSaveEdit(row, "changed"));
    });

    [Fact]
    public Task SavingAnEditRewindsAndSendsTheNewText() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var row = model.Single<UserMessageRow>(r => r.Text == FixLinks);
        Assert.False(model.CanSaveEdit(row, "   ")); // nothing to send
        Assert.True(model.CanSaveEdit(row, "Fix only the install guide."));

        Assert.Null(await model.SaveEditAsync(row, "  Fix only the install guide.  "));

        await Eventually(() => f.Store.UserMessages(DemoLocalDaemon.DocsSession, "Fix only the install guide.") == 1, "edited text not sent");
        Assert.Equal(0, f.Store.UserMessages(DemoLocalDaemon.DocsSession, FixLinks));
        // The composer was left alone.
        Assert.True(f.Center.State(DemoLocalDaemon.DocsSession, f.Store).IsEmpty);
        // The new message is the latest user message, after the first one.
        var users = model.RowList().OfType<UserMessageRow>().Select(r => r.Text).ToList();
        Assert.Equal("Fix only the install guide.", users[^1]);
    });

    [Fact]
    public Task QueuedMessageTurnsIntoASentMessageWithoutEverShowingTwice() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui, stepDelay: 0.03);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        const string queued = "Then update the changelog.";
        var both = 0;
        var sawPending = false;
        void Check()
        {
            var rows = model.RowList();
            var pending = rows.Any(r => r is PendingRow p && p.Entry.Text == queued);
            var sent = rows.Any(r => r is UserMessageRow u && u.Text == queued);
            sawPending |= pending;
            if (pending && sent) both++;
        }
        model.Rows.CollectionChanged += (_, _) => Check();
        foreach (var slot in model.Rows) slot.Changed += (_, _) => Check();

        var composer = f.Center.State(DemoLocalDaemon.DocsSession, f.Store);
        composer.SetPlainText("Fix the heading warnings too.");
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, false, false, false));
        await Eventually(() => f.Store.IsWorking(DemoLocalDaemon.DocsSession), "turn did not start");

        composer.SetPlainText(queued);
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, control: true, false, false));
        await Eventually(() => model.RowList().Any(r => r is PendingRow p && p.Entry.Text == queued), "no pending row");
        var pendingRow = model.Single<PendingRow>();
        Assert.True(pendingRow.ShowsSendNow);
        Assert.Equal(LocalDelivery.Queue, pendingRow.Entry.Delivery);

        await Eventually(() => f.Store.UserMessages(DemoLocalDaemon.DocsSession, queued) == 1, "queued message was not sent", timeout: 10);
        await Eventually(() => !model.RowList().Any(r => r is PendingRow), "pending row stayed");
        Check();
        Assert.True(sawPending);
        Assert.Equal(0, both);
        Assert.Single(model.RowList().OfType<UserMessageRow>(), r => r.Text == queued);
    });

    [Fact]
    public Task CancelAndEditPutsTheMessageBackBeforeTheDraft() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.IsWorking);
        var composer = f.Center.State(DemoLocalDaemon.ReleaseSession, f.Store);
        composer.SetPlainText("Also check the Windows build.");
        composer.SubmitQueued();
        await Eventually(() => model.RowList().Any(r => r is PendingRow), "no pending row");
        Assert.True(composer.IsEmpty);
        composer.SetPlainText("half-written");

        await model.CancelAndEditAsync(model.Single<PendingRow>());

        Assert.Equal("Also check the Windows build.\n\nhalf-written", composer.Exported.Text);
        Assert.DoesNotContain(model.RowList(), r => r is PendingRow);
        Assert.Null(composer.Notice);
    });

    [Fact]
    public Task CancelAndEditTooLateSaysSo() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.IsWorking);
        var composer = f.Center.State(DemoLocalDaemon.ReleaseSession, f.Store);
        composer.SetPlainText("Too late for this one.");
        composer.SubmitQueued();
        await Eventually(() => model.RowList().Any(r => r is PendingRow), "no pending row");
        var row = model.Single<PendingRow>();
        // The session takes it first.
        await f.Store.CancelPendingAsync(row.Entry.Id, DemoLocalDaemon.ReleaseSession);

        await model.CancelAndEditAsync(row);

        Assert.True(composer.IsEmpty);
        Assert.Equal(Core.Workbench.PendingMessageRowModel.TooLateToEdit, composer.Notice?.Text);
    });

    [Fact]
    public Task ComposerKeys() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var composer = f.Center.State(DemoLocalDaemon.DocsSession, f.Store);

        // Shift+Enter is the text box's new line; Alt+Enter is not ours either.
        composer.SetPlainText("line one");
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, shift: true, false, false, false));
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, false, alt: true, false));
        // An input method composing owns every key: Enter commits the composition and sends nothing.
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, false, false, imeComposing: true));
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Up, false, false, false, imeComposing: true));
        Assert.Equal("line one", composer.Exported.Text);
        // Ctrl+. does nothing while idle.
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Period, false, control: true, false, false));

        // Enter sends.
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, false, false, false));
        Assert.True(composer.IsEmpty);
        await Eventually(() => f.Store.UserMessages(DemoLocalDaemon.DocsSession, "line one") == 1, "not sent");

        // Up on the first line recalls it; Down returns to the (empty) draft.
        await composer.WhenIdleAsync();
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Up, false, false, false, false, caretOnFirstLine: true));
        Assert.Equal("line one", composer.Exported.Text);
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Up, false, false, false, false, caretOnFirstLine: false));
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Down, false, false, false, false, caretOnLastLine: true));
        Assert.Equal("", composer.Exported.Text);

        // Tab without a menu moves the focus; "/" opens the menu, Esc closes it.
        Assert.Equal(ComposerKeyOutcome.NotHandled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Tab, false, false, false, false));
        composer.TypeText("/");
        await Eventually(() => composer.Menu is not null, "no slash menu");
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Escape, false, false, false, false));
        Assert.Null(composer.Menu);
    });

    [Fact]
    public Task CtrlPeriodStopsTheRunningTurn() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.ReleaseSession);
        await Eventually(() => model.IsWorking);
        var composer = f.Center.State(DemoLocalDaemon.ReleaseSession, f.Store);
        Assert.Equal((true, false), ComposerKeyRouter.TrailingButtons(composer.IsTurnRunning, !composer.IsEmpty));
        composer.SetPlainText("x");
        Assert.Equal((true, true), ComposerKeyRouter.TrailingButtons(composer.IsTurnRunning, !composer.IsEmpty));
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Period, false, control: true, false, false));
        await Eventually(() => !f.Store.IsWorking(DemoLocalDaemon.ReleaseSession), "turn did not stop");
    });

    [Fact]
    public Task FollowStaysPinnedUntilTheReaderScrollsUp() => OnUi(async ui =>
    {
        using var f = await StartAsync(ui);
        using var model = await f.OpenAsync(DemoLocalDaemon.DocsSession);
        var follow = model.Follow;
        follow.Update(new(900, 1000, 1600));
        Assert.True(follow.IsFollowing); // within the tolerance
        follow.Update(new(990, 1100, 1700));
        Assert.True(follow.IsFollowing); // content grew: still following
        follow.Update(new(700, 1100, 1700));
        Assert.False(follow.IsFollowing); // wheel up
        follow.Update(new(700, 1300, 1900));
        Assert.False(follow.IsFollowing); // new content does not pull the reader back
        // The reader's own message brings the end back.
        f.Center.State(DemoLocalDaemon.DocsSession, f.Store).SetPlainText("hello");
        f.Center.State(DemoLocalDaemon.DocsSession, f.Store).Submit();
        await Eventually(() => follow.IsFollowing, "did not resume");
        follow.Update(new(10, 1300, 1900), userIsScrolling: true);
        Assert.False(follow.IsFollowing);
        model.JumpToLatest();
        Assert.True(follow.IsFollowing);
    });

    [Fact]
    public void WindowsFollowReleasesOnlyOnTheReadersInput()
    {
        var follow = new TranscriptFollow { RequiresUserInput = true };
        follow.Update(new(1000, 1000, 1600));
        // The list re-measured its rows and moved the offset by itself.
        follow.Update(new(640, 1000, 1600));
        Assert.True(follow.IsFollowing);
        follow.Update(new(1000, 1000, 1600));
        follow.Update(new(700, 1000, 1600), userIsScrolling: true);
        Assert.False(follow.IsFollowing);
        follow.Update(new(990, 1000, 1600));
        Assert.True(follow.IsFollowing); // back within the tolerance
    }
}
