using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Workbench;

namespace D1V.Workbench.Conversation;

/// <summary>Everything besides the transcript that decides how its rows look and what they offer.</summary>
/// <param name="Supports">Whether the daemon offers a method (an old daemon lacks fork, rewind, side chat).</param>
/// <param name="Busy">A fork, rewind or edit of this session is in flight: those actions wait.</param>
/// <param name="SpeakingSeq">The TurnFinished seq of the answer being read aloud.</param>
/// <param name="ForkingSeq">The TurnFinished seq of the answer a fork is being made from.</param>
public sealed record ConversationContext(
    string SessionId,
    LocalSessionInfo? Session,
    Func<string, bool> Supports,
    bool IsWorking,
    bool IsConnected,
    Func<string, LocalSessionInfo?> SessionLookup,
    Func<string, string?> TypedCommand,
    bool Busy = false,
    long? SpeakingSeq = null,
    long? ForkingSeq = null,
    bool SpeechAvailable = true,
    bool Compact = false,
    bool BrowserSupported = true,
    bool StartingPlan = false);

/// <summary>
/// Maps a session's transcript to the page's rows (port of TranscriptItemRows, TranscriptRow and
/// the live section of WorkbenchTranscriptView.swift). Item rows change only when events arrive;
/// the tail (live text, the status line, pending messages) changes with every delta, so it is
/// mapped on its own and the item rows are not walked again while text streams.
/// </summary>
public static class ConversationRowMapper
{
    public const string StatusKey = "status";
    public const string InterruptedKey = "interrupted:";
    public const string PartialKey = "p";
    public const string EarlierKey = "earlier";

    /// <summary>How much of a live thought the preview reads (its last few lines are shown).</summary>
    public const int ReasoningTail = 4000;

