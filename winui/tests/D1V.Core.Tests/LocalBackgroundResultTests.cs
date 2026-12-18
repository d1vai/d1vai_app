using System.Text.Json;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>Port of LocalBackgroundResultTests.swift: the background-result envelope and the session-idle notice.</summary>
public class LocalBackgroundResultTests
{
    [Fact]
    public void DetectsOnlyTheEnvelope()
    {
        Assert.True(LocalBackgroundResult.IsEnvelope("<background-result>done</background-result>"));
        Assert.True(LocalBackgroundResult.IsEnvelope("\n  <background-result agent=\"explore#2\">x</background-result>"));
        Assert.True(LocalBackgroundResult.IsEnvelope("<background-result\ntask_id=\"k1\">x"));
        Assert.False(LocalBackgroundResult.IsEnvelope("Here is a <background-result>x</background-result>"));
        Assert.False(LocalBackgroundResult.IsEnvelope("<background-results>x</background-results>"));
        Assert.False(LocalBackgroundResult.IsEnvelope("<background-result-x>"));
        Assert.False(LocalBackgroundResult.IsEnvelope("background-result"));
        Assert.False(LocalBackgroundResult.IsEnvelope(""));
        Assert.Null(LocalBackgroundResult.Parse("Plain message"));
    }

    [Fact]
    public void ReadsAttributes()
    {
        var result = LocalBackgroundResult.Parse("""
            <background-result task_id="task_explore" agent="explore#2" status='completed'>
            Found **three** places &amp; one test.
            </background-result>
            """);
        Assert.Equal(new LocalBackgroundResult("explore#2", "task_explore", "completed", "Found **three** places & one test."), result);
    }

    [Fact]
    public void ReadsChildElements()
    {
        var result = LocalBackgroundResult.Parse("""
            <background-result>
              <task-id>k9</task-id>
              <subagent>review#1</subagent>
              <status>failed</status>
              <result>The <title> tag is missing.
            Line two.</result>
            </background-result>
            """.ReplaceLineEndings("\n"))!; // a CRLF checkout must not change what the test feeds in
        Assert.Equal("k9", result.TaskId);
        Assert.Equal("review#1", result.Name);
        Assert.Equal("failed", result.Status);
        Assert.Equal("The <title> tag is missing.\nLine two.", result.Body);
    }

    [Fact]
    public void AttributesWinAndLeftoverTextIsTheBody()
    {
        var result = LocalBackgroundResult.Parse("""
            <background-result name="outer"><name>inner</name>
            Plain body text.
            """)!;
        Assert.Equal("outer", result.Name);
        Assert.Equal("Plain body text.", result.Body);
    }

    [Fact]
    public void FallsBackWithoutNameOrBody()
    {
        Assert.Equal(new LocalBackgroundResult(""), LocalBackgroundResult.Parse("<background-result></background-result>"));
        var task = LocalBackgroundResult.Parse("<background-result task=\"k1\" id=\"x\">ok</background-result>")!;
        Assert.Null(task.Name);
        Assert.Equal("k1", task.TaskId);
        Assert.Equal("ok", task.Body);
        Assert.Equal("", LocalBackgroundResult.Parse("<background-result agent=\"a\"")!.Body);
    }

    [Fact]
    public void AttributeParsing()
    {
        Assert.Equal(new Dictionary<string, string> { ["agent_name"] = "x y", ["state"] = "done", ["id"] = "1" },
            LocalBackgroundResult.Attributes(" Agent-Name=\"x y\" state=done  id='1' "));
        Assert.Empty(LocalBackgroundResult.Attributes(""));
    }

    [Fact]
    public void ReadsAnIdleNotice()
    {
        var notice = LocalSessionIdleNotice.Parse("""
            <session-idle session="ses_b" title="Say &quot;hi&quot;" state="idle" outcome="completed">
            Session ses_b ("Say &quot;hi&quot;") ended its turn and is idle.
            </session-idle>
            """);
        Assert.Equal(new LocalSessionIdleNotice("ses_b", "Say \"hi\"", LocalSessionIdleState.Idle, "completed"), notice);
    }

