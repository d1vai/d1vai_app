using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using static D1V.Core.Tests.T;

namespace D1V.Core.Tests;

/// <summary>
/// Port of LocalStepGroupTests.swift: quiet steps of a turn collapse into one summary row; edits,
/// approvals, subagent work and text end the group.
/// </summary>
public class LocalStepGroupTests
{
    private static LocalEvent At(long seq, LocalEventBody body, long at, ValueList<string>? agent = null) =>
        new(Sid, seq, at, agent ?? LocalEvent.MainPath, body);

    private static LocalEvent C(long seq, string id, string name, JsonValue args, string turn = "t1", ValueList<string>? agent = null) =>
        Ev(seq, Call(turn, id, name, args), agent);

    private static LocalEvent R(long seq, string id, LocalToolStatus status = LocalToolStatus.Ok, string output = "", JsonValue? detail = null,
        string turn = "t1", ValueList<string>? agent = null) => Ev(seq, Result(turn, id, output, detail, status), agent);

    [Fact]
    public void ImageReadUsesResolvedLocalPath()
    {
        var transcript = Reduce([
            C(1, "a", "read", O(("path", "a.png"))),
            R(2, "a", output: @"Image read successfully: C:\tmp\a.png" + "\n[A picture came with this result.]", detail: O(("media_type", "image/png"))),
            C(3, "b", "read", O(("path", "b.png"))),
            R(4, "b", LocalToolStatus.Denied),
        ]);
        Assert.Equal(@"C:\tmp\a.png", Group(transcript, 0).ImageReadPath);
    }

    private static void AssertShape(LocalTranscript transcript, params (bool Group, long[] Seqs)[] expected)
    {
        var actual = transcript.Segments.Select(s => (s.IsStepGroup, Seqs: transcript.Items.Skip(s.Start).Take(s.Count).Select(i => i.Seq).ToArray())).ToList();
        Assert.Equal(expected.Select(e => e.Group), actual.Select(a => a.IsStepGroup));
        Assert.Equal(expected.Select(e => string.Join(",", e.Seqs)), actual.Select(a => string.Join(",", a.Seqs)));
    }

    internal static LocalStepGroup Group(LocalTranscript transcript, int index)
    {
        var segment = transcript.Segments[index];
        long? previous = segment.Start > 0 ? transcript.Items[segment.Start - 1].At : null;
        return new LocalStepGroup(transcript.Items.Skip(segment.Start).Take(segment.Count), previous);
    }

    /// <summary>The reported case: thoughts, reads and globs before the answer are one group.</summary>
    [Fact]
    public void ReadsSearchesAndThoughtsGroupUntilText()
    {
        var transcript = Reduce([
            Ev(1, Msg("what is this project")),
            Ev(2, Start("t1")),
            Ev(3, Think("t1", "Look around first.")),
            C(4, "c1", "read", O(("path", "."))),
            R(5, "c1", output: "README.md\nsrc/"),
            C(6, "c2", "glob", O(("pattern", "*.md"), ("path", "."))),
            R(7, "c2"),
            C(8, "c3", "grep", O(("pattern", "TODO"))),
            R(9, "c3"),
            Ev(10, Think("t1", "Read the design docs.")),
            C(11, "c4", "read", O(("path", "docs/CLOUD_FUNCTION_DESIGN.md"))),
            R(12, "c4"),
            C(13, "c5", "shell", O(("command", "ls -la && cat README*"))),
            R(14, "c5"),
            C(15, "c6", "todo", O(("items", A()))),
            C(16, "c7", "chrome_read_page", O(("tab_id", "1"))),
            Ev(17, Text("t1", "It is a docs site.")),
            Ev(18, Finish("t1")),
        ]);
        AssertShape(transcript, (false, [1]), (true, [3, 4, 6, 8, 10, 11, 13, 15, 16]), (false, [17]), (false, [18]));

        var steps = Group(transcript, 1);
        Assert.Equal(new Dictionary<LocalStepKind, int>
        {
            [LocalStepKind.Thought] = 2, [LocalStepKind.Read] = 2, [LocalStepKind.Search] = 2, [LocalStepKind.Command] = 1,
            [LocalStepKind.Todo] = 1, [LocalStepKind.Browse] = 1,
        }.OrderBy(k => k.Key), steps.Counts.OrderBy(k => k.Key));
        Assert.Equal("Read 2 files, ran 2 searches, ran ls -la && cat README*, used the browser, updated the steps, and thought", steps.Summary);
        Assert.Equal([
            "Thought for 2s", "Read .", "Searched for *.md", "Searched for TODO", "Thought for 2s",
            "Read CLOUD_FUNCTION_DESIGN.md", "Ran ls -la && cat README*", "Updated the steps", "Used the browser",
        ], steps.Steps.Select(s => s.Title()));
        Assert.Null(steps.FailureSummary);
        Assert.False(transcript.EndsWithLiveStepGroup);
    }

