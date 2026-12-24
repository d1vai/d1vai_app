using System.Globalization;
using Microsoft.Windows.ApplicationModel.Resources;

namespace D1V.Controls;

/// <summary>
/// Localised strings of the controls, from <c>Strings/&lt;language&gt;/Resources.resw</c> (English and
/// Simplified Chinese). Lookups go through MRT Core with the library's resource subtree. When the
/// app's resources.pri lacks the library's strings (a host that did not merge them), the English
/// text built into <see cref="Fallback"/> is used, so a control never shows a raw key.
/// </summary>
public static class Strings
{
    private static ResourceManager? _manager;
    private static ResourceMap? _map;
    private static ResourceContext? _context;
    private static bool _failed;
    private static string? _language;
    private static readonly Dictionary<string, string> Cache = new();

    /// <summary>
    /// Overrides the UI language ("en-US", "zh-Hans"); null follows the app. The gallery uses it to
    /// render both languages.
    /// </summary>
    public static string? Language
    {
        get => _language;
        set
        {
            _language = value;
            D1V.Controls.Text.DurationFormat.Language = value;
            _context = null;
            lock (Cache) Cache.Clear();
        }
    }

    /// <summary>The string for <paramref name="key"/>, e.g. <c>Strings.Get("Copy")</c>.</summary>
    public static string Get(string key)
    {
        lock (Cache)
        {
            if (Cache.TryGetValue(key, out var cached)) return cached;
        }
        var value = Lookup(key) ?? (Fallback.TryGetValue(key, out var english) ? english : key);
        lock (Cache) Cache[key] = value;
        return value;
    }

    /// <summary>A format string from the resources filled with <paramref name="args"/>.</summary>
    public static string Format(string key, params object[] args) => string.Format(CultureInfo.CurrentCulture, Get(key), args);

    private static string? Lookup(string key)
    {
        if (_failed) return null;
        try
        {
            _manager ??= new ResourceManager();
            _map ??= _manager.MainResourceMap.TryGetSubtree("D1V.Controls/Resources") ?? _manager.MainResourceMap.TryGetSubtree("Resources");
            if (_map is null)
            {
                _failed = true;
                return null;
            }
            if (_context is null)
            {
                _context = _manager.CreateResourceContext();
                if (_language is not null) _context.QualifierValues["Language"] = _language;
            }
            return _map.TryGetValue(key, _context)?.ValueAsString;
        }
        catch
        {
            _failed = true;
            return null;
        }
    }

