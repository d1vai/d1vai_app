using D1V.Controls;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;

namespace D1V.Workbench.Conversation;

/// <summary>Core's transcript models as the plain data contracts of D1V.Controls.</summary>
internal static class CoreAdapters
{
    public static ToolCallData Tool(LocalToolCallEntry call, long startedAt, Func<string, string?>? sessionTitle = null)
    {
        var status = call.Result switch
        {
            null => ToolCallStatus.Running,
            { Status: LocalToolStatus.Denied } => ToolCallStatus.Denied,
            _ when call.HasFailed => ToolCallStatus.Failed,
            _ => ToolCallStatus.Succeeded,
        };
        TimeSpan? duration = call.FinishedAt is { } end && end >= startedAt ? TimeSpan.FromMilliseconds(end - startedAt) : null;
        var name = call.Name ?? "";
        var subject = call.Subject;
        if (call.SessionBus is { } bus)
        {
            name = LocalAgentStyle.BusTitle(bus, id => sessionTitle?.Invoke(id));
            subject = LocalAgentStyle.BusSubject(bus) ?? subject;
        }
        var note = status == ToolCallStatus.Denied ? L.T("Refused: {0}", LocalStepGroup.ShortRefusal(call.Result!.Output)) : null;
        return new ToolCallData(name, subject, status, duration, call.Arguments["command"]?.StringValue, call.Result?.Output, call.Diff, note);
    }

    public static StepGroupData Group(StepGroupRow row, Func<string, string?>? sessionTitle = null)
    {
        var group = row.Group;
        var steps = group.Steps.Select(step => (IStepData)Step(step, sessionTitle)).ToList();
        var running = row.IsRunning;
        var thought = row.Thought;
        var summary = group.Summary;
        var failures = group.FailureSummary;
        // "A background task ended" says which one and how, when the daemon's note names it.
        var ended = group.Steps.Where(s => s.Item.Kind is LocalTranscriptKind.TaskNote).ToList();
        if (ended.Count == 1 && ended[0].Item.Kind is LocalTranscriptKind.TaskNote only)
        {
            var note = LocalTaskNote.Parse(TaskBoardModel.ReadableNote(only.Text));
            if (TaskOutcome.Phrase(note.Title, note.Status, LocalTaskNote.Failed(only.Text)) is { } phrase)
            {
                summary = TaskOutcome.Name(summary, L.T("a background task ended"), phrase);
                // The line already says it failed.
                if (group.Steps.Count == 1) failures = null;
            }
        }
        return new StepGroupData(summary, steps, failures,
            group.Duration is { } ms ? TimeSpan.FromMilliseconds(ms) : null,
            running, group.LiveLabel ?? (running ? ConversationStrings.Get("Thinking") : null),
            group.StartedAt is { } start ? DateTimeOffset.FromUnixTimeMilliseconds(start) : null, group.ImageReadPath,
            thought is null ? null : () => thought.Tail(LiveReasoning.MaxCharacters),
            thought is null ? null : LiveReasoning.Headline);
    }

    public static EditGroupData Edits(EditGroupRow row)
    {
        var edits = row.Items.Select(item => Edit(item, ((LocalTranscriptKind.Tool)item.Kind).Call)).ToList();
        var failed = edits.SkipLast(1).Count(e => e.Call.Status is ToolCallStatus.Failed or ToolCallStatus.Denied);
        var applied = edits.Where(e => e.Call.Status is ToolCallStatus.Succeeded or ToolCallStatus.Running).ToList();
        return new EditGroupData(edits, edits.Count > 1 ? L.T("{0} edits", edits.Count) : null, failed > 0 ? L.T("{0} failed", failed) : null,
            applied.Sum(e => e.Added), applied.Sum(e => e.Removed));
    }

