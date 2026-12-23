using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Transcript;

// Port of LocalStepGroup.swift: quiet steps (thinking, reads, searches, commands, browser reads,
// step-list updates) collapse into one summary row per run, "Read 3 files, ran a command".

/// <summary>What a quiet step did. The order sorts the parts of a summary.</summary>
public enum LocalStepKind { Message, Read, Search, Command, /* a background task ended */ Task, Browse, Computer, Todo, Other, Thought }

public static class LocalStepKinds
{
    private static readonly Dictionary<string, LocalStepKind> ToolKinds = Build();

    private static Dictionary<string, LocalStepKind> Build()
    {
        var kinds = new Dictionary<string, LocalStepKind>(StringComparer.Ordinal);
        foreach (var name in new[] { "read", "read_file", "view", "view_file", "cat", "ls", "list", "list_dir", "list_directory", "list_files" }) kinds[name] = LocalStepKind.Read;
        foreach (var name in new[] { "glob", "grep", "search", "find", "find_files", "codebase_search", "web_search" }) kinds[name] = LocalStepKind.Search;
        foreach (var name in new[] { "shell", "run", "bash", "exec", "run_command", "task_output" }) kinds[name] = LocalStepKind.Command;
        foreach (var name in new[] { "web_fetch", "fetch", "browser_open" }) kinds[name] = LocalStepKind.Browse;
        foreach (var name in new[] { "todo", "todo_write", "update_plan", "update_todos" }) kinds[name] = LocalStepKind.Todo;
        kinds[LocalSessionBusCall.ListTool] = LocalStepKind.Other;
        return kinds;
    }

    /// <summary>The kind of a tool call, null when it is shown on its own row.</summary>
    public static LocalStepKind? Of(string toolName)
    {
        if (ToolKinds.TryGetValue(toolName, out var kind)) return kind;
        if (toolName.StartsWith("chrome_", StringComparison.Ordinal)) return LocalStepKind.Browse;
        if (toolName.StartsWith("computer_", StringComparison.Ordinal)) return LocalStepKind.Computer;
        return null;
    }
}

/// <summary>How the rows of a segment are shown.</summary>
public enum LocalSegmentKind { Row, Steps, Edits }

/// <summary>A run of rows shown as one: a single row, consecutive quiet steps of one agent's turn, or its consecutive file edits. <c>[Start, End)</c> of the items.</summary>
public readonly record struct LocalTranscriptSegment(int Start, int End, LocalSegmentKind Kind, long Id)
{
    public int Count => End - Start;
    public bool IsStepGroup => Kind == LocalSegmentKind.Steps;

    internal static LocalSegmentKind KindOf(LocalTranscriptItem item) =>
        item.StepKind is not null ? LocalSegmentKind.Steps
        : item.Kind is LocalTranscriptKind.Tool { Call.IsEdit: true } ? LocalSegmentKind.Edits
        : LocalSegmentKind.Row;

    /// <summary>Adds row <paramref name="index"/> (the row after the last segment): it joins the trailing group when both are quiet steps of the same agent and turn.</summary>
    internal static void Append(int index, IReadOnlyList<LocalTranscriptItem> items, List<LocalTranscriptSegment> segments)
    {
        var item = items[index];
        var kind = KindOf(item);
        // A message from another session opens the turn that answers it: the main agent's steps
        // right after it join its group, "Received a message, ran 2 commands". A background
        // task's note belongs to no turn: it joins the steps before and after it.
        var previousKind = index > 0 ? items[index - 1].StepKind : null;
        bool joins;
        if (previousKind is LocalStepKind.Message or LocalStepKind.Task)
            joins = !item.IsFromSubagent;
        else if (item.StepKind == LocalStepKind.Task)
            joins = previousKind is not null && !items[index - 1].IsFromSubagent && !item.IsFromSubagent;
        else
            joins = index > 0 && items[index - 1].AgentPath == item.AgentPath && items[index - 1].StepTurnId == item.StepTurnId;
        if (kind != LocalSegmentKind.Row && segments.Count > 0 && segments[^1] is var last && last.Kind == kind && last.End == index && joins)
            segments[^1] = last with { End = index + 1 };
        else
            segments.Add(new LocalTranscriptSegment(index, index + 1, kind, item.Seq));
    }

    /// <summary>Segments of a whole transcript.</summary>
    public static List<LocalTranscriptSegment> Build(IReadOnlyList<LocalTranscriptItem> items)
    {
        var segments = new List<LocalTranscriptSegment>();
        for (var i = 0; i < items.Count; i++) Append(i, items, segments);
        return segments;
    }
}

