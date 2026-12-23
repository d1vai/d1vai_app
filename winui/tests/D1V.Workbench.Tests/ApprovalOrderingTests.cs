using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Conversation;

namespace D1V.Workbench.Tests;

/// <summary>
/// Regression: after approving a call, its result row was drawn above its approval card (the call
/// is recorded before the approval request). The call's row now follows its card, and is hidden
/// while the card still waits.
/// </summary>
public sealed class ApprovalOrderingTests
{
    private const string Sid = "s1";
    private static LocalEvent Ev(long seq, LocalEventBody body) => new(Sid, seq, seq * 1000, ValueList<string>.Empty, body);

    private static ConversationContext Context() =>
        new(Sid, null, _ => true, IsWorking: false, IsConnected: true, _ => null, _ => null);

    private static LocalTranscript Transcript(string tool, bool decided, bool finished)
    {
        var transcript = new LocalTranscript(Sid);
        var approval = new LocalApproval("a1", "c1", tool, "Create notes.txt", "notes.txt", tool == "write" ? "@@ -0,0 +1 @@\n+hi" : null);
        var events = new List<LocalEvent>
        {
            Ev(1, new LocalEventBody.Message(LocalMessageSource.User, "write the notes", LocalMessageExtras.None)),
            Ev(2, new LocalEventBody.TurnStarted("t1")),
            Ev(3, new LocalEventBody.ToolCall("t1", "c1", tool, JsonValue.Object(("path", JsonValue.String("notes.txt"))))),
            Ev(4, new LocalEventBody.ApprovalRequested("t1", approval)),
        };
        if (decided) events.Add(Ev(5, new LocalEventBody.ApprovalResolved("a1", LocalDecision.AllowOnce, LocalMessageSource.User)));
        if (finished)
        {
            var detail = tool == "write" ? JsonValue.Object(("diff", JsonValue.String("@@ -0,0 +1 @@\n+hi"))) : null;
            events.Add(Ev(6, new LocalEventBody.ToolResult("t1", "c1", LocalToolStatus.Ok, "Created notes.txt", detail)));
        }
        transcript.Apply(events);
        return transcript;
    }

    [Fact]
    public void ApprovedWriteShowsItsResultAfterTheCard()
    {
        var rows = ConversationRowMapper.MapItems(Transcript("write", decided: true, finished: true), Context());
        var card = rows.FindIndex(r => r is ApprovalRow);
        var tool = rows.FindIndex(r => r is EditGroupRow);
        Assert.True(card >= 0 && tool >= 0);
        Assert.Equal(card + 1, tool);
        Assert.Equal(rows.Count, rows.Select(r => r.Key).Distinct().Count());
    }

    [Fact]
    public void PendingCardHidesItsCall()
    {
        var rows = ConversationRowMapper.MapItems(Transcript("write", decided: false, finished: false), Context());
        Assert.Single(rows.OfType<ApprovalRow>());
        Assert.DoesNotContain(rows, r => r is ToolRow or EditGroupRow);
        Assert.DoesNotContain(rows, r => r is StepGroupRow);
    }

    [Fact]
    public void ApprovedCommandStepFollowsTheCard()
    {
        // A shell call is a quiet step: it leaves its group and shows after the card as its own group.
        var rows = ConversationRowMapper.MapItems(Transcript("shell", decided: true, finished: true), Context());
        var card = rows.FindIndex(r => r is ApprovalRow);
        var group = rows.FindIndex(r => r is StepGroupRow);
        Assert.Equal(card + 1, group);
        Assert.Single(((StepGroupRow)rows[group]).Items);
    }

    [Fact]
    public void AllowedButRunningCallShowsAfterTheCard()
    {
        var rows = ConversationRowMapper.MapItems(Transcript("write", decided: true, finished: false), Context());
        var card = rows.FindIndex(r => r is ApprovalRow);
        Assert.IsType<EditGroupRow>(rows[card + 1]);
    }
}