    /// <summary>The rows of the transcript's items: one per segment (a step group or a single row).</summary>
    public static List<ConversationRow> MapItems(LocalTranscript transcript, ConversationContext context)
    {
        var items = transcript.Items;
        var segments = transcript.Segments;
        var rows = new List<ConversationRow>(segments.Count);
        if (items.Count == 0) return rows;
        // The compact form (the side chat) shows what was asked and answered there, not the note
        // the side session starts with, and not its subagents.
        var hiddenThrough = context.Compact ? context.Session?.OriginNoteSeq ?? 0 : 0;

        var endSeqs = LocalTurnAnswer.EndSeqs(items);
        var forkEnds = ForkEndSeqs(items);
        long? latestTurnEnd = null;
        for (var i = items.Count - 1; i >= 0; i--)
            if (items[i].Kind is LocalTranscriptKind.TurnFinished) { latestTurnEnd = items[i].Seq; break; }
        var runningTurnId = transcript.RunningTurnId;
        var isMain = TurnActions.IsMain(context.Session);
        // The plan that can be approved: while the session plans and is idle, and nothing was said since.
        var openPlanSeq = !context.Compact && context.Session is { Plan: true, State: LocalSessionState.Idle } && !context.IsWorking
            && runningTurnId is null ? items.OpenPlanSeq() : null;

        // A call that needed approval is recorded before its approval request, so its row would sit
        // above the card and, once allowed, show its result there. The call's row goes right after
        // its approval card instead (the order the user decided in), and stays hidden while the
        // card still waits: the card already shows what the call will do.
        var approvalOf = ApprovalIndexes(items);
        Dictionary<int, List<int>>? deferred = null;

        void Add(ConversationRow? row, LocalTranscriptItem first, int index)
        {
            if (row is null) return;
            // The agent's name heads an answer once, not each part of a long one.
            var tagged = first.IsFromSubagent && first.Kind is LocalTranscriptKind.Assistant or LocalTranscriptKind.Tool or LocalTranscriptKind.Message
                && row is not AssistantRow { Part: > 0 };
            rows.Add(row with
            {
                IsTight = index > 0 && rows.Count > 0 && IsToolRow(first) && IsToolRow(items[index - 1]) && row is not AssistantRow,
                IsIndented = first.IsFromSubagent,
                AgentTag = tagged ? TaskBoardModel.AgentLabel(first.AgentPath) : null,
                AnswerEndSeq = endSeqs[index],
            });
        }

        void Defer(int index, int approvalIndex)
        {
            deferred ??= [];
            if (!deferred.TryGetValue(approvalIndex, out var list)) deferred[approvalIndex] = list = [];
            list.Add(index);
        }

        for (var s = 0; s < segments.Count; s++)
        {
            var segment = segments[s];
            var first = items[segment.Start];
            if (context.Compact && (first.Seq <= hiddenThrough || first.IsFromSubagent)) continue;
            if (segment.Kind != LocalSegmentKind.Row)
            {
                // The trailing group of the running turn is still growing.
                var isLive = s == segments.Count - 1 && transcript.EndsWithLiveStepGroup;
                var kept = new List<LocalTranscriptItem>(segment.End - segment.Start);
                var keptStart = -1;
                for (var i = segment.Start; i < segment.End; i++)
                {
                    if (DeferredTo(items[i], i, approvalOf) is { } approvalIndex) { Defer(i, approvalIndex); continue; }
                    if (keptStart < 0) keptStart = i;
                    kept.Add(items[i]);
                }
                if (kept.Count == 0) continue;
                ConversationRow group = segment.Kind == LocalSegmentKind.Edits
                    ? new EditGroupRow("d" + kept[0].Seq, kept.ToArray())
                    : new StepGroupRow("g" + kept[0].Seq, kept.ToArray(), keptStart > 0 ? items[keptStart - 1].At : null, isLive)
                    {
                        Phase = isLive ? transcript.LivePhase : LocalLivePhase.Waiting,
                        Thought = isLive ? MainThought(transcript) : null,
                    };
                Add(group, items[keptStart], keptStart);
                continue;
            }
            if (DeferredTo(first, segment.Start, approvalOf) is { } target)
            {
                Defer(segment.Start, target);
                continue;
            }
            var mapped = MapItem(first, segment.Start, items, context, forkEnds, latestTurnEnd, runningTurnId, isMain);
            if (mapped is ProposedPlanRow proposal && proposal.Item.Seq == openPlanSeq)
                mapped = proposal with
                {
                    Actions = new PlanActions(context.Session!.PresetAfterPlan(), context.IsConnected && !context.Busy && !context.StartingPlan),
                };
            if (mapped is AssistantRow answer && AssistantChunks.Split(answer.Markdown) is { Count: > 1 } parts)
            {
                // A long answer is several rows of comparable height (the list's layout estimates).
                for (var k = 0; k < parts.Count; k++)
                {
                    var part = answer with { Key = k == 0 ? answer.Key : answer.Key + "." + k, Markdown = parts[k], Part = k, Parts = parts.Count };
                    Add(part, first, segment.Start);
                }
            }
            else Add(mapped, first, segment.Start);
            if (deferred is not null && deferred.Remove(segment.Start, out var after))
            {
                foreach (var index in after)
                {
                    var item = items[index];
                    if (item.Kind is not LocalTranscriptKind.Tool(var call)) continue;
                    // Hidden until the user decides: the pending card shows the call.
                    if (first.Kind is LocalTranscriptKind.Approval(var entry) && entry.IsPending && call.IsRunning) continue;
                    ConversationRow row = item.StepKind is not null
                        ? new StepGroupRow("g" + item.Seq, new[] { item }, index > 0 ? items[index - 1].At : null,
                            call.IsRunning && call.TurnId == runningTurnId)
                        : call.IsEdit ? new EditGroupRow("d" + item.Seq, new[] { item })
                        : new ToolRow("e" + item.Seq, item, call);
                    Add(row, item, index);
                }
            }
        }
        return rows;
    }

    /// <summary>Tool work: a quiet step, an edit or another call.</summary>
    private static bool IsToolRow(LocalTranscriptItem item) => item.Kind is LocalTranscriptKind.Tool || item.StepKind is not null;

    /// <summary>The main agent's thought streaming now.</summary>
    private static LocalLiveStream? MainThought(LocalTranscript transcript) =>
        transcript.Live.LastOrDefault(s => s.Key.Channel == LocalStreamChannel.Reasoning && s.Key.AgentPath.Count <= 1);

