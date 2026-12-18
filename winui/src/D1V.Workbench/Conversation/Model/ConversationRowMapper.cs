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
    bool SpeechAvailable = true);

/// <summary>
/// Maps a session's transcript to the page's rows (port of TranscriptItemRows, TranscriptRow and
/// the live section of WorkbenchTranscriptView.swift). Item rows change only when events arrive;
/// the tail (live text, the status line, pending messages) changes with every delta, so it is
/// mapped on its own and the item rows are not walked again while text streams.
/// </summary>
public static class ConversationRowMapper
{
    public const string StatusKey = "status";

    /// <summary>The rows of the transcript's items: one per segment (a step group or a single row).</summary>
    public static List<ConversationRow> MapItems(LocalTranscript transcript, ConversationContext context)
    {
        var items = transcript.Items;
        var segments = transcript.Segments;
        var rows = new List<ConversationRow>(segments.Count);
        if (items.Count == 0) return rows;

        var endSeqs = LocalTurnAnswer.EndSeqs(items);
        var forkEnds = ForkEndSeqs(items);
        long? latestTurnEnd = null;
        for (var i = items.Count - 1; i >= 0; i--)
            if (items[i].Kind is LocalTranscriptKind.TurnFinished) { latestTurnEnd = items[i].Seq; break; }
        var runningTurnId = transcript.RunningTurnId;
        var isMain = TurnActions.IsMain(context.Session);

        for (var s = 0; s < segments.Count; s++)
        {
            var segment = segments[s];
            var first = items[segment.Start];
            ConversationRow? row;
            if (segment.IsStepGroup)
            {
                var groupItems = new LocalTranscriptItem[segment.End - segment.Start];
                for (var i = segment.Start; i < segment.End; i++) groupItems[i - segment.Start] = items[i];
                // The trailing group of the running turn is still growing.
                var isLive = s == segments.Count - 1 && transcript.EndsWithLiveStepGroup;
                row = new StepGroupRow("g" + first.Seq, groupItems, segment.Start > 0 ? items[segment.Start - 1].At : null, isLive);
            }
            else
            {
                row = MapItem(first, segment.Start, items, context, forkEnds, latestTurnEnd, runningTurnId, isMain);
            }
            if (row is null) continue;
            var tagged = first.IsFromSubagent && first.Kind is LocalTranscriptKind.Assistant or LocalTranscriptKind.Tool or LocalTranscriptKind.Message;
            rows.Add(row with
            {
                IsIndented = first.IsFromSubagent,
                AgentTag = tagged ? TaskBoardModel.AgentLabel(first.AgentPath) : null,
                AnswerEndSeq = endSeqs[segment.Start],
            });
        }
        return rows;
    }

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
                    var actions = UserActions(item, items, context, forkEnds[index], isMain);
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
                return text.Length == 0 ? null : new AssistantRow(key, item, text);
            case LocalTranscriptKind.Reasoning:
                // Reasoning is always part of a step group; a lone one has nothing to add.
                return null;
            case LocalTranscriptKind.Tool(var call):
                return new ToolRow(key, item, call);
            case LocalTranscriptKind.Approval(var entry):
                return new ApprovalRow(key, item, entry);
            case LocalTranscriptKind.TurnFinished(_, var outcome, var wrapUp, var usage):
            {
                var detail = LocalAgentStyle.TurnDetail(item.TurnDuration, usage);
                AnswerActions? actions = null;
                if (!item.IsFromSubagent)
                {
                    var model = new TurnActionBarModel(context.Session, context.Supports, context.IsConnected,
                        Speaking: context.SpeakingSeq == item.Seq, Forking: context.ForkingSeq == item.Seq);
                    actions = new AnswerActions(model.ShowsFork, model.ForkEnabled && !context.Busy, model.ShowsSideChat, context.SpeechAvailable,
                        model.Speaking, detail);
                }
                return new TurnEndRow(key, item, outcome, wrapUp, item.Seq == latestTurnEnd, detail, actions);
            }
            case LocalTranscriptKind.Plan(var list):
                return new PlanRow(key, item, list, list.EndedAt is null && list.TurnId == runningTurnId);
            case LocalTranscriptKind.Compacted(_, var summary):
                return new MarkerRow(key, item, ConversationMarkerKind.Compaction, L.T("Earlier messages summarized"), summary);
            case LocalTranscriptKind.TaskNote(var taskId, var text):
                return new MarkerRow(key, item, ConversationMarkerKind.TaskNote, text, null, taskId);
            case LocalTranscriptKind.Error(var message):
                return new MarkerRow(key, item, ConversationMarkerKind.Error, message);
            default:
                return null;
        }
    }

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
        foreach (var stream in transcript.Live)
        {
            var path = stream.Key.AgentPath;
            var key = "live:" + stream.Key.TurnId + ":" + string.Join("/", path) + ":" + stream.Key.Channel;
            var indented = path.Count > 1;
            var tag = indented ? TaskBoardModel.AgentLabel(path) : null;
            if (stream.Key.Channel == LocalStreamChannel.Reasoning)
            {
                // A few lines that keep up with the latest text; the whole thought is in the step group once it ends.
                rows.Add(new LiveReasoningRow(key, LastLines(stream.Text, 3), transcript.RunningTurnStartedAt) { IsIndented = indented, AgentTag = tag });
            }
            else
            {
                rows.Add(new LiveTextRow(key, stream.SettledText, stream.UnsettledText) { IsIndented = indented, AgentTag = tag });
            }
        }
        if (ShowsStatusLine(transcript)) rows.Add(new LiveStatusRow(StatusKey, transcript.RunningTurnStartedAt));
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
        if (text.Length > 4000) text = text[^4000..];
        var lines = text.Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Trim().Length > 0).ToList();
        return string.Join("\n", lines.Skip(Math.Max(0, lines.Count - count)));
    }
}
