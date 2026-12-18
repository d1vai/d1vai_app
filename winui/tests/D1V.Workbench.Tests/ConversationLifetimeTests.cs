using System.Runtime.CompilerServices;
using D1V.Workbench.Conversation;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// Regression (M1): the shell replaced a conversation's view without letting go of its model, so
/// every visited session kept a model subscribed to the store, the composer center and speech.
/// </summary>
public class ConversationLifetimeTests
{
    [Fact]
    public Task DisposedModelsStopMappingAndAreCollected() => OnUi(async ui =>
    {
        using var fixture = await StartAsync(ui);
        var ids = await SessionsWithTranscriptsAsync(fixture);

        // Visit 20 sessions as the shell does: open a model, show it, dispose it when the next opens.
        // End on an idle session, so a message starts a turn there right away.
        var idle = ids.First(id => !fixture.Store.IsWorking(id));
        ids.Remove(idle);
        ids.Add(idle);
        var visited = new List<ConversationViewModel>();
        for (var i = 0; i < 20; i++)
        {
            var model = await fixture.OpenAsync(ids[(i + 20 * ids.Count - 20) % ids.Count]);
            if (visited.Count > 0) visited[^1].Dispose();
            visited.Add(model);
        }
        var current = visited[^1];
        var target = current.SessionId;
        var before = visited.Select(m => m.MapCount).ToList();

        // A new turn in the shown session maps the shown model only.
        fixture.Store.Send("lifetime check", target);
        await Eventually(() => fixture.Store.UserMessages(target, "lifetime check") > 0, $"not sent to {target}");
        await Eventually(() => current.MapCount > before[^1], $"the shown model did not map ({current.MapCount}, attached {current.IsAttached})");
        await Task.Delay(200);
        for (var i = 0; i < visited.Count - 1; i++)
            Assert.Equal(before[i], visited[i].MapCount);
        Assert.All(visited.Take(visited.Count - 1), m => Assert.False(m.IsAttached));
        current.Dispose();
    });

    [Fact]
    public Task VisitedModelsAreCollected() => OnUi(async ui =>
    {
        using var fixture = await StartAsync(ui);
        var ids = await SessionsWithTranscriptsAsync(fixture);
        var references = new List<WeakReference>();
        for (var i = 0; i < 20; i++) references.Add(await VisitAsync(fixture, ids[i % ids.Count]));
        for (var round = 0; round < 5 && references.Any(r => r.IsAlive); round++)
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();
            await Task.Delay(20);
        }
        Assert.Equal(0, references.Count(r => r.IsAlive));
    });

    [Fact]
    public Task DetachedModelCatchesUpWhenShownAgain() => OnUi(async ui =>
    {
        using var fixture = await StartAsync(ui);
        var id = fixture.Store.Sessions[0].Id;
        using var model = await fixture.OpenAsync(id);
        model.Detach();
        var mapped = model.MapCount;
        fixture.Store.Send("while hidden", id);
        await Eventually(() => fixture.Store.UserMessages(id, "while hidden") > 0, "message not sent");
        await Task.Delay(100);
        Assert.Equal(mapped, model.MapCount);

        // Unloaded then Loaded again (a tab switch): the rows catch up at once.
        model.Attach();
        Assert.True(model.IsAttached);
        Assert.Contains(model.RowList().OfType<UserMessageRow>(), r => r.Text == "while hidden");
    });

    /// <summary>The demo sessions that have a transcript (each subscribed, as a window showing it would).</summary>
    private static async Task<List<string>> SessionsWithTranscriptsAsync(ConversationFixture fixture)
    {
        var all = fixture.Store.Sessions.Select(s => s.Id).ToList();
        foreach (var id in all) fixture.Store.Open(id);
        await Eventually(() => all.Count(id => fixture.Store.TranscriptItems(id).Count > 0) >= 3, "fewer than three demo transcripts");
        await Task.Delay(100);
        return all.Where(id => fixture.Store.TranscriptItems(id).Count > 0).ToList();
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static async Task<WeakReference> VisitAsync(ConversationFixture fixture, string id)
    {
        var model = await fixture.OpenAsync(id);
        var reference = new WeakReference(model);
        model.Dispose();
        return reference;
    }
}