    /// <summary>The row index of the (first) approval card of each call id.</summary>
    private static Dictionary<string, int> ApprovalIndexes(IReadOnlyList<LocalTranscriptItem> items)
    {
        var result = new Dictionary<string, int>(StringComparer.Ordinal);
        for (var i = 0; i < items.Count; i++)
            if (items[i].Kind is LocalTranscriptKind.Approval(var entry) && entry.Approval.CallId.Length > 0)
                result.TryAdd(entry.Approval.CallId, i);
        return result;
    }

    /// <summary>The approval card a tool row at <paramref name="index"/> is shown after, when that card comes later.</summary>
    private static int? DeferredTo(LocalTranscriptItem item, int index, Dictionary<string, int> approvalOf) =>
        item.Kind is LocalTranscriptKind.Tool(var call) && approvalOf.TryGetValue(call.CallId, out var approval) && approval > index
            ? approval : null;

    /// <summary>For each row, the main agent's TurnFinished seq after it (what a fork from a user message keeps); one pass.</summary>
    private static long?[] ForkEndSeqs(IReadOnlyList<LocalTranscriptItem> items)
    {
        var result = new long?[items.Count];
        long? next = null;
        for (var i = items.Count - 1; i >= 0; i--)
        {
            result[i] = next;
            if (items[i].Kind is LocalTranscriptKind.TurnFinished && !items[i].IsFromSubagent) next = items[i].Seq;
        }
        return result;
    }

