using System.Diagnostics;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;

namespace D1V.Workbench.Tests;

/// <summary>The store over Core's scripted demo daemon on a single-threaded "UI" dispatcher, as the app runs it in demo mode.</summary>
internal sealed class ConversationFixture : IDisposable
{
    public required LocalAgentStore Store { get; init; }
    public required DemoLocalDaemon Daemon { get; init; }
    public required ComposerCenter Center { get; init; }

    public static async Task<ConversationFixture> StartAsync(IUiDispatcher ui, double stepDelay = 0.01, bool supportsInbox = true)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(stepDelay), null, null, supportsInbox);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        var fixture = new ConversationFixture { Store = store, Daemon = daemon, Center = new ComposerCenter() };
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
        return fixture;
    }

    /// <summary>A view model of <paramref name="sessionId"/> whose transcript has loaded.</summary>
    public async Task<ConversationViewModel> OpenAsync(string sessionId, AnswerSpeakerProbe? speech = null)
    {
        var model = new ConversationViewModel(Store, sessionId, Center, speech?.Speaker);
        // Loaded, not just the first page: opening ends by reading the live text, which replaces what
        // a test streamed in the meantime (the demo daemon's deltas are not part of it).
        await Eventually(() => Store.TranscriptState(sessionId).IsLoaded && Store.TranscriptItems(sessionId).Count > 0, "transcript did not load: " + sessionId);
        model.Refresh();
        return model;
    }

    public static async Task Eventually(Func<bool> condition, string message = "condition not met", double timeout = 5)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            if (clock.Elapsed.TotalSeconds > timeout) Assert.Fail(message);
            await Task.Delay(5);
        }
    }

    public static async Task OnUi(Func<SingleThreadDispatcher, Task> body)
    {
        using var ui = new SingleThreadDispatcher("conversation test");
        await ui.Run(() => body(ui));
    }

    public void Dispose()
    {
        Store.Disconnect();
        Daemon.Dispose();
    }
}

/// <summary>Records what the speaker was asked to read.</summary>
internal sealed class AnswerSpeakerProbe : Core.Workbench.ISpeechOutput
{
    public AnswerSpeakerProbe() => Speaker = new Core.Workbench.AnswerSpeaker(this);
    public Core.Workbench.AnswerSpeaker Speaker { get; }
    public List<(string Text, string? Language)> Spoken { get; } = [];
    public int Stops { get; private set; }
    public void Speak(string text, string? language) => Spoken.Add((text, language));
    public void Stop() => Stops++;
}

internal static class RowQueries
{
    public static List<ConversationRow> RowList(this ConversationViewModel model) => model.Rows.Select(s => s.Row).ToList();

    public static T Single<T>(this ConversationViewModel model, Func<T, bool>? where = null) where T : ConversationRow =>
        model.RowList().OfType<T>().Single(r => where?.Invoke(r) ?? true);

    public static int UserMessages(this LocalAgentStore store, string sessionId, string text) =>
        store.TranscriptItems(sessionId).Count(i => i.Kind is LocalTranscriptKind.Message m && m.Text == text);
}
