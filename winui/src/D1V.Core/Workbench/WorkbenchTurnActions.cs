using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Workbench;

// The logic of WorkbenchTurnActions.swift: which actions a finished answer and a user message
// offer, when they are enabled, their texts, and what editing a message sends. Store calls
// (fork, rewind, send) stay with the caller; the inputs are plain values.

/// <summary>Icon keys of the action buttons (the Swift app's SF Symbol names); the WinUI layer maps them to glyphs.</summary>
public static class TurnActionSymbol
{
    public const string Copy = "square.on.square";
    public const string Done = "checkmark";
    public const string Fork = "arrow.branch";
    public const string Rewind = "arrow.counterclockwise";
    public const string Edit = "pencil";
    public const string ReadAloud = "speaker.wave.2";
    public const string StopReading = "stop.circle";
    public const string SideChat = "bubble.left.and.bubble.right";
    public const string Cancel = "xmark";
}

public static class TurnActions
{
    /// <summary>
    /// The settings key that keeps the action bars visible without hovering, for screenshots and
    /// UI checks (<c>workbench.alwaysShowTurnActions</c> in the Swift app).
    /// </summary>
    public const string AlwaysVisibleKey = "workbench.alwaysShowTurnActions";

    /// <summary>
    /// True for a session's main conversation. A subagent's session or a side chat is not forked,
    /// rewound or edited and has no side chat of its own.
    /// </summary>
    public static bool IsMain(LocalSessionInfo? session) => session is { ParentId: null, IsSide: false };

    public static string CopyTitle(bool copied) => copied ? L.T("Copied") : L.T("Copy");
    public static string CopySymbol(bool copied) => copied ? TurnActionSymbol.Done : TurnActionSymbol.Copy;
    public static string ForkTitle => L.T("Fork from here");
    public static string ForkDetail => L.T("Starts a new session from this point. This one stays as it is.");
    public static string SideChatTitle => L.T("Ask in side chat");
    public static string SideChatDetail => L.T("Asks a quick question on the side. This conversation is not interrupted.");
}

/// <summary>
/// The line under a finished answer, shown while the pointer is over the answer: copy, fork from
/// here, read aloud, ask in a side chat, then how long the turn took and what it used.
/// </summary>
/// <param name="Session">The session, if the store knows it.</param>
/// <param name="Supports">Whether the daemon offers a method (LocalMethod.SessionsFork, SessionsSide).</param>
/// <param name="Hovered">The pointer is over this answer.</param>
/// <param name="Speaking">This answer is being read aloud.</param>
/// <param name="Forking">A fork from this answer is in flight.</param>
public sealed record TurnActionBarModel(LocalSessionInfo? Session, Func<string, bool> Supports, bool IsConnected,
    bool Hovered = false, bool Speaking = false, bool Forking = false, bool AlwaysVisible = false)
{
    public bool IsMain => TurnActions.IsMain(Session);

    /// <summary>Whether the bar shows (it keeps its room either way, so the transcript does not jump).</summary>
    public bool Visible => Hovered || Speaking || Forking || AlwaysVisible;

    public bool ShowsFork => IsMain && Supports(LocalMethod.SessionsFork);
    public bool ForkEnabled => !Forking && IsConnected;
    public bool ShowsSideChat => IsMain && Supports(LocalMethod.SessionsSide);

    public string ReadAloudTitle => Speaking ? L.T("Stop reading") : L.T("Read aloud");
    public string ReadAloudSymbol => Speaking ? TurnActionSymbol.StopReading : TurnActionSymbol.ReadAloud;

    /// <summary>What Copy and Read aloud use: what the main agent wrote in the turn ending at <paramref name="endSeq"/>.</summary>
    public static string AnswerText(long endSeq, IReadOnlyList<LocalTranscriptItem> items) => LocalTurnAnswer.Text(endSeq, items);
}