    private static ConversationRow? MapItem(LocalTranscriptItem item, int index, IReadOnlyList<LocalTranscriptItem> items, ConversationContext context,
        long?[] forkEnds, long? latestTurnEnd, string? runningTurnId, bool isMain)
    {
        var key = "e" + item.Seq;
        switch (item.Kind)
        {
            case LocalTranscriptKind.Message(var source, var text):
                if (LocalBackgroundResult.Parse(text) is { } result) return new BackgroundResultRow(key, item, result);
                if (source.Kind == LocalMessageSourceKind.System && context.Session is { } session && session.OriginNoteSeq == item.Seq)
                {
                    // The note a fork or a linked subtask starts with is for the model: a divider here.
                    var originId = session.ForkedFrom ?? session.ReportTo ?? session.SideOf ?? "";
                    var title = LocalAgentStyle.SessionTitle(originId, context.SessionLookup(originId), null);
                    var label = session.ForkedFrom is not null ? ConversationStrings.Format("OriginForked", title) : ConversationStrings.Format("OriginSubtask", title);
                    return new MarkerRow(key, item, ConversationMarkerKind.ForkOrigin, label, null, originId.Length > 0 ? originId : null);
                }
                if (source.Kind == LocalMessageSourceKind.System && LocalSessionIdleNotice.Parse(text) is { } notice)
                {
                    var title = LocalAgentStyle.SessionTitle(notice.SessionId, context.SessionLookup(notice.SessionId), notice.Title);
                    var label = notice.State == LocalSessionIdleState.Deleted
                        ? ConversationStrings.Format("SessionArchived", title)
                        : ConversationStrings.Format("SessionIdle", title);
                    return new MarkerRow(key, item, ConversationMarkerKind.Idle, label, notice.Outcome, notice.SessionId);
                }
                if (source.Kind is LocalMessageSourceKind.User or LocalMessageSourceKind.RemoteUser)
                {
                    var typed = context.TypedCommand(text);
                    var actions = context.Compact ? UserMessageActions.None : UserActions(item, items, context, forkEnds[index], isMain);
                    return new UserMessageRow(key, item, text, typed ?? text, source.Kind == LocalMessageSourceKind.RemoteUser,
                        item.Extras?.Attachments ?? ValueList<LocalAttachment>.Empty, DateTimeOffset.FromUnixTimeMilliseconds(item.At), actions);
                }
                if (source.Kind == LocalMessageSourceKind.Session && item.MessageSender is { } sender)
                {
                    // Normally inside a step group; shown on its own only when it stands alone.
                    var title = LocalAgentStyle.SessionTitle(sender.Id, context.SessionLookup(sender.Id), sender.Title);
                    return new MarkerRow(key, item, ConversationMarkerKind.System, title, text, sender.Id);
                }
                return new MarkerRow(key, item, ConversationMarkerKind.System, text);
            case LocalTranscriptKind.Assistant(_, var text):
                if (item.ProposedPlan() is { } proposed) return new ProposedPlanRow(key, item, proposed);
                return text.Length == 0 ? null : new AssistantRow(key, item, LocalProposedPlan.Plain(text));
            case LocalTranscriptKind.PartialAnswer partial:
                // Its own key: it shares its seq with the error or turn end that stopped it.
                return partial.Text.Length == 0 ? null : new AssistantRow(PartialKey + item.Seq, item, LocalProposedPlan.Plain(partial.Text));
            case LocalTranscriptKind.Reasoning:
                // Reasoning is always part of a step group; a lone one has nothing to add.
                return null;
            case LocalTranscriptKind.Tool(var call):
                if (call.AsksToConnectBrowser && context.BrowserSupported && context.Supports(LocalMethod.ChromeStatus))
                    return new BrowserConnectRow(key, item);
                return new ToolRow(key, item, call);
            case LocalTranscriptKind.Approval(var entry):
                return new ApprovalRow(key, item, entry);
            case LocalTranscriptKind.TurnFinished(_, var outcome, var wrapUp, var usage):
            {
                var detail = LocalAgentStyle.TurnDetail(item.TurnDuration, usage);
                AnswerActions? actions = null;
                if (!item.IsFromSubagent && !context.Compact)
                {
                    var model = new TurnActionBarModel(context.Session, context.Supports, context.IsConnected,
                        Speaking: context.SpeakingSeq == item.Seq, Forking: context.ForkingSeq == item.Seq);
                    actions = new AnswerActions(model.ShowsFork, model.ForkEnabled && !context.Busy, model.ShowsSideChat, context.SpeechAvailable,
                        model.Speaking, detail);
                }
                var isLatest = item.Seq == latestTurnEnd;
                // The latest turn of the main agent that failed offers Retry: the user's message that started it, sent again.
                var retry = isLatest && !item.IsFromSubagent && outcome == LocalTurnOutcome.Failed && runningTurnId is null
                    ? LastUserMessageBefore(items, index) : null;
                return new TurnEndRow(key, item, outcome, wrapUp, isLatest, detail, actions) { RetryText = retry };
            }
            case LocalTranscriptKind.Plan(var list):
                return new PlanRow(key, item, list, list.EndedAt is null && list.TurnId == runningTurnId);
            case LocalTranscriptKind.Compacted(_, var summary):
                return new MarkerRow(key, item, ConversationMarkerKind.Compaction, L.T("Earlier messages summarized"), summary);
            case LocalTranscriptKind.FilesRestored(var restored):
                return new FilesRestoredRow(key, item, restored, context.Session?.Cwd,
                    isMain && restored.Report.Files.Count > 0 && !context.IsWorking && context.IsConnected);
            case LocalTranscriptKind.TaskNote(var taskId, var text):
                return new MarkerRow(key, item, ConversationMarkerKind.TaskNote, TaskBoardModel.ReadableNote(text), null, taskId);
            case LocalTranscriptKind.Error(var message):
            {
                // A connection failure reads as one line in the app's language; the raw text is behind "Details".
                var (text, detail) = LocalErrorText.Describe(message);
                return new MarkerRow(key, item, ConversationMarkerKind.Error, text, detail);
            }
            default:
                return null;
        }
    }

    /// <summary>The user message that started the turn ending at row <paramref name="index"/> (<see cref="LocalTranscript.RetryMessage"/>).</summary>
    public static string? LastUserMessageBefore(IReadOnlyList<LocalTranscriptItem> items, int index) => LocalTranscript.RetryMessage(items, index);

    /// <summary>
    /// The availability matrix of a user message's actions (UserMessageActionsModel): fork, rewind and
    /// edit only in a main session whose daemon has the method; enabled only while the agent is idle,
    /// connected and nothing else is in flight. The fork end is precomputed (one pass for all rows).
    /// </summary>
    public static UserMessageActions UserActions(LocalTranscriptItem item, IReadOnlyList<LocalTranscriptItem> items, ConversationContext context,
        long? forkEndSeq, bool? isMain = null)
    {
        if (!(isMain ?? TurnActions.IsMain(context.Session))) return UserMessageActions.None;
        var model = new UserMessageActionsModel(item, context.Session, context.Supports, items, context.IsWorking, context.IsConnected, context.Busy);
        var forkEnabled = forkEndSeq is not null && !context.Busy && context.IsConnected;
        var forkDetail = forkEndSeq is null ? L.T("Fork is unavailable while the agent is working") : TurnActions.ForkDetail;
        var canRewind = model.CanRewind;
        return new UserMessageActions(
            model.CanFork, forkEnabled, forkDetail, forkEndSeq,
            canRewind, model.RewindEnabled, model.RewindDetail,
            canRewind, model.EditEnabled, model.EditDetail);
    }