    [Fact]
    public void ReadsADeletedNotice()
    {
        var notice = LocalSessionIdleNotice.Parse("<session-idle session=\"ses_b\" title=\"Old\" state=\"deleted\">\\nwas archived\\n</session-idle>")!;
        Assert.Equal(LocalSessionIdleState.Deleted, notice.State);
        Assert.Null(notice.Outcome);
        Assert.Equal("Old", notice.Title);
    }

    [Fact]
    public void OnlyIdleNoticesWithASessionParse()
    {
        Assert.Null(LocalSessionIdleNotice.Parse("Plain message"));
        Assert.Null(LocalSessionIdleNotice.Parse("<session-idle title=\"x\">no session</session-idle>"));
        Assert.Null(LocalSessionIdleNotice.Parse("<session-idler session=\"s\">"));
        Assert.Null(LocalSessionIdleNotice.Parse("see <session-idle session=\"s\">"));
        Assert.Null(LocalBackgroundResult.Parse("<session-idle session=\"s\" state=\"idle\">x</session-idle>"));
        // An unknown state reads as idle rather than dropping the notice.
        Assert.Equal(LocalSessionIdleState.Idle, LocalSessionIdleNotice.Parse("<session-idle session=\"s\" state=\"napping\">")?.State);
    }
}

/// <summary>Port of LocalTurnAnswerTests.swift: the actions under an answer work on the turn it belongs to.</summary>
public class LocalTurnAnswerTests
{
    private static LocalTranscript Sample() => Reduce([
        Ev(1, Msg("hi")),
        Ev(2, Start("t1")),
        Ev(3, Text("t1", "Hello.")),
        Ev(4, Text("t1", "  How can I help?\n")),
        Ev(5, Finish("t1")),
        Ev(6, Msg("list files")),
        Ev(7, Start("t2")),
        Ev(8, Text("t2", "From a helper."), ["main", "helper"]),
        Ev(9, Text("t2", "There are two files.")),
        Ev(10, Finish("t2")),
        Ev(11, Msg("and now?")),
        Ev(12, Start("t3")),
        Ev(13, Text("t3", "Still working")),
    ]);

    [Fact]
    public void RowsMapToTheTurnThatEndsThem()
    {
        var items = Sample().Items;
        var ends = LocalTurnAnswer.EndSeqs(items);
        var bySeq = items.Select(i => i.Seq).Zip(ends).ToDictionary(p => p.First, p => p.Second);
        Assert.Null(bySeq[1]);
        Assert.Equal(5, bySeq[3]);
        Assert.Equal(5, bySeq[5]);
        Assert.Null(bySeq[6]);
        Assert.Equal(10, bySeq[9]);
        Assert.Null(bySeq[13]);
    }

    [Fact]
    public void AnswerTextIsTheMainAgentsTextOfThatTurn()
    {
        var items = Sample().Items;
        Assert.Equal("Hello.\n\nHow can I help?", LocalTurnAnswer.Text(5, items));
        Assert.Equal("There are two files.", LocalTurnAnswer.Text(10, items));
        Assert.Equal("", LocalTurnAnswer.Text(3, items));
        Assert.Equal(5, LocalTurnAnswer.EndSeq(1, items));
        Assert.Null(LocalTurnAnswer.EndSeq(11, items));
    }

    [Fact]
    public void SpokenTextDropsMarkdown()
    {
        const string text = "## Files\n\n- **api/** has `index.mjs`\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```sh\nls -la\n```\nSee [the docs](https://example.com/x).";
        var spoken = LocalTurnAnswer.Spoken(text);
        Assert.DoesNotContain("ls -la", spoken);
        Assert.DoesNotContain("example.com", spoken);
        Assert.True(spoken.IndexOfAny(['#', '*', '`', '|']) < 0);
        Assert.DoesNotContain("---", spoken);
        Assert.Contains("Files", spoken);
        Assert.Contains("api/ has index.mjs", spoken);
        Assert.Contains("See the docs.", spoken);
    }

    [Fact]
    public void ForkFromHereSendsThePoint()
    {
        using var whole = JsonDocument.Parse(Wire.Encode(new LocalSessionsForkParams("s1")));
        Assert.Equal(["session_id"], whole.RootElement.EnumerateObject().Select(p => p.Name));
        using var partial = JsonDocument.Parse(Wire.Encode(new LocalSessionsForkParams("s1", ThroughSeq: 5)));
        Assert.Equal(5, partial.RootElement.GetProperty("through_seq").GetInt32());
    }
}
