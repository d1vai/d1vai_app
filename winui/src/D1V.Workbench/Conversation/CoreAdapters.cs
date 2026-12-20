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
        var running = row.IsLive || group.IsRunning;
        return new StepGroupData(group.Summary, steps, group.FailureSummary,
            group.Duration is { } ms ? TimeSpan.FromMilliseconds(ms) : null,
            running, group.LiveLabel ?? (running ? ConversationStrings.Get("Thinking") : null),
            group.StartedAt is { } start ? DateTimeOffset.FromUnixTimeMilliseconds(start) : null, group.ImageReadPath);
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
        return new StepData(title, Kind(step.Kind), step.IsRunning, step.HasFailed,
            step.Call?.Result?.Status == LocalToolStatus.Denied, call?.Duration, detail, call);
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