    private static EditData Edit(LocalTranscriptItem item, LocalToolCallEntry call)
    {
        var data = Tool(call, item.At);
        var path = call.Arguments["path"]?.StringValue ?? call.Arguments["file_path"]?.StringValue ?? call.Subject;
        var parts = (path ?? "").Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries);
        var name = parts.Length > 0 ? parts[^1] : L.T("files");
        var folder = parts.Length > 1 ? path![..path!.LastIndexOfAny(['/', '\\'])] : null;
        var (added, removed) = ChangedLines(call.Diff);
        return new EditData(call.CallId, call.IsRunning ? L.T("Editing {0}", name) : L.T("Edited {0}", name), name, folder, path, added, removed, data);
    }

    /// <summary>Added and removed lines of a unified diff (the file headers are not lines of it).</summary>
    public static (int Added, int Removed) ChangedLines(string? diff)
    {
        int added = 0, removed = 0;
        foreach (var line in (diff ?? "").Split('\n'))
        {
            if (line.StartsWith('+') && !line.StartsWith("+++ ", StringComparison.Ordinal)) added++;
            else if (line.StartsWith('-') && !line.StartsWith("--- ", StringComparison.Ordinal)) removed++;
        }
        return (added, removed);
    }

    private static StepData Step(LocalStepGroup.Step step, Func<string, string?>? sessionTitle)
    {
        var call = step.Call is { } c ? Tool(c, step.Item.At, sessionTitle) : null;
        var detail = step.Item.Kind switch
        {
            LocalTranscriptKind.Reasoning r => r.Text,
            LocalTranscriptKind.Message m => m.Text,
            _ => null,
        };
        var title = step.Title(step.IsRunning);
        if (step.Kind == LocalStepKind.Message && step.Item.MessageSender is { } sender)
            title = L.T("From {0}", LocalAgentStyle.SessionTitle(sender.Id, null, sender.Title ?? sessionTitle?.Invoke(sender.Id)));
        string? task = null;
        if (step.Item.Kind is LocalTranscriptKind.TaskNote note)
        {
            var parsed = LocalTaskNote.Parse(TaskBoardModel.ReadableNote(note.Text));
            detail = parsed.Detail.Length > 0 ? parsed.Status + "\n\n" + parsed.Detail : parsed.Status;
            task = note.TaskId;
        }
        return new StepData(title, Kind(step.Kind), step.IsRunning, step.HasFailed,
            step.Call?.Result?.Status == LocalToolStatus.Denied, call?.Duration, detail, call, task);
    }

    public static StepKind Kind(LocalStepKind kind) => kind switch
    {
        LocalStepKind.Thought => StepKind.Thought,
        LocalStepKind.Read => StepKind.Read,
        LocalStepKind.Search => StepKind.Search,
        LocalStepKind.Command => StepKind.Command,
        LocalStepKind.Browse => StepKind.Browse,
        LocalStepKind.Computer => StepKind.Computer,
        LocalStepKind.Todo => StepKind.Todo,
        LocalStepKind.Message => StepKind.Message,
        LocalStepKind.Task => StepKind.Task,
        _ => StepKind.Other,
    };

    public static IReadOnlyList<PlanStep> Plan(LocalTodoList list)
    {
        var now = DateTimeOffset.Now.ToUnixTimeMilliseconds();
        var steps = new List<PlanStep>(list.Items.Count);
        for (var i = 0; i < list.Items.Count; i++)
        {
            var item = list.Items[i];
            var state = item.Status switch
            {
                LocalTodoStatus.Completed => PlanStepState.Done,
                LocalTodoStatus.InProgress => PlanStepState.InProgress,
                _ => PlanStepState.Pending,
            };
            var duration = list.Duration(i, now) is { } ms ? TimeSpan.FromMilliseconds(ms) : (TimeSpan?)null;
            var started = i < list.Timings.Count && list.Timings[i].StartedAt is { } at ? DateTimeOffset.FromUnixTimeMilliseconds(at) : (DateTimeOffset?)null;
            steps.Add(new PlanStep(item.Content, state, duration, started));
        }
        return steps;
    }

    public static ApprovalData Approval(LocalApprovalEntry entry)
    {
        var a = entry.Approval;
        ApprovalDecision? decision = entry.Decision switch
        {
            null => null,
            LocalDecision.AllowOnce => ApprovalDecision.AllowOnce,
            LocalDecision.AllowAlways => ApprovalDecision.AllowAlways,
            _ => ApprovalDecision.Reject,
        };
        return new ApprovalData(a.Summary, a.Tool, a.Subject, a.Diff, a.GrantPattern, a.LocalOnly, decision, entry.Feedback, a.Unsandboxed);
    }

    public static LocalDecision Decision(ApprovalDecision decision) => decision switch
    {
        ApprovalDecision.AllowOnce => LocalDecision.AllowOnce,
        ApprovalDecision.AllowAlways => LocalDecision.AllowAlways,
        _ => LocalDecision.Reject,
    };

    public static IReadOnlyList<AttachmentChipData> Attachments(IReadOnlyList<LocalAttachment> attachments) =>
        attachments.Select(a => new AttachmentChipData(a.Path, a.Name, a.Kind == LocalAttachmentKind.Image ? AttachmentKind.Image : AttachmentKind.File,
            null, a.Kind == LocalAttachmentKind.Image ? a.Path : null)).ToList();

    public static WrapUpData WrapUp(LocalWrapUp wrapUp) => new(wrapUp.Recap, wrapUp.Ask, wrapUp.Actions);
}