    /// <summary>English strings, the same as Strings/en-US/Resources.resw.</summary>
    internal static readonly Dictionary<string, string> Fallback = new()
    {
        ["Copy"] = "Copy",
        ["Copied"] = "Copied",
        ["CopyCode"] = "Copy code",
        ["CopyDiff"] = "Copy diff",
        ["CopyLine"] = "Copy line",
        ["SelectAll"] = "Select all",
        ["ForkFromHere"] = "Fork from here",
        ["ForkDetail"] = "Starts a new session from this point. This one stays as it is.",
        ["ForkUnavailable"] = "Fork is unavailable while the agent is working",
        ["Rewind"] = "Rewind",
        ["RewindDetail"] = "Goes back to before this message and puts it in the message field. Files stay as they are.",
        ["RewindUnavailable"] = "Rewind is unavailable while the agent is working",
        ["Edit"] = "Edit",
        ["EditDetail"] = "Saving sends this as your latest message and restarts from here.",
        ["EditUnavailable"] = "Edit is unavailable while the agent is working",
        ["EditMessage"] = "Edit message",
        ["Save"] = "Save",
        ["Cancel"] = "Cancel",
        ["ReadAloud"] = "Read aloud",
        ["StopReading"] = "Stop reading",
        ["AskInSideChat"] = "Ask in side chat",
        ["SideChatDetail"] = "Asks a quick question on the side. This conversation is not interrupted.",
        ["FromPhoneOrWeb"] = "From your phone or the web",
        ["Tool"] = "Tool",
        ["Thought"] = "Thought",
        ["Expanded"] = "Expanded",
        ["Collapsed"] = "Collapsed",
        ["Output"] = "Output",
        ["Command"] = "Command",
        ["NoOutput"] = "No output",
        ["Running"] = "Running",
        ["Succeeded"] = "Succeeded",
        ["Failed"] = "Failed",
        ["Denied"] = "Denied",
        ["Steps"] = "Steps",
        ["StepsDone"] = "{0} of {1} steps done",
        ["Done"] = "Done",
        ["InProgress"] = "In progress",
        ["NotStarted"] = "Not started",
        ["AllowOnce"] = "Allow Once",
        ["AllowShortcutHint"] = "Ctrl+Shift+A goes to a waiting request",
        ["Allow"] = "Allow",
        ["AlwaysAllow"] = "Always Allow",
        ["AlwaysAllowDetail"] = "Allows {0} on {1} without asking again",
        ["Reject"] = "Reject",
        ["RejectWithNote"] = "Reject with Note",
        ["RejectWithNoteEllipsis"] = "Reject with Note…",
        ["RejectDetail"] = "Rejects this call and stops the turn",
        ["RejectWithNoteDetail"] = "Rejects this call; the agent continues with your note",
        ["NotePlaceholder"] = "Tell the agent what to do instead…",
        ["RejectWithoutNoteHint"] = "Rejecting without a note stops the turn.",
        ["RejectWithNoteHint"] = "The agent will continue with your note. Ctrl+Enter to send.",
        ["ConfirmOnThisPC"] = "Confirm on this PC",
        ["Allowed"] = "Allowed",
        ["AllowedAlways"] = "Always allowed",
        ["Rejected"] = "Rejected",
        ["WhereThingsStand"] = "Where things stand",
        ["EarlierMessagesSummarized"] = "Earlier messages summarized",
        ["ForkedFrom"] = "Forked from {0}",
        ["SessionIdle"] = "Session is idle",
        ["Queued"] = "Queued",
        ["Sending"] = "Sending…",
        ["NotSentYet"] = "Not sent yet",
        ["SendNow"] = "Send now",
        ["SendNowDetail"] = "The agent reads it before its next step instead of after this turn.",
        ["CancelAndEdit"] = "Cancel and edit",
        ["CancelAndEditDetail"] = "Takes the message back and puts it in the message field.",
        ["MessagePlaceholder"] = "Message the agent, / for commands, @ for files…",
        ["SteerPlaceholder"] = "Steer the agent, Ctrl+Enter to queue",
        ["Send"] = "Send",
        ["SendWhileRunning"] = "Enter sends now, Ctrl+Enter queues until the turn ends",
        ["Stop"] = "Stop",
        ["StopDetail"] = "Stops the agent (Esc)",
        ["AddAttachments"] = "Add attachments",
        ["AddFilesOrPhotos"] = "Add Files or Photos…",
        ["PasteFromClipboard"] = "Paste from Clipboard",
        ["TakeScreenshot"] = "Take Screenshot",
        ["DropToAttach"] = "Drop to attach",
        ["Remove"] = "Remove",
        ["RemoveAttachment"] = "Remove {0}",
        ["Attachment"] = "Attachment {0}",
        ["Suggestions"] = "Suggestions",
        ["SearchingFiles"] = "Searching files…",
        ["Dismiss"] = "Dismiss",
        ["Model"] = "Model",
        ["Permissions"] = "Permissions",
        ["Open"] = "Open",
        ["Close"] = "Close",
        ["CloseTab"] = "Close {0}",
        ["NewTab"] = "New tab",
        ["Changes"] = "Changes",
        ["Files"] = "Files",
        ["Terminal"] = "Terminal",
        ["Tasks"] = "Tasks",
        ["Preview"] = "Preview",
        ["NoChanges"] = "No changes yet",
        ["NoChangesDetail"] = "Files the agent edits show up here.",
        ["FilterFiles"] = "Filter files",
        ["NoMatchingFiles"] = "No matching files",
        ["Loading"] = "Loading…",
        ["BinaryFile"] = "This file can't be previewed.",
        ["FileTooLarge"] = "This file is too large to preview.",
        ["NoTasks"] = "No background tasks",
        ["NoTasksDetail"] = "Dev servers, builds and subagents the agent starts appear here.",
        ["Restart"] = "Restart",
        ["ShowOutput"] = "Show output",
        ["ExitCode"] = "Exit code {0}",
        ["Cpu"] = "CPU {0}",
        ["Memory"] = "{0} MB",
        ["SearchSessions"] = "Search sessions",
        ["NoSessions"] = "No sessions yet",
        ["NoSessionsDetail"] = "Start a session to have the agent work in a folder.",
        ["NoResults"] = "No results",
        ["NoResultsDetail"] = "No session matches “{0}”.",
        ["NewSession"] = "New session",
        ["NeedsYou"] = "Needs you",
        ["Working"] = "Working",
        ["Interrupted"] = "Interrupted",
        ["Forks"] = "{0} forks",
        ["Subtasks"] = "{0} subtasks",
        ["More"] = "More",
        ["AskAgentEmpty"] = "Ask the agent to do something in this folder.",
        ["Image"] = "Image {0}",
        ["Mentions"] = "Mentions {0}",
        ["Lines"] = "{0} lines",
        ["DiffSummary"] = "{0} additions, {1} deletions",
        ["Thinking"] = "Thinking",
        ["LiveStatus"] = "{0}, {1}",
        ["Agent"] = "Agent",
        ["You"] = "You",
        ["Error"] = "Error",
        ["Retry"] = "Retry",
        ["ShowDetails"] = "Details",
        ["RenderFailed"] = "This part of the conversation could not be shown.",
        ["HideDetails"] = "Hide details",
        ["PartialAnswer"] = "Partial answer: the turn stopped before it finished",
        ["Code"] = "Code",
        ["OpenLink"] = "Open link",
        ["CopyLink"] = "Copy link",
        ["Table"] = "Table",
        ["ScrollLeft"] = "Scroll left",
        ["ScrollRight"] = "Scroll right",
        ["Pending"] = "Pending",
        ["JustNow"] = "just now",
        ["MinuteAgo"] = "{0} minute ago",
        ["MinutesAgo"] = "{0} minutes ago",
        ["HourAgo"] = "{0} hour ago",
        ["HoursAgo"] = "{0} hours ago",
        ["DayAgo"] = "{0} day ago",
        ["DaysAgo"] = "{0} days ago",
        ["AddAttachmentsDetail"] = "Files, folders and images. You can also paste or drop them here.",
        ["AddTab"] = "Open a tab",
        ["Archive"] = "Archive",
        ["ChangedFileName"] = "{0}, {1} added, {2} removed",
        ["FileChanged"] = "{0} file changed",
        ["FilesChanged"] = "{0} files changed",
        ["Fork"] = "Fork",
        ["ForkCount"] = "{0} forks",
        ["HideOutput"] = "Hide output",
        ["Idle"] = "Idle",
        ["Message"] = "Message",
        ["MoreTabs"] = "{0} more tabs",
        ["NewSessionIn"] = "New session in {0}",
        ["NoFileSelected"] = "No file selected",
        ["OpenInBrowser"] = "Open in browser",
        ["PreviewTruncated"] = "Showing the first 2 MB of this file.",
        ["Rename"] = "Rename",
        ["RunningTaskCount"] = "{0} running tasks",
        ["Selected"] = "Selected",
        ["SendSteer"] = "Send to the running turn",
        ["SendSteerDetail"] = "Enter adds it to what the agent is doing now. Ctrl+Enter queues it for after.",
        ["Starting"] = "Starting",
        ["StopTask"] = "Stop",
        ["Stopped"] = "Stopped",
        ["SubtaskCount"] = "{0} subtasks",
        ["Tabs"] = "Tabs",
        ["WaitingForYou"] = "Waiting for you",
    };
}