/// <summary>One collapsed run of quiet steps: counts per kind, failures, and the texts of its summary row, live label and step rows.</summary>
public sealed class LocalStepGroup
{
    /// <summary>Longest command named in a summary; a longer one reads "ran a command".</summary>
    public const int NamedCommandLength = 40;

    public sealed record Step(LocalTranscriptItem Item, LocalStepKind Kind, int? ThoughtSeconds)
    {
        public long Id => Item.Seq;
        public LocalToolCallEntry? Call => Item.Kind is LocalTranscriptKind.Tool t ? t.Call : null;
        public bool IsRunning => Call?.IsRunning ?? false;
        public bool HasFailed => Item.Kind is LocalTranscriptKind.TaskNote note ? LocalTaskNote.Failed(note.Text) : Call?.HasFailed ?? false;

        /// <summary>The call never ran: the user declined it, the permission mode or the sandbox refused it.</summary>
        public bool IsRefused => Call?.Result?.Status == LocalToolStatus.Denied;

        /// <summary>Why it was refused, in a few words for the collapsed row; null when it was not refused.</summary>
        public string? RefusalReason => IsRefused ? LocalStepGroup.ShortRefusal(Call!.Result!.Output) : null;

        /// <summary>The file a read step names, null when it reads a folder like "." or names nothing.</summary>
        internal string? ReadTarget
        {
            get
            {
                if (Kind != LocalStepKind.Read || Call is null) return null;
                var trimmed = FileName(Call.Path ?? Call.Subject ?? "").Trim();
                return trimmed is "" or "." or "/" or ".." ? null : trimmed;
            }
        }

        /// <summary>A one-line command short enough to name in a summary.</summary>
        internal string? ShortCommand
        {
            get
            {
                if (Kind != LocalStepKind.Command || Call?.Arguments["command"]?.StringValue is not { } command) return null;
                var trimmed = command.Trim();
                return trimmed.Length == 0 || trimmed.Contains('\n') || trimmed.Length > NamedCommandLength ? null : trimmed;
            }
        }

        /// <summary>The step's row title: "Read README.md", or while it runs "Reading README.md…".</summary>
        public string Title(bool running = false)
        {
            if (Call is not { } call)
            {
                if (Kind == LocalStepKind.Message) return L.T("Received a message");
                if (Item.Kind is LocalTranscriptKind.TaskNote note)
                {
                    var parsed = LocalTaskNote.Parse(note.Text);
                    return parsed.Title ?? parsed.Status;
                }
                return ThoughtSeconds is { } seconds ? L.T("Thought for {0}s", seconds) : L.T("Thought");
            }
            switch (Kind)
            {
                case LocalStepKind.Read:
                    var target = FileName(call.Path ?? call.Subject ?? "");
                    return running ? L.T("Reading {0}…", target) : L.T("Read {0}", target);
                case LocalStepKind.Search:
                    var pattern = call.Arguments["pattern"]?.StringValue ?? call.Arguments["query"]?.StringValue ?? call.Subject ?? "";
                    return running ? L.T("Searching for {0}…", pattern) : L.T("Searched for {0}", pattern);
                case LocalStepKind.Command:
                    // A running label already ends in "…".
                    var command = FirstLine(call.Arguments["command"]?.StringValue ?? call.Subject ?? call.Name ?? "", running ? "" : " …");
                    return running ? L.T("Running {0}…", command) : L.T("Ran {0}", command);
                case LocalStepKind.Browse:
                    return running ? L.T("Using the browser…") : L.T("Used the browser");
                case LocalStepKind.Computer:
                    return ComputerTitle(call, running);
                case LocalStepKind.Todo:
                    return running ? L.T("Updating the steps…") : L.T("Updated the steps");
                default:
                    var name = call.Name ?? "";
                    return running ? L.T("Running {0}…", name) : L.T("Used {0}", name);
            }
        }
    }