    /// <summary>A message from another session folds into the steps that answer it.</summary>
    [Fact]
    public void SessionMessageJoinsTheStepsThatAnswerIt()
    {
        var transcript = Reduce([
            Ev(1, Msg("hi")),
            Ev(2, new LocalEventBody.Message(LocalMessageSource.Session("lead", "Lead"), "Please run the tests.")),
            Ev(3, Start("t1")),
            C(4, "c1", "shell", O(("command", "make test"))),
            R(5, "c1"),
            C(6, "c2", "shell", O(("command", "git status"))),
            R(7, "c2"),
            Ev(8, Text("t1", "All green.")),
        ]);
        AssertShape(transcript, (false, [1]), (true, [2, 4, 6]), (false, [8]));
        var steps = Group(transcript, 1);
        Assert.Equal("Received a message and ran 2 commands", steps.Summary);
        Assert.Equal("Received a message", steps.Steps[0].Title());
        Assert.Equal("lead", steps.Steps[0].Item.MessageSender?.Id);

        // A subagent's steps do not join it, and a background result keeps its own row.
        var other = Reduce([
            Ev(1, new LocalEventBody.Message(LocalMessageSource.Session("lead"), "Check this.")),
            Ev(2, Start("t1")),
            C(3, "c1", "read", O(("path", "a.txt")), agent: ["main", "sub"]),
        ]);
        AssertShape(other, (true, [1]), (true, [3]));
        Assert.Equal("Received a message", Group(other, 0).Summary);
        Assert.True(other.EndsWithLiveStepGroup == false || other.RunningTurnId is not null);
    }

    private static string Summary(params string[] names)
    {
        var events = new List<LocalEvent> { Ev(1, Start("t1")) };
        long seq = 2;
        for (var index = 0; index < names.Length; index++)
        {
            if (names[index] == "think")
            {
                events.Add(Ev(seq, Think("t1", "hm")));
                seq++;
            }
            else
            {
                events.Add(C(seq, $"c{index}", names[index], O(("path", "a.txt"), ("command", "ls"), ("pattern", "x"))));
                events.Add(R(seq + 1, $"c{index}"));
                seq += 2;
            }
        }
        var transcript = Reduce(events);
        Assert.Single(transcript.Segments);
        return Group(transcript, 0).Summary;
    }

    [Fact]
    public void SummaryCounts()
    {
        Assert.Equal("Ran ls", Summary("shell"));
        Assert.Equal("Read 3 files", Summary("read", "read", "read"));
        Assert.Equal("Read a.txt", Summary("read"));
        Assert.Equal("Ran a search and ran 2 commands", Summary("glob", "shell", "shell"));
        Assert.Equal("Thought", Summary("think"));
        Assert.Equal("Read 2 files, ran a search, and thought", Summary("read", "think", "grep", "read"));
        Assert.Equal("Used the browser 2 times", Summary("chrome_navigate", "chrome_get_text"));
        Assert.Equal("Used a tool", Summary("sessions_list"));
    }

