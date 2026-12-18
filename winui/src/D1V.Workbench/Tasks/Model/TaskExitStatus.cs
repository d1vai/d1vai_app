using System.Collections.Concurrent;
using System.Globalization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.Tasks;

/// <summary>
/// Readable exit statuses. A Windows process that ends from an exception or a console close reports
/// an NTSTATUS as its exit code, which reads as a large negative number (-1073741510); the common ones
/// get a name, the others are shown in hex (0xC0000135), and ordinary codes stay "exit 1".
/// </summary>
public static class TaskExitStatus
{
    /// <summary>NTSTATUS codes a task commonly ends with, and the string key that names each.</summary>
    private static readonly IReadOnlyDictionary<uint, string> Known = new Dictionary<uint, string>
    {
        [0xC000013A] = "Tasks_Exit_CtrlC",            // STATUS_CONTROL_C_EXIT: Ctrl+C, or its console was closed
        [0x40010004] = "Tasks_Exit_Terminated",       // DBG_TERMINATE_PROCESS: ended by another process
        [0xC0000005] = "Tasks_Exit_AccessViolation",  // STATUS_ACCESS_VIOLATION
        [0xC00000FD] = "Tasks_Exit_StackOverflow",    // STATUS_STACK_OVERFLOW
        [0xC0000409] = "Tasks_Exit_FailFast",         // STATUS_STACK_BUFFER_OVERRUN (also __fastfail)
        [0xC0000135] = "Tasks_Exit_DllNotFound",      // STATUS_DLL_NOT_FOUND
        [0xC0000142] = "Tasks_Exit_DllInitFailed",    // STATUS_DLL_INIT_FAILED
        [0xC0000017] = "Tasks_Exit_NoMemory",         // STATUS_NO_MEMORY
        [0xC000001D] = "Tasks_Exit_IllegalInstruction", // STATUS_ILLEGAL_INSTRUCTION
        [0xC0000094] = "Tasks_Exit_DivideByZero",     // STATUS_INTEGER_DIVIDE_BY_ZERO
        [0xC0000374] = "Tasks_Exit_HeapCorruption",   // STATUS_HEAP_CORRUPTION
        [0xC0000022] = "Tasks_Exit_AccessDenied",     // STATUS_ACCESS_DENIED
    };

    /// <summary>True when <paramref name="code"/> is an NTSTATUS-style value rather than an ordinary exit code.</summary>
    public static bool IsStatusCode(int code) => code < 0 || (uint)code >= 0x40000000;

    /// <summary>"0xC000013A" for status codes, the decimal number for ordinary ones.</summary>
    public static string CodeText(int code) =>
        IsStatusCode(code) ? "0x" + ((uint)code).ToString("X8", CultureInfo.InvariantCulture) : code.ToString(CultureInfo.InvariantCulture);

    /// <summary>
    /// The exit code as the user reads it: "exit 1", "Stopped by Ctrl+C or closed (0xC000013A)",
    /// or "exit 0xC0000123" for a status without a name.
    /// </summary>
    public static string Describe(int code)
    {
        if (!IsStatusCode(code)) return ViewStrings.TF("Tasks_ExitCode", CodeText(code));
        return Known.TryGetValue((uint)code, out var key)
            ? ViewStrings.TF("Tasks_ExitNamed", ViewStrings.T(key), CodeText(code))
            : ViewStrings.TF("Tasks_ExitCode", CodeText(code));
    }

    /// <summary><see cref="TaskBoardModel.StatusText"/> with the exit code made readable.</summary>
    public static string StatusText(LocalTaskInfo task, DateTimeOffset now) =>
        task.State.IsTerminal() && task.ExitCode is { } code ? Describe(code) : TaskBoardModel.StatusText(task, now);
}

/// <summary>
/// Restart runs a finished task's command again as a new task (the daemon gives it a new id). The
/// row of the task that was restarted gives way to the new one, so a restart replaces the row instead
/// of adding a second. Only tasks restarted from this app are replaced: two runs the agent started
/// itself stay two rows. Shared by the Background Tasks page and the side panel's Tasks pane.
/// </summary>
public sealed class TaskRestarts
{
    public static TaskRestarts Shared { get; } = new();

    private readonly ConcurrentDictionary<string, byte> _restarted = new(StringComparer.Ordinal);

    /// <summary>The user asked to restart <paramref name="taskId"/>.</summary>
    public void Requested(string taskId) => _restarted[taskId] = 0;

    public bool WasRequested(string taskId) => _restarted.ContainsKey(taskId);

    /// <summary>
    /// The tasks without those a restart replaced, and for each replaced task the one that replaced
    /// it. A restarted task is replaced once a task with the same session, kind, command and folder
    /// was created no earlier than it; until then (or when the restart failed) it stays.
    /// </summary>
    public (IReadOnlyList<LocalTaskInfo> Tasks, IReadOnlyDictionary<string, string> ReplacedBy) Apply(IReadOnlyList<LocalTaskInfo> tasks)
    {
        if (_restarted.IsEmpty) return (tasks, new Dictionary<string, string>());
        return Apply(tasks, _restarted.Keys.ToHashSet(StringComparer.Ordinal));
    }

    /// <summary>The pure part of <see cref="Apply(IReadOnlyList{LocalTaskInfo})"/>.</summary>
    public static (IReadOnlyList<LocalTaskInfo> Tasks, IReadOnlyDictionary<string, string> ReplacedBy) Apply(
        IReadOnlyList<LocalTaskInfo> tasks, IReadOnlySet<string> restarted)
    {
        var replacedBy = new Dictionary<string, string>(StringComparer.Ordinal);
        if (restarted.Count == 0) return (tasks, replacedBy);
        foreach (var task in tasks)
        {
            if (!restarted.Contains(task.Id) || !task.State.IsTerminal() || task.Command is null) continue;
            // The newest run of the same command started after this one (ties broken by id, never itself).
            var next = tasks
                .Where(t => t.Id != task.Id && SameRun(t, task) && t.CreatedAt >= task.CreatedAt)
                .OrderBy(t => t.CreatedAt).ThenBy(t => t.Id, StringComparer.Ordinal)
                .FirstOrDefault();
            if (next is not null) replacedBy[task.Id] = next.Id;
        }
        if (replacedBy.Count == 0) return (tasks, replacedBy);
        // A chain (A restarted to B, B restarted to C) points every replaced task at the live end.
        foreach (var key in replacedBy.Keys.ToList())
        {
            var target = replacedBy[key];
            for (var hops = 0; replacedBy.TryGetValue(target, out var further) && hops < 64; hops++) target = further;
            replacedBy[key] = target;
        }
        return (tasks.Where(t => !replacedBy.ContainsKey(t.Id)).ToList(), replacedBy);
    }

    private static bool SameRun(LocalTaskInfo a, LocalTaskInfo b) =>
        a.Kind == b.Kind && a.Origin.SessionId == b.Origin.SessionId
        && string.Equals(a.Command, b.Command, StringComparison.Ordinal)
        && string.Equals(a.Cwd, b.Cwd, StringComparison.OrdinalIgnoreCase);
}