/// <summary>
/// One of the user's messages with its actions, shown while the pointer is over it: when it was
/// sent, fork from here, rewind, edit and copy. Fork, rewind and edit wait for the agent to finish.
/// Rewind takes the conversation back to just before the message (after a confirmation) and puts
/// the message into the message field. Edit turns the bubble into a field; saving rewinds the same
/// way and sends the edited text as the newest message.
/// </summary>
public sealed record UserMessageActionsModel(LocalTranscriptItem Item, LocalSessionInfo? Session, Func<string, bool> Supports,
    IReadOnlyList<LocalTranscriptItem> Items, bool IsWorking, bool IsConnected, bool Busy = false)
{
    public bool IsMain => TurnActions.IsMain(Session);

    public bool CanFork => IsMain && Supports(LocalMethod.SessionsFork);

    /// <summary>The answer a fork from this message goes through; null while that turn runs.</summary>
    public long? ForkEndSeq => LocalTurnAnswer.EndSeq(Item.Seq, Items);
    public bool ForkEnabled => ForkEndSeq is not null && !Busy;
    public string ForkDetail => ForkEndSeq is null ? L.T("Fork is unavailable while the agent is working") : TurnActions.ForkDetail;

    /// <summary>Whether this daemon and session offer rewinding (and so editing in place).</summary>
    public bool CanRewind => IsMain && Supports(LocalMethod.SessionsRewind) && Item.Seq > 0;
    public bool RewindEnabled => !IsWorking && !Busy && IsConnected;
    public bool EditEnabled => RewindEnabled;

    /// <summary>The seq a rewind or edit goes back to: just before the message.</summary>
    public long RewindThroughSeq => Item.Seq - 1;

    public string RewindDetail => IsWorking
        ? L.T("Rewind is unavailable while the agent is working")
        : Supports(LocalMethod.SessionsRewindPreview)
            ? L.T("Goes back to before this message. You choose what goes back first.")
            : L.T("Goes back to before this message and puts it in the message field. Files stay as they are.");

    public string EditDetail => IsWorking ? L.T("Edit is unavailable while the agent is working") : MessageEdit.SaveHint;

    public static string RewindTitle => L.T("Rewind");
    public static string EditTitle => L.T("Edit");
    public static string ConfirmRewindTitle => L.T("Rewind to before this message?");
    public static string ConfirmRewindMessage =>
        L.T("The conversation goes back to just before this message, and the message is put back in the message field. Files the agent changed stay as they are.");

    /// <summary>When the message was sent, for the relative time label.</summary>
    public DateTimeOffset SentAt => DateTimeOffset.FromUnixTimeMilliseconds(Item.At);

    /// <summary>What Rewind puts back in the message field: the message's text with its attachments and mentions.</summary>
    public LocalInboxEntry RestoredDraft(string text) => new()
    {
        Id = "", Text = text,
        Attachments = Item.Extras?.Attachments ?? ValueList<LocalAttachment>.Empty,
        Mentions = Item.Extras?.Mentions ?? ValueList<LocalMention>.Empty,
    };
}

/// <summary>What saving an edited message sends after the rewind.</summary>
public sealed record MessageEditPlan(long RewindThroughSeq, string Text, ValueList<LocalAttachment> Attachments, ValueList<LocalMention> Mentions)
{
    /// <summary>
    /// Put back in the message field when the send fails after the rewind, so nothing is lost.
    /// </summary>
    public LocalInboxEntry Fallback => new() { Id = "", Text = Text, Attachments = Attachments, Mentions = Mentions };
}

/// <summary>Editing one of the user's messages in place.</summary>
public static class MessageEdit
{
    public static string SaveHint => L.T("Saving sends this as your latest message and restarts from here.");
    public static string AccessibilityLabel => L.T("Edit message");

    /// <summary>Save is enabled when there is text or an attachment, nothing is in flight, the agent is idle and connected.</summary>
    public static bool CanSave(string draft, LocalMessageExtras? extras, bool busy, bool isWorking, bool isConnected) =>
        !busy && (draft.Trim().Length > 0 || !(extras?.Attachments.IsEmpty ?? true)) && !isWorking && isConnected;