    public LocalStepGroup(IEnumerable<LocalTranscriptItem> items, long? previousAt)
    {
        var steps = new List<Step>();
        var before = previousAt;
        foreach (var item in items)
        {
            if (item.StepKind is not { } kind) continue;
            int? seconds = null;
            if (kind == LocalStepKind.Thought && before is { } b && item.At > b)
            {
                var whole = (int)((item.At - b) / 1000);
                seconds = whole >= 1 ? whole : null;
            }
            var step = new Step(item, kind, seconds);
            steps.Add(step);
            before = item.At;
            StartedAt ??= kind == LocalStepKind.Thought ? Math.Min(previousAt ?? item.At, item.At) : item.At;
            var end = step.Call?.FinishedAt ?? item.At;
            EndedAt = Math.Max(EndedAt ?? end, end);
        }
        Steps = steps;
    }

    public IReadOnlyList<Step> Steps { get; }

    /// <summary>When the first step began: the row before a leading thought, else the first step. Null for an empty group.</summary>
    public long? StartedAt { get; }

    /// <summary>When the last step ended: the latest result, or the latest row when none is newer.</summary>
    public long? EndedAt { get; }

    public long? Duration => StartedAt is { } s && EndedAt is { } e && e >= s ? e - s : null;

    public IReadOnlyDictionary<LocalStepKind, int> Counts
    {
        get
        {
            var counts = new Dictionary<LocalStepKind, int>();
            foreach (var step in Steps) counts[step.Kind] = counts.GetValueOrDefault(step.Kind) + 1;
            return counts;
        }
    }