    /// <summary>The rows after the items: live text, the status line, then the messages the session has not taken yet.</summary>
    public static List<ConversationRow> MapTail(LocalTranscript transcript, IReadOnlyList<LocalInboxEntry> pending, ConversationContext context)
    {
        var rows = new List<ConversationRow>(transcript.Live.Count + pending.Count + 1);
        // A thought after the running turn's step group is told by the group's own line.
        var folds = transcript.EndsWithLiveStepGroup && !transcript.Items[^1].IsFromSubagent;
        var tight = transcript.Items.Count > 0 && IsToolRow(transcript.Items[^1]);
        // As the step group counts it, so the time goes on when the thought joins one.
        var since = transcript.Items.Count > 0 && transcript.RunningTurnId is not null ? transcript.Items[^1].At : transcript.RunningTurnStartedAt;
        foreach (var stream in transcript.Live)
        {
            var path = stream.Key.AgentPath;
            if (context.Compact && path.Count > 1) continue;
            if (folds && stream.Key.Channel == LocalStreamChannel.Reasoning && path.Count <= 1) continue;
            var key = "live:" + stream.Key.TurnId + ":" + string.Join("/", path) + ":" + stream.Key.Channel;
            var indented = path.Count > 1;
            var tag = indented ? TaskBoardModel.AgentLabel(path) : null;
            if (stream.Key.Channel == LocalStreamChannel.Reasoning)
            {
                // A few lines that keep up with the latest text; the whole thought is in the step group once it ends.
                // Only the end is read: the whole thought is not copied on every delta.
                rows.Add(new LiveReasoningRow(key, LastLines(stream.Tail(ReasoningTail), LiveReasoning.LineCount), since) { IsIndented = indented, AgentTag = tag, IsTight = tight });
            }
            else
            {
                rows.Add(new LiveTextRow(key, stream, stream.Length, stream.SettledLength) { IsIndented = indented, AgentTag = tag });
            }
        }
        if (ShowsStatusLine(transcript)) rows.Add(new LiveStatusRow(StatusKey, since) { IsTight = tight });
        if (transcript.InterruptedTurn is { } interrupted && transcript.RunningTurnId is null)
            rows.Add(new InterruptedRow(InterruptedKey + interrupted.TurnId + ":" + interrupted.AfterSeq, interrupted.TurnId, interrupted.RetryText));
        foreach (var entry in pending)
        {
            var model = new PendingMessageRowModel(entry, context.IsWorking, context.IsConnected, context.Busy, context.TypedCommand(entry.Text));
            rows.Add(new PendingRow("pending:" + entry.Id, entry, model.ShownText, model.Tooltip, model.Caption, model.ShowsSendNow,
                model.SendNowEnabled, model.CancelEnabled, model.CopyText));
        }
        return rows;
    }

    /// <summary>The live status line shows when a turn runs and nothing else shows it: no live text, no approval waiting, no live step group.</summary>
    public static bool ShowsStatusLine(LocalTranscript transcript) =>
        transcript.RunningTurnId is not null && transcript.Live.Count == 0 && transcript.PendingApprovals.Count == 0 && !transcript.EndsWithLiveStepGroup;

    /// <summary>The last <paramref name="count"/> non-empty lines of <paramref name="text"/>.</summary>
    public static string LastLines(string text, int count)
    {
        // Only the end matters; a long thought is not split whole on every delta.
        if (text.Length > ReasoningTail) text = text[^ReasoningTail..];
        var lines = text.Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Trim().Length > 0).ToList();
        return string.Join("\n", lines.Skip(Math.Max(0, lines.Count - count)));
    }
}
