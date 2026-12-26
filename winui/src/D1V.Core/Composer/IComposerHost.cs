using D1V.Core.Options;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Composer;

/// <summary>
/// What the composer needs from the agent store (LocalAgentStore+Composer.swift and the store
/// members ComposerState.swift reads). The store implements it; tests use a fake.
/// Members are called on the thread the composer is used from; the async ones may complete on any thread.
/// </summary>
public interface IComposerHost
{
    // MARK: Reads

    /// <summary>The connection to the daemon (<c>store.connection</c>).</summary>
    LocalConnectionState Connection { get; }

    /// <summary>The sessions the sidebar lists (<c>store.sessions</c>): not archived, not side sessions.</summary>
    IReadOnlyList<LocalSessionInfo> Sessions { get; }

    /// <summary>A session by id, including side sessions (<c>store.session(_:)</c>).</summary>
    LocalSessionInfo? Session(string sessionId);

    /// <summary>The user's messages of a session, oldest first (the prompt history).</summary>
    IReadOnlyList<string> UserMessages(string sessionId);

    /// <summary>The text of the latest non-empty assistant reply of the main agent.</summary>
    string? LastAssistantText(string sessionId);

    /// <summary>The rows of a session's transcript (<c>/export</c>).</summary>
    IReadOnlyList<LocalTranscriptItem> TranscriptItems(string sessionId);

    /// <summary>Whether a turn runs in the session.</summary>
    bool RunningTurn(string sessionId);

    /// <summary><see cref="RunningTurn"/> or the session's state changed what it answers, for this session.</summary>
    event Action<string>? WorkingChanged
    {
        add { }
        remove { }
    }

    /// <summary>The model catalogue of a folder, when it has been read (<c>NewSessionCenter.catalog(for:store:)</c>).</summary>
    LocalModelsListResult? ModelCatalog(string cwd);

    /// <summary>The user has accepted Bypass Permissions once (<c>PermissionPresetMemory.bypassAccepted</c>).</summary>
    bool BypassAccepted { get; }

    // MARK: Calls

    /// <summary>Sends a message with its attachments and mentions. Throws, so the composer can give the draft back when the daemon refused it.</summary>
    Task SendMessageAsync(LocalSessionsSendParams message, CancellationToken cancellationToken = default);

    /// <summary><c>files.search</c> in a folder.</summary>
    Task<LocalFilesSearchResult> SearchFilesAsync(string cwd, string query, int limit = 50, CancellationToken cancellationToken = default);

    /// <summary><c>commands.list</c>: the custom commands of a folder.</summary>
    Task<ValueList<LocalCustomCommand>> ListCommandsAsync(string cwd, CancellationToken cancellationToken = default);

    /// <summary><c>commands.expand</c>: the prompt a custom command expands to.</summary>
    Task<string> ExpandCommandAsync(string cwd, string name, string arguments, CancellationToken cancellationToken = default);

    /// <summary>Forks a session and selects the fork.</summary>
    Task<LocalSessionInfo> ForkSessionAsync(string sessionId, CancellationToken cancellationToken = default);

    /// <summary>Asks a side question; the side session is subscribed to, not selected.</summary>
    Task<LocalSessionInfo> AskSideAsync(string sessionId, string question, CancellationToken cancellationToken = default);

    /// <summary>
    /// Starts a linked subtask of <paramref name="parent"/> in the same folder, with the same options
    /// (<c>report_to</c> the parent), and sends it <paramref name="prompt"/>. The selection does not change.
    /// </summary>
    Task<LocalSessionInfo> StartSubtaskAsync(LocalSessionInfo parent, string prompt, CancellationToken cancellationToken = default);

    /// <summary>Starts or ends planning. Throws when the daemon refused or is older than planning.</summary>
    Task SetPlanningAsync(string sessionId, bool plan);

    /// <summary><c>sessions.compact</c>.</summary>
    Task CompactSessionAsync(string sessionId, CancellationToken cancellationToken = default);

    // MARK: Fire-and-forget store actions (the store reports their failures itself)

    void Rename(string sessionId, string title);
    void Interrupt(string sessionId);
    void Archive(string sessionId);
    void SetModel(string sessionId, LocalModelChoice choice);

    /// <summary>Applies a permission mode (Bypass only once the user accepted it; the composer asks first).</summary>
    void SetPreset(string sessionId, LocalPermissionPreset preset);

    /// <summary>Remembers the last model and effort per provider (<c>ModelChoiceMemory.remember</c>).</summary>
    void RememberModelChoice(LocalModelChoice choice);
}

/// <summary>
/// A composer without a session: the New Session page's first message. The page owns the
/// options <c>/model</c>, <c>/effort</c> and <c>/mode</c> change, and starting the session.
/// </summary>
public interface IComposerDraftHost
{
    /// <summary>The folder <c>@</c> searches and custom commands come from.</summary>
    string? ComposerFolder { get; }
    LocalModelsListResult? ComposerCatalog { get; }
    LocalModelChoice? ComposerChoice { get; }
    LocalPermissionPreset ComposerPreset { get; }
    /// <summary>The session starts by planning (<c>/plan</c>).</summary>
    bool ComposerPlan { get; set; }
    void ComposerPick(LocalModelChoice choice);
    void ComposerPick(LocalPermissionPreset preset);
    /// <summary>Shift+Tab in the field.</summary>
    void ComposerCyclePreset();
    /// <summary>The text or the attachments changed.</summary>
    void ComposerDraftChanged(ComposerSessionState state);
    /// <summary>Return in the field, with a message to start the session with.</summary>
    void ComposerSubmit();
    /// <summary>A folder dropped on the field.</summary>
    void ComposerDroppedFolder(string path);
}

/// <summary>A draft made ready to send: custom command expanded, images encoded.</summary>
/// <param name="Typed">What the user typed, when a custom command expanded to <c>Text</c>.</param>
public sealed record ComposerOutgoingMessage(string Text, string? Typed, ValueList<LocalAttachment> Attachments, ValueList<LocalMention> Mentions);

/// <summary>Why the New Session page's draft could not be made ready to send.</summary>
public sealed class ComposerDraftException(string message) : Exception(message);