    // Match successful image attachments only. Use the resolved local path from
    // read, never a remote URI or UNC share supplied in a tool argument.
    public string? ImageReadPath
    {
        get
        {
            const string prefix = "Image read successfully: ";
            for (int i = Steps.Count - 1; i >= 0; i--)
            {
                var step = Steps[i];
                if (step.Kind != LocalStepKind.Read || step.Call?.Result is not { Status: LocalToolStatus.Ok } result ||
                    result.Detail?["media_type"]?.StringValue?.StartsWith("image/", StringComparison.Ordinal) != true ||
                    !result.Output.StartsWith(prefix, StringComparison.Ordinal)) continue;
                var end = result.Output.IndexOfAny(['\r', '\n'], prefix.Length);
                var path = result.Output[prefix.Length..(end < 0 ? result.Output.Length : end)];
                if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) path = path[4..];
                if (path.Length > 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] is '\\' or '/') return path;
            }
            return null;
        }
    }

    public int FailedCount => Steps.Count(s => s.HasFailed);
    public int RefusedCount => Steps.Count(s => s.IsRefused);
    public IReadOnlyList<Step> FailedSteps => Steps.Where(s => s.HasFailed).ToList();
    public bool IsRunning => Steps.Any(s => s.IsRunning);

    /// <summary>Past-tense summary from the counts per kind: "Read 3 files, ran 2 searches, and thought".</summary>
    /// <summary>
    /// Past-tense summary from the counts per kind: "Read 3 files, ran 2 searches, and thought".
    /// Refused calls did not run, so they are left out of it; a group of refused calls only reads
    /// "Refused: &lt;reason&gt;".
    /// </summary>
    public string Summary
    {
        get
        {
            var ran = Steps.Where(s => !s.IsRefused).ToList();
            if (ran.Count == 0 && Steps.Count > 0) return RefusalSummary!;
            var counts = new Dictionary<LocalStepKind, int>();
            foreach (var step in ran) counts[step.Kind] = counts.GetValueOrDefault(step.Kind) + 1;
            var parts = counts.Keys.Order().Select(kind => Part(kind, counts[kind], ran.FirstOrDefault(s => s.Kind == kind))).ToList();
            return L.CapitalizeFirst(L.JoinList(parts));
        }
    }

    /// <summary>"Refused: &lt;reason&gt;" for one refused call, "2 refused" for more; null when none was.</summary>
    public string? RefusalSummary
    {
        get
        {
            var refused = Steps.Where(s => s.IsRefused).ToList();
            return refused.Count switch
            {
                0 => null,
                1 => L.T("Refused: {0}", refused[0].RefusalReason ?? ""),
                _ => L.T("{0} refused", refused.Count),
            };
        }
    }

    /// <summary>
    /// What went wrong, shown in parentheses after the summary: "1 failed", "Refused: you
    /// declined it", or both. Null when nothing failed, and when the summary itself is the refusal.
    /// </summary>
    public string? FailureSummary
    {
        get
        {
            var failed = Steps.Count(s => s.HasFailed && !s.IsRefused);
            var parts = new List<string>(2);
            if (failed > 0) parts.Add(L.T("{0} failed", failed));
            if (Steps.Any(s => !s.IsRefused) && RefusalSummary is { } refusal) parts.Add(refusal);
            return parts.Count == 0 ? null : string.Join(", ", parts);
        }
    }

    /// <summary>
    /// A refusal's message to the model, cut down for a collapsed row: "you declined it", or the
    /// reason after "Permission denied:" / "Error:", first line only, at most 80 characters.
    /// </summary>
    public static string ShortRefusal(string output)
    {
        var text = output.Trim();
        if (text.StartsWith("The user declined", StringComparison.OrdinalIgnoreCase)) return L.T("you declined it");
        foreach (var prefix in new[] { "Permission denied:", "Error:", "rejected:", "Refused:" })
            if (text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) { text = text[prefix.Length..].TrimStart(); break; }
        var newline = text.IndexOf('\n');
        if (newline >= 0) text = text[..newline].TrimEnd();
        if (text.Length == 0) return L.T("not allowed");
        return text.Length <= 80 ? text : text[..79].TrimEnd() + "…";
    }

    /// <summary>The summary with the failures, as read by a screen reader.</summary>
    public string FullSummary => FailureSummary is { } failures ? Summary + " (" + failures + ")" : Summary;

    /// <summary>The step in progress, "Reading README.md…": the last running tool call, null when none is.</summary>
    public string? LiveLabel => Steps.LastOrDefault(s => s.IsRunning)?.Title(running: true);

    private static string Part(LocalStepKind kind, int count, Step? single) => kind switch
    {
        LocalStepKind.Message => count == 1 ? L.T("received a message") : L.T("received {0} messages", count),
        LocalStepKind.Read => count == 1 && single?.ReadTarget is { } name ? L.T("read {0}", name)
            : count == 1 ? L.T("read a file") : L.T("read {0} files", count),
        LocalStepKind.Search => count == 1 ? L.T("ran a search") : L.T("ran {0} searches", count),
        LocalStepKind.Command => count == 1 && single?.ShortCommand is { } command ? L.T("ran {0}", command)
            : count == 1 ? L.T("ran a command") : L.T("ran {0} commands", count),
        LocalStepKind.Task => count == 1 ? L.T("a background task ended") : L.T("{0} background tasks ended", count),
        LocalStepKind.Browse => count == 1 ? L.T("used the browser") : L.T("used the browser {0} times", count),
        LocalStepKind.Computer => count == 1 ? L.T("used an app") : L.T("took {0} steps in apps", count),
        LocalStepKind.Todo => L.T("updated the steps"),
        LocalStepKind.Other => count == 1 ? L.T("used a tool") : L.T("used {0} tools", count),
        _ => L.T("thought"),
    };

    /// <summary>"Clicking “Save” in Notes…", "Read the window of Notes".</summary>
    internal static string ComputerTitle(LocalToolCallEntry call, bool running)
    {
        var app = call.Arguments["app"]?.StringValue ?? "";
        switch (call.Name)
        {
            case ComputerUseNames.Act:
                var actions = call.Arguments["actions"]?.ArrayValue;
                var first = actions is { Count: > 0 } ? actions[0] : call.Arguments;
                var count = actions?.Count ?? 1;
                var label = ComputerUseNames.ActionLabel(first) ?? L.T("Acting");
                var more = count > 1 ? L.T(" (+{0} more)", count - 1) : "";
                return running ? L.T("{0} in {1}…{2}", label, app, more) : L.T("{0} in {1}{2}", label, app, more);
            case ComputerUseNames.Snapshot:
                return running ? L.T("Reading the window of {0}…", app) : L.T("Read the window of {0}", app);
            case ComputerUseNames.Screenshot:
                return running ? L.T("Looking at {0}…", app) : L.T("Looked at {0}", app);
            case ComputerUseNames.RequestAccess:
                var apps = call.Arguments["apps"]?.ArrayValue is { } list ? string.Join(", ", list.Select(a => a.StringValue).Where(a => a is not null)) : app;
                return running ? L.T("Asking to use {0}…", apps) : L.T("Asked to use {0}", apps);
            default:
                return running ? L.T("Listing apps…") : L.T("Listed apps");
        }
    }

    /// <summary>The last path component, or the path itself when it has none (".", "/").</summary>
    internal static string FileName(string path)
    {
        var name = PathText.LastComponent(path);
        return name is "" or "." or "/" ? path : name;
    }

    /// <summary>The first line of a command, followed by <paramref name="more"/> when more lines follow.</summary>
    internal static string FirstLine(string text, string more = " …")
    {
        var trimmed = text.Trim();
        var newline = trimmed.IndexOf('\n');
        return newline < 0 ? trimmed : trimmed[..newline] + more;
    }
}