    /// <summary>
    /// What saving <paramref name="draft"/> as the new text of <paramref name="item"/> sends: the trimmed
    /// text, the message's attachments, and the mentions whose <c>@label</c> is still in the text.
    /// Null when there would be nothing to send.
    /// </summary>
    public static MessageEditPlan? Plan(LocalTranscriptItem item, string draft)
    {
        var edited = draft.Trim();
        var attachments = item.Extras?.Attachments ?? ValueList<LocalAttachment>.Empty;
        if (edited.Length == 0 && attachments.IsEmpty) return null;
        // A mention travels with the message only while its @label is still in the text.
        var mentions = (item.Extras?.Mentions ?? ValueList<LocalMention>.Empty)
            .Where(m => edited.Contains("@" + m.Label, StringComparison.Ordinal)).ToValueList();
        return new MessageEditPlan(item.Seq - 1, edited, attachments, mentions);
    }
}

/// <summary>
/// Which answer the pointer is over. Moving off an answer waits a moment before hiding its bar,
/// because the pointer crosses the gaps between the rows of one answer. <see cref="Changed"/> is
/// raised on the thread that awaited the delay (the UI thread when called from it).
/// </summary>
public sealed class TurnHoverState(Func<TimeSpan, CancellationToken, Task>? delay = null)
{
    public static readonly TimeSpan HideDelay = TimeSpan.FromMilliseconds(220);

    private readonly Func<TimeSpan, CancellationToken, Task> _delay = delay ?? Task.Delay;
    private CancellationTokenSource? _clearing;

    public long? EndSeq { get; private set; }

    public event Action? Changed;

    public async void Set(long seq, bool inside)
    {
        _clearing?.Cancel();
        _clearing = null;
        if (inside)
        {
            if (EndSeq == seq) return;
            EndSeq = seq;
            Changed?.Invoke();
            return;
        }
        var clearing = new CancellationTokenSource();
        _clearing = clearing;
        try { await _delay(HideDelay, clearing.Token); }
        catch (OperationCanceledException) { return; }
        if (clearing.IsCancellationRequested || EndSeq != seq) return;
        EndSeq = null;
        Changed?.Invoke();
    }
}

/// <summary>What reads text aloud (the platform's speech synthesizer).</summary>
public interface ISpeechOutput
{
    /// <summary>Starts reading <paramref name="text"/>; <paramref name="language"/> is a BCP 47 tag, or null for the system voice.</summary>
    void Speak(string text, string? language);
    void Stop();
}

/// <summary>Reads an answer aloud; one answer at a time across the app.</summary>
public sealed class AnswerSpeaker(ISpeechOutput output)
{
    public readonly record struct Key(string SessionId, long Seq);

    /// <summary>The answer being read, if any.</summary>
    public Key? Speaking { get; private set; }

    public event Action? Changed;

    /// <summary>Reading <paramref name="key"/> already: stop. Otherwise stop whatever reads and read this answer, without Markdown marks.</summary>
    public void Toggle(Key key, string text)
    {
        if (Speaking == key)
        {
            Stop();
            return;
        }
        Stop();
        var spoken = LocalTurnAnswer.Spoken(text);
        if (spoken.Length == 0) return;
        Speaking = key;
        Changed?.Invoke();
        output.Speak(spoken, GuessLanguage(spoken));
    }

    public void Stop()
    {
        var was = Speaking;
        Speaking = null;
        output.Stop();
        if (was is not null) Changed?.Invoke();
    }

    /// <summary>The speech output finished on its own.</summary>
    public void Finished()
    {
        if (Speaking is null) return;
        Speaking = null;
        Changed?.Invoke();
    }

    /// <summary>
    /// A voice language for the answer's own script, whatever the system language is: Chinese,
    /// Japanese or Korean when their characters dominate the first 600 characters; null otherwise.
    /// (The Swift app uses NLLanguageRecognizer.)
    /// </summary>
    public static string? GuessLanguage(string text)
    {
        int han = 0, kana = 0, hangul = 0, letters = 0;
        foreach (var c in text.AsSpan(0, Math.Min(text.Length, 600)))
        {
            if (!char.IsLetter(c)) continue;
            letters++;
            if (c is >= '一' and <= '鿿' or >= '㐀' and <= '䶿') han++;
            else if (c is >= '぀' and <= 'ヿ') kana++;
            else if (c is >= '가' and <= '힯') hangul++;
        }
        if (letters == 0) return null;
        if (kana > 0 && kana + han > letters / 2) return "ja-JP";
        if (hangul > letters / 2) return "ko-KR";
        if (han > letters / 2) return "zh-CN";
        return null;
    }
}
