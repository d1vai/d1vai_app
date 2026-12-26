using System.Globalization;

namespace D1V.Workbench.Conversation;

/// <summary>
/// The conversation page's own strings (those D1V.Core's tables lack). The English text is here;
/// translations live in <c>Strings/&lt;language&gt;/Conversation.resw</c> under the same keys, and
/// the view layer sets <see cref="Lookup"/> to read them (MRT Core). Without a lookup (tests) the
/// English text is used. Strings Core already has go through <c>L.T</c>.
/// </summary>
public static class ConversationStrings
{
    /// <summary>Reads a translated string by key; null when there is none.</summary>
    public static Func<string, string?>? Lookup { get; set; }

    public static readonly IReadOnlyDictionary<string, string> English = new Dictionary<string, string>
    {
        ["OriginForked"] = "Forked from {0}",
        ["TaskFinished"] = "\u201C{0}\u201D finished",
        ["TaskStopped"] = "\u201C{0}\u201D was stopped",
        ["TaskFailed"] = "\u201C{0}\u201D failed",
        ["TaskFailedCode"] = "\u201C{0}\u201D failed (exit code {1})",
        ["TaskTimedOut"] = "\u201C{0}\u201D timed out",
        ["TaskLost"] = "Lost track of \u201C{0}\u201D",
        ["PasteFailed"] = "Could not paste: {0}",
        ["OriginSubtask"] = "Subtask of {0}",
        ["SessionIdle"] = "{0} is idle",
        ["SessionArchived"] = "{0} was archived",
        ["FromRemote"] = "From your phone or the web",
        ["Thinking"] = "Thinking",
        ["JumpToLatest"] = "Jump to latest message",
        ["EmptyTranscript"] = "Ask the agent to do something in this folder.",
        ["PlaceholderRunning"] = "Steer the agent, Ctrl+Enter to queue",
        ["PlaceholderIdle"] = "Message the agent, / for commands, @ for files…",
        ["Stop"] = "Stop (Ctrl+.)",
        ["Send"] = "Send",
        ["Queue"] = "Queue (Ctrl+Enter)",
        ["Attach"] = "Add attachments",
        ["RemoveAttachment"] = "Remove attachment",
        ["Save"] = "Save",
        ["Cancel"] = "Cancel",
        ["CopyCode"] = "Copy code",
        ["SaveCodeAs"] = "Save as…",
        ["RewindEllipsis"] = "Rewind…",
        ["BypassTitle"] = "Allow Bypass Permissions?",
        ["BypassMessage"] = "The agent will edit files, run commands and use tools without asking you first, with your user's access to this PC. Only use it in folders you trust. You won't be asked again, and new sessions will start in this mode until you pick another.",
        ["BypassConsent"] = "Confirm that D1V may run the agent with Bypass Permissions",
        ["BypassConfirm"] = "Bypass Permissions",
        ["NewAnswer"] = "The agent answered",
        ["NeedsApproval"] = "The agent needs your approval",
        ["Model"] = "Model",
        ["Effort"] = "Effort",
        ["Permissions"] = "Permissions",
        ["Remove"] = "Remove",
        ["Conversation"] = "Conversation",
        ["MessageField"] = "Message",
        ["SpeechUnavailable"] = "Reading aloud is not available on this PC.",
        ["DropToAttach"] = "Drop files to attach",
        ["Preparing"] = "Preparing…",
        ["SessionLoading"] = "Loading…",
        ["BackgroundResult"] = "Background result",
        ["ShowTask"] = "Show Task",
        ["CopyAnswer"] = "Copy answer",
        ["CodeSaved"] = "Saved {0}",
        ["SaveFailed"] = "Could not save the file: {0}",
        ["ProposedPlan"] = "Proposed Plan",
        ["StartWorking"] = "Start Working",
        ["ChangePlan"] = "Change the Plan",
        ["ChangePlanHelp"] = "Write what to change. The agent answers with a new plan.",
        ["BrowserOpenFailed"] = "Could not open the browser. Open this address yourself: {0}",
        ["FolderOpenFailed"] = "Could not open the folder: {0}",
    };

    public static string Get(string key)
    {
        if (Lookup?.Invoke(key) is { Length: > 0 } translated) return translated;
        return English.TryGetValue(key, out var english) ? english : key;
    }

    public static string Format(string key, params object?[] args) => string.Format(CultureInfo.CurrentCulture, Get(key), args);
}