/// <summary>What a background task's note to the session says: the title, how it ended, the output.</summary>
public sealed record LocalTaskNote(string? Title, string Status, string Detail)
{
    public static LocalTaskNote Parse(string text)
    {
        var trimmed = text.Trim();
        var newline = trimmed.IndexOf('\n');
        var head = (newline < 0 ? trimmed : trimmed[..newline]).TrimEnd('\r');
        var detail = newline < 0 ? "" : trimmed[(newline + 1)..].Trim();
        const string prefix = "Background task \"";
        if (head.StartsWith(prefix, StringComparison.Ordinal))
        {
            var close = head.IndexOf("\" (task_", prefix.Length, StringComparison.Ordinal);
            if (close < 0) close = head.IndexOf("\" (", prefix.Length, StringComparison.Ordinal);
            var paren = close < 0 ? -1 : head.IndexOf(") ", close + 3, StringComparison.Ordinal);
            if (paren >= 0)
            {
                var status = head[(paren + 2)..];
                if (status.EndsWith('.')) status = status[..^1];
                return new LocalTaskNote(head[prefix.Length..close], status, detail);
            }
        }
        return new LocalTaskNote(null, head, detail);
    }

    /// <summary>The task did not end well: it failed, timed out, was lost or stopped with a non-zero exit code.</summary>
    public static bool Failed(string text)
    {
        var status = Parse(text).Status.ToLowerInvariant();
        if (status.Contains("fail") || status.Contains("timed out") || status.Contains("lost") || status.Contains("killed")) return true;
        var at = status.IndexOf("exit code ", StringComparison.Ordinal);
        if (at < 0) return false;
        var code = new string(status.Skip(at + "exit code ".Length).TakeWhile(c => char.IsAsciiDigit(c) || c == '-').ToArray());
        return code.Length > 0 && code != "0";
    }
}

/// <summary>Tool names of the daemon's computer-use provider, and the labels of their actions (ComputerUseRules.swift).</summary>
public static class ComputerUseNames
{
    public const string ListApps = "computer_list_apps";
    public const string RequestAccess = "computer_request_access";
    public const string Snapshot = "computer_snapshot";
    public const string Screenshot = "computer_screenshot";
    public const string Act = "computer_act";

    /// <summary>
    /// "Clicking", "Typing “hello”", …: the label of an action as ComputerAction.label(target: nil)
    /// gives it; null when the action would not pass the provider's checks (the title then reads "Acting").
    /// </summary>
    public static string? ActionLabel(JsonValue action)
    {
        var name = action["action"]?.StringValue;
        var hasRef = action["ref"]?.StringValue is { Length: > 0 };
        var hasPoint = Number(action["x"]) is not null && Number(action["y"]) is not null;
        var text = action["text"]?.StringValue;
        switch (name)
        {
            case "click": return hasRef || hasPoint ? L.T("Clicking") : null;
            case "double_click": return hasRef || hasPoint ? L.T("Double-clicking") : null;
            case "right_click": return hasRef || hasPoint ? L.T("Right-clicking") : null;
            case "type": return string.IsNullOrEmpty(text) ? null : L.T("Typing “{0}”", Preview(text));
            case "set_value": return hasRef && text is not null ? L.T("Typing “{0}”", Preview(text)) : null;
            case "press":
                return action["keys"]?.StringValue is { } keys && KeyDisplay(keys) is { } display ? L.T("Pressing {0}", display) : null;
            case "scroll":
                return (action["direction"]?.StringValue ?? "down") is "up" or "down" or "left" or "right" ? L.T("Scrolling") : null;
            case "menu":
                var path = action["menu"]?.ArrayValue?.Select(m => m.StringValue).Where(m => m is not null).ToList() ?? [];
                return path.Count == 0 ? null : L.T("Choosing {0}", string.Join(" › ", path));
            case "copy": return L.T("Copying the selection");
            case "launch": return L.T("Opening the app");
            case "wait": return L.T("Waiting");
            default: return null;
        }
    }