    /// <summary>Edits, writes, subagents, background tasks, questions, session messages and unknown tools split the group.</summary>
    [Theory]
    [InlineData("edit")]
    [InlineData("write")]
    [InlineData("apply_patch")]
    [InlineData("edit_file")]
    [InlineData("subagent")]
    [InlineData("spawn_agent")]
    [InlineData("start_task")]
    [InlineData("task_stop")]
    [InlineData("question")]
    [InlineData("session_send")]
    [InlineData("wrap_up")]
    [InlineData("mystery_tool")]
    public void MutatingAndOtherToolsBreakTheGroup(string name)
    {
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "read", O(("path", "a"))),
            R(3, "c1"),
            C(4, "c2", name, O(("path", "a"))),
            R(5, "c2"),
            C(6, "c3", "read", O(("path", "b"))),
        ]);
        AssertShape(transcript, (true, [2]), (false, [4]), (true, [6]));
    }

    /// <summary>A tool result that carries a diff is a file change, whatever the tool's name.</summary>
    [Fact]
    public void ResultWithDiffLeavesTheGroup()
    {
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "read", O(("path", "a"))),
            C(3, "c2", "shell", O(("command", "sed -i s/a/b/ a"))),
            C(4, "c3", "read", O(("path", "a"))),
        ]);
        AssertShape(transcript, (true, [2, 3, 4]));
        transcript.Apply(R(5, "c2", detail: O(("path", "a"), ("diff", "-a\n+b"))));
        AssertShape(transcript, (true, [2]), (false, [3]), (true, [4]));
    }

    /// <summary>Approvals, assistant text, messages, task notes, another turn and another agent end a group.</summary>
    [Fact]
    public void OtherRowsEndTheGroup()
    {
        var approval = new LocalApproval("a1", "c9", "shell", "Run rm", "rm -rf build");
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "read", O(("path", "a"))),
            Ev(3, new LocalEventBody.ApprovalRequested("t1", approval)),
            C(4, "c2", "read", O(("path", "b"))),
            Ev(5, Text("t1", "ok")),
            C(6, "c3", "read", O(("path", "c"))),
            C(7, "c4", "read", O(("path", "d")), agent: ["main", "explore#1"]),
            C(8, "c5", "read", O(("path", "e")), agent: ["main", "explore#1"]),
            C(9, "c6", "read", O(("path", "f"))),
            Ev(10, new LocalEventBody.TaskNote("task_1", "done")),
            C(11, "c7", "read", O(("path", "g")), turn: "t1"),
            C(12, "c8", "read", O(("path", "h")), turn: "t2"),
        ]);
        AssertShape(transcript, (true, [2]), (false, [3]), (true, [4]), (false, [5]), (true, [6]), (true, [7, 8]),
            (true, [9]), (false, [10]), (true, [11]), (true, [12]));
        Assert.Equal([2L, 3, 4, 5, 6, 7, 9, 10, 11, 12], transcript.Segments.Select(s => s.Id));
    }

    /// <summary>Failed and denied steps stay in the group, counted in the summary and listed as failed.</summary>
    [Fact]
    public void FailuresAreSurfaced()
    {
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "read", O(("path", "a"))),
            R(3, "c1"),
            C(4, "c2", "shell", O(("command", "pnpm test"))),
            R(5, "c2", LocalToolStatus.Error, "1 test failed"),
            C(6, "c3", "read", O(("path", "/etc/secret"))),
            R(7, "c3", LocalToolStatus.Denied, "Permission denied: this session is read-only"),
        ]);
        AssertShape(transcript, (true, [2, 4, 6]));
        var steps = Group(transcript, 0);
        Assert.Equal(2, steps.FailedCount);
        Assert.Equal(1, steps.RefusedCount);
        Assert.Equal([4L, 6], steps.FailedSteps.Select(s => s.Id));
        // The refused read never ran: it is not counted as a read, and the row says why it was refused.
        Assert.Equal("1 failed, Refused: this session is read-only", steps.FailureSummary);
        Assert.Equal("Read a and ran pnpm test (1 failed, Refused: this session is read-only)", steps.FullSummary);
    }

    /// <summary>QA: a refused command's collapsed row read "Ran …, 1 failed". It says it was refused, and why.</summary>
    [Fact]
    public void ARefusedCallSaysRefusedInTheCollapsedRow()
    {
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "shell", O(("command", "rm -rf build"))),
            R(3, "c1", LocalToolStatus.Denied, "The user declined this action. Do not retry it or attempt it another way; stop and wait for the user."),
        ]);
        var steps = Group(transcript, 0);
        Assert.Equal("Refused: you declined it", steps.Summary);
        Assert.Null(steps.FailureSummary);
        Assert.DoesNotContain("Ran", steps.FullSummary);
        Assert.DoesNotContain("failed", steps.FullSummary);

        var two = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "shell", O(("command", "rm a"))),
            R(3, "c1", LocalToolStatus.Denied, "Permission denied: \"shell\" changes things and this session is read-only"),
            C(4, "c2", "shell", O(("command", "rm b"))),
            R(5, "c2", LocalToolStatus.Denied, "Error: approval for tool \"shell\" was cancelled"),
        ]);
        Assert.Equal("2 refused", Group(two, 0).Summary);
    }

    [Theory]
    [InlineData("The user declined this action (tool \"shell\") and said what to do instead:\nuse git clean", "you declined it")]
    [InlineData("Permission denied: this agent is read-only and cannot use \"edit\" to change files.", "this agent is read-only and cannot use \"edit\" to change files.")]
    [InlineData("Error: tool \"shell\" requires approval, but no approval channel is available: could not ask the user; not executed",
        "tool \"shell\" requires approval, but no approval channel is available: could not…")]
    [InlineData("", "not allowed")]
    [InlineData("first line\nsecond line", "first line")]
    public void RefusalReasonsAreShort(string output, string expected) => Assert.Equal(expected, LocalStepGroup.ShortRefusal(output));

    /// <summary>While a step runs the group shows it in the present tense; once done, the summary.</summary>
    [Fact]
    public void LiveLabelWhileRunning()
    {
        var transcript = Reduce([
            Ev(1, Msg("what is this")),
            Ev(2, Start("t1")),
            C(3, "c1", "read", O(("path", "README.md"))),
            R(4, "c1"),
            C(5, "c2", "read", O(("path", "docs/CLOUD_FUNCTION_DESIGN.md"))),
        ]);
        Assert.True(transcript.EndsWithLiveStepGroup);
        var steps = Group(transcript, 1);
        Assert.True(steps.IsRunning);
        Assert.Equal("Reading CLOUD_FUNCTION_DESIGN.md…", steps.LiveLabel);

        transcript.Apply([R(6, "c2"), C(7, "c3", "shell", O(("command", "ls -la\ncat README.md")))]);
        Assert.Equal("Running ls -la…", Group(transcript, 1).LiveLabel);
        transcript.Apply([C(8, "c4", "grep", O(("pattern", "TODO")))]);
        Assert.Equal("Searching for TODO…", Group(transcript, 1).LiveLabel);

        transcript.Apply([R(9, "c3"), R(10, "c4")]);
        steps = Group(transcript, 1);
        Assert.False(steps.IsRunning);
        Assert.Null(steps.LiveLabel);
        Assert.True(transcript.EndsWithLiveStepGroup); // the turn still runs; the next step may join

        transcript.Apply(Ev(11, Text("t1", "Done.")));
        Assert.False(transcript.EndsWithLiveStepGroup);
        transcript.Apply(Ev(12, Finish("t1")));
        Assert.Null(transcript.RunningTurnId);
        Assert.Equal("Read 2 files, ran a search, and ran a command", Group(transcript, 1).Summary);
    }

    /// <summary>A thought's duration is measured from the row before it.</summary>
    [Fact]
    public void ThoughtDuration()
    {
        var transcript = Reduce([
            At(1, Msg("go"), 10_000),
            At(2, Think("t1", "a"), 13_400),
            C(3, "c1", "read", O(("path", "a"))),
            At(4, Think("t1", "b"), 3_500),
        ]);
        Assert.Equal(["Thought for 3s", "Read a", "Thought"], Group(transcript, 1).Steps.Select(s => s.Title()));
    }

    /// <summary>A result that arrives before its call has no name: its own row until the call names it.</summary>
    [Fact]
    public void LateCallNameRebuildsSegments()
    {
        var transcript = Reduce([
            Ev(1, Start("t1")),
            C(2, "c1", "read", O(("path", "a"))),
            R(3, "c2"),
            C(4, "c3", "read", O(("path", "b"))),
        ]);
        AssertShape(transcript, (true, [2]), (false, [3]), (true, [4]));
        transcript.Apply(C(5, "c2", "glob", O(("pattern", "*"))));
        AssertShape(transcript, (true, [2, 3, 4]));
        Assert.Equal(LocalTranscriptSegment.Build(transcript.Items), transcript.Segments);
    }

    /// <summary>The incremental segments equal a rebuild from scratch over a large mixed transcript.</summary>
    [Fact]
    public void IncrementalSegmentsMatchRebuild()
    {
        var transcript = Reduce(PerfFixtures.Events(5_000));
        Assert.Equal(LocalTranscriptSegment.Build(transcript.Items), transcript.Segments);
        Assert.Equal(transcript.Items.Count, transcript.Segments.Sum(s => s.Count));
    }

    // Computer-use titles (ComputerUseRules labels).
    [Fact]
    public void ComputerStepTitles()
    {
        var act = new LocalToolCallEntry("c", "t", "computer_act",
            O(("app", "Notes"), ("actions", A(O(("action", "type"), ("text", "a long line of text to type in")), O(("action", "press"), ("keys", "cmd+s"))))));
        Assert.Equal(LocalStepKind.Computer, act.StepKind);
        Assert.Equal("Typing “a long line of text to …” in Notes (+1 more)", Steps(act).Title());
        Assert.Equal("Typing “a long line of text to …” in Notes… (+1 more)", Steps(act).Title(running: true));
        var press = new LocalToolCallEntry("c", "t", "computer_act", O(("app", "Notes"), ("action", "press"), ("keys", "cmd+shift+n")));
        Assert.Equal("Pressing Ctrl+Shift+N in Notes", Steps(press).Title());
        var bad = new LocalToolCallEntry("c", "t", "computer_act", O(("app", "Notes"), ("action", "click")));
        Assert.Equal("Acting in Notes", Steps(bad).Title());
        var snapshot = new LocalToolCallEntry("c", "t", "computer_snapshot", O(("app", "Finder")));
        Assert.Equal("Read the window of Finder", Steps(snapshot).Title());
        var access = new LocalToolCallEntry("c", "t", "computer_request_access", O(("apps", A("Notes", "Mail"))));
        Assert.Equal("Asked to use Notes, Mail", Steps(access).Title());
        Assert.Equal("Listing apps…", Steps(new LocalToolCallEntry("c", "t", "computer_list_apps", Empty)).Title(running: true));

        static LocalStepGroup.Step Steps(LocalToolCallEntry call) =>
            new LocalStepGroup([new LocalTranscriptItem(1, 0, LocalEvent.MainPath, new LocalTranscriptKind.Tool(call))], null).Steps[0];
    }
}