    /// <summary>A number, or a string that reads as one (JSONValue.number).</summary>
    private static double? Number(JsonValue? value) => value?.Kind switch
    {
        JsonType.Number => value!.DoubleValue,
        JsonType.String => double.TryParse(value.StringValue, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var d) ? d : null,
        _ => null,
    };

    /// <summary>The first <paramref name="limit"/> − 1 characters (grapheme clusters) and "…" when longer.</summary>
    internal static string Preview(string text, int limit = 24)
    {
        var flat = text.Replace("\n", " ");
        var info = new System.Globalization.StringInfo(flat);
        return info.LengthInTextElements > limit ? info.SubstringByTextElements(0, limit - 1) + "…" : flat;
    }

    private static readonly HashSet<string> KeyNames = new(StringComparer.Ordinal)
    {
        "a", "s", "d", "f", "h", "g", "z", "x", "c", "v", "b", "q", "w", "e", "r", "y", "t", "1", "2", "3", "4", "6", "5", "=", "9",
        "7", "-", "8", "0", "]", "o", "u", "[", "i", "p", "l", "j", "'", "k", ";", "\\", ",", "/", "n", "m", ".", "`",
        "return", "enter", "tab", "space", "delete", "backspace", "escape", "esc", "forwarddelete", "home", "end", "pageup", "pagedown",
        "left", "right", "down", "up", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
        "arrowleft", "arrowright", "arrowdown", "arrowup",
    };

    private static readonly Dictionary<string, string> KeySymbols = new(StringComparer.Ordinal)
    {
        ["return"] = "Enter", ["enter"] = "Enter", ["tab"] = "Tab", ["space"] = "Space", ["delete"] = "Backspace", ["backspace"] = "Backspace",
        ["escape"] = "Esc", ["esc"] = "Esc", ["forwarddelete"] = "Delete", ["left"] = "←", ["right"] = "→", ["down"] = "↓", ["up"] = "↑",
        ["arrowleft"] = "←", ["arrowright"] = "→", ["arrowdown"] = "↓", ["arrowup"] = "↑", ["pageup"] = "Page Up", ["pagedown"] = "Page Down",
        ["home"] = "Home", ["end"] = "End",
    };

    /// <summary>
    /// A key chord the way Windows writes it ("Ctrl+Shift+N"), null when it does not parse. The
    /// agent may name Mac keys (cmd, option, ⌘): they are shown as the Windows keys they map to.
    /// </summary>
    internal static string? KeyDisplay(string raw)
    {
        var parts = raw.ToLowerInvariant().Split(['+', ' '], StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0) return null;
        var names = new List<string>();
        foreach (var modifier in parts[..^1])
        {
            switch (modifier)
            {
                case "ctrl" or "control" or "⌃" or "cmd" or "command" or "⌘": names.Add("Ctrl"); break;
                case "shift" or "⇧": names.Add("Shift"); break;
                case "alt" or "option" or "opt" or "⌥": names.Add("Alt"); break;
                case "meta" or "super" or "win" or "windows": names.Add("Win"); break;
                case "fn": names.Add("Fn"); break;
                default: return null;
            }
        }
        var key = parts[^1];
        if (!KeyNames.Contains(key)) return null;
        names.Add(KeySymbols.TryGetValue(key, out var symbol) ? symbol : key.ToUpperInvariant());
        return string.Join("+", names.Distinct());
    }
}

/// <summary>Compact elapsed times: "42s", "3m 05s", "1h 02m" (zh: "42 秒", "3 分 05 秒", "1 小时 02 分").</summary>
public static class LocalDurationFormat
{
    /// <summary>Milliseconds as a compact duration, rounded down to the second (or minute past an hour).</summary>
    public static string Compact(long milliseconds)
    {
        var seconds = Math.Max(0, milliseconds / 1000);
        if (seconds < 60) return L.T("{0}s", seconds);
        if (seconds < 3600) return L.T("{0}m {1}s", seconds / 60, (seconds % 60).ToString("00"));
        return L.T("{0}h {1}m", seconds / 3600, (seconds % 3600 / 60).ToString("00"));
    }

    /// <summary>The compact duration when it is a second or more, else null (not worth showing).</summary>
    public static string? Shown(long? milliseconds) => milliseconds is { } ms && ms >= 1000 ? Compact(ms) : null;

    /// <summary>Milliseconds since 1970 of <paramref name="time"/>, the clock events use.</summary>
    public static long Millis(DateTimeOffset time) => time.ToUnixTimeMilliseconds();
}
