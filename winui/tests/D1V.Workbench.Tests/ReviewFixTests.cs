using System.Collections.ObjectModel;
using System.Text;
using System.Text.RegularExpressions;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Transcript;
using D1V.Tests.Shared;
using D1V.Workbench.Conversation;
using D1V.Workbench.NewSession;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// Regression (D3): with one answer tens of thousands of pixels tall in the list, a wheel scroll
/// jumped back to that row (the list's layout places unmeasured rows by the average height). A long
/// answer is now several rows of comparable size, split between Markdown blocks.
/// </summary>
public sealed class LongAnswerRowTests
{
    private const string Sid = "s1";
    private static LocalEvent Ev(long seq, LocalEventBody body) => new(Sid, seq, seq * 1000, ValueList<string>.Empty, body);

    private static ConversationContext Context() =>
        new(Sid, null, _ => true, IsWorking: false, IsConnected: true, _ => null, _ => null);

    private static string LongAnswer(int paragraphs, int length = 900)
    {
        var text = new StringBuilder();
        for (var i = 0; i < paragraphs; i++)
        {
            text.Append("Paragraph ").Append(i).Append(": ").Append(new string('x', length)).Append("\n\n");
            if (i % 7 == 3) text.Append("```csharp\nvar a = ").Append(i).Append(";\n```\n\n");
        }
        return text.ToString();
    }

    private static LocalTranscript Transcript(string answer, bool finished = true)
    {
        var transcript = new LocalTranscript(Sid);
        var events = new List<LocalEvent>
        {
            Ev(1, new LocalEventBody.Message(LocalMessageSource.User, "explain everything", LocalMessageExtras.None)),
            Ev(2, new LocalEventBody.TurnStarted("t1")),
            Ev(3, new LocalEventBody.AssistantText("t1", answer)),
        };
        if (finished) events.Add(Ev(4, new LocalEventBody.TurnFinished("t1", LocalTurnOutcome.Completed, null, new LocalUsage())));
        transcript.Apply(events);
        return transcript;
    }

    [Fact]
    public void ShortAnswersStayOneRow()
    {
        Assert.Equal(["hello"], AssistantChunks.Split("hello"));
        var rows = ConversationRowMapper.MapItems(Transcript("A short answer."), Context());
        var answer = Assert.Single(rows.OfType<AssistantRow>());
        Assert.Equal("e3", answer.Key);
        Assert.Equal(1, answer.Parts);
    }

    [Fact]
    public void ALongAnswerIsSplitBetweenBlocksIntoRowsOfComparableSize()
    {
        var text = LongAnswer(200); // ~190,000 characters
        var parts = AssistantChunks.Split(text);
        Assert.True(parts.Count >= text.Length / AssistantChunks.HardLength, $"{parts.Count} parts");
        Assert.All(parts, p => Assert.InRange(p.Length, 1, AssistantChunks.HardLength + 1000));
        // Cut only between blocks here: the parts put together are the answer.
        Assert.Equal(text, string.Concat(parts));
        Assert.All(parts.Take(parts.Count - 1), p => Assert.EndsWith("\n\n", p));
        Assert.All(parts, p => Assert.Equal(0, Regex.Matches(p, "^```", RegexOptions.Multiline).Count % 2));

        var rows = ConversationRowMapper.MapItems(Transcript(text), Context());
        var answer = rows.OfType<AssistantRow>().ToList();
        Assert.Equal(parts.Count, answer.Count);
        Assert.Equal(rows.Count, rows.Select(r => r.Key).Distinct().Count());
        Assert.Equal("e3", answer[0].Key);
        Assert.All(answer, r => Assert.Equal(text, r.FullText)); // Copy is the whole answer
        Assert.All(answer, r => Assert.Equal(answer[0].AnswerEndSeq, r.AnswerEndSeq));
        Assert.Equal(Enumerable.Range(0, answer.Count), answer.Select(r => r.Part));
        // The parts are consecutive rows, in order.
        var first = rows.IndexOf(answer[0]);
        Assert.Equal(answer, rows.Skip(first).Take(answer.Count).Cast<AssistantRow>());
        // Rows of comparable size: no row is more than a few times the average.
        var average = rows.OfType<AssistantRow>().Average(r => r.Markdown.Length);
        Assert.All(answer, r => Assert.True(r.Markdown.Length <= 3 * average, $"{r.Markdown.Length} vs {average}"));
    }

    [Fact]
    public void AHugeCodeBlockIsCutBetweenLinesAndStaysAFence()
    {
        var code = new StringBuilder("Here is the file:\n\n```json\n");
        for (var i = 0; i < 3000; i++) code.Append("  \"key").Append(i).Append("\": \"value value value\",\n");
        code.Append("```\n\nDone.");
        var parts = AssistantChunks.Split(code.ToString());
        Assert.True(parts.Count > 3);
        Assert.All(parts, p => Assert.True(p.Length <= AssistantChunks.HardLength + 200, p.Length.ToString()));
        // Each part renders on its own: its fences are balanced, and continued parts reopen ```json.
        Assert.All(parts, p => Assert.Equal(0, Regex.Matches(p, "^```", RegexOptions.Multiline).Count % 2));
        Assert.All(parts.Skip(1).Take(parts.Count - 2), p => Assert.StartsWith("```json\n", p));
        var lines = string.Concat(parts).Split('\n').Count(l => l.StartsWith("  \"key"));
        Assert.Equal(3000, lines);
    }

    [Fact]
    public void RowIdentityStaysWhileTheTranscriptGrows()
    {
        // The rows' keys of the long answer do not change when later events arrive, so the list
        // keeps its elements (nothing moves, nothing is re-made above the reader).
        var text = LongAnswer(60);
        var transcript = Transcript(text, finished: false);
        var slots = new ObservableCollection<RowSlot>();
        RowDiff.Apply(slots, ConversationRowMapper.MapItems(transcript, Context()));
        var before = slots.ToList();
        transcript.Apply(Ev(4, new LocalEventBody.TurnFinished("t1", LocalTurnOutcome.Completed, null, new LocalUsage())));
        var result = RowDiff.Apply(slots, ConversationRowMapper.MapItems(transcript, Context()));
        Assert.Equal(0, result.Removed);
        Assert.Equal(1, result.Inserted);
        Assert.Equal(before, slots.Take(before.Count));
    }
}

/// <summary>Regression (D2): Enter in New Session's first message added a line instead of starting, unlike the Mac.</summary>
public sealed class NewSessionKeyTests
{
    [Fact]
    public void EnterStartsShiftEnterAddsALine()
    {
        Assert.Equal(NewSessionKeyAction.Start, NewSessionKeys.Enter(shift: false, control: false, alt: false, composing: false));
        Assert.Equal(NewSessionKeyAction.Start, NewSessionKeys.Enter(shift: false, control: true, alt: false, composing: false));
        Assert.Equal(NewSessionKeyAction.TextBox, NewSessionKeys.Enter(shift: true, control: false, alt: false, composing: false));
        Assert.Equal(NewSessionKeyAction.TextBox, NewSessionKeys.Enter(shift: false, control: false, alt: true, composing: false));
        // An input method composing (pinyin) commits with Enter: never starts the session.
        Assert.Equal(NewSessionKeyAction.TextBox, NewSessionKeys.Enter(shift: false, control: false, alt: false, composing: true));
        Assert.Equal(NewSessionKeyAction.TextBox, NewSessionKeys.Enter(shift: false, control: true, alt: false, composing: true));
    }
}

/// <summary>A rejection's note reaches the decided card's row.</summary>
public sealed class ApprovalFeedbackRowTests
{
    [Fact]
    public void TheDecidedCardCarriesTheRejectionNote()
    {
        const string sid = "s1";
        LocalEvent Ev(long seq, LocalEventBody body) => new(sid, seq, seq * 1000, ValueList<string>.Empty, body);
        var transcript = new LocalTranscript(sid);
        transcript.Apply([
            Ev(1, new LocalEventBody.TurnStarted("t1")),
            Ev(2, new LocalEventBody.ApprovalRequested("t1", new LocalApproval("a1", "c1", "shell", "Delete build", "rm -rf build"))),
            Ev(3, new LocalEventBody.ApprovalResolved("a1", LocalDecision.Reject, LocalMessageSource.User) { Feedback = "keep the build folder" }),
        ]);
        var rows = ConversationRowMapper.MapItems(transcript, new ConversationContext(sid, null, _ => true, false, true, _ => null, _ => null));
        var card = Assert.Single(rows.OfType<ApprovalRow>());
        Assert.Equal(LocalDecision.Reject, card.Entry.Decision);
        Assert.Equal("keep the build folder", card.Entry.Feedback);
    }
}

/// <summary>An in-place edit against a daemon without <c>sessions.rewind</c>: the editor closes and the composer says why.</summary>
public sealed class EditWithoutRewindTests
{
    [Fact]
    public Task TheEditorClosesWhenRewindIsMissing() => OnUi(async ui =>
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), null, null, listsMethods: false, withoutMethods: [LocalMethod.SessionsRewind]);
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        try
        {
            await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5, "not connected");
            var center = new ComposerCenter();
            using var model = new ConversationViewModel(store, DemoLocalDaemon.DocsSession, center);
            await Eventually(() => model.RowList().OfType<TurnEndRow>().Any() && !store.IsWorking(DemoLocalDaemon.DocsSession), "transcript did not load");
            model.Refresh();
            var row = model.RowList().OfType<UserMessageRow>().Last();
            Assert.True(row.Actions.ShowsEdit);
            Assert.True(model.CanSaveEdit(row, "edited text"), row.Actions.EditDetail);

            // null: the editor closes (the view ends the edit), rather than showing an error in it.
            Assert.Null(await model.SaveEditAsync(row, "edited text"));
            Assert.False(center.Supports(LocalMethod.SessionsRewind));
            Assert.False(model.RowList().OfType<UserMessageRow>().Last().Actions.ShowsEdit);
            Assert.False(string.IsNullOrEmpty(center.State(DemoLocalDaemon.DocsSession, store).Error));
            Assert.False(model.Busy);
        }
        finally
        {
            store.Disconnect();
            daemon.Dispose();
        }
    });
}

/// <summary>Whole-solution checks over the sources (E): handlers, strings, leftovers.</summary>
public sealed class SourceHygieneTests
{
    /// <summary>The view code: what runs in the app's windows (the gallery and the release folders are not checked here).</summary>
    private static IEnumerable<string> ViewFiles() =>
        new[] { "src/D1V.Workbench", "src/D1V.Controls", "src/D1V.App" }
            .SelectMany(SourceTree.CSharpFiles)
            .Where(p => !p.Replace('\\', '/').Contains("/Model/"));

    private static string Name(string path) => Path.GetRelativePath(SourceTree.Require(), path).Replace('\\', '/');

    /// <summary>
    /// Regression (M5): an exception out of an async event handler went to the dispatcher. Handlers
    /// start their work through AsyncHandler.Run, and every async void method catches.
    /// </summary>
    [SourceFact]
    public void AsyncHandlersCatchTheirFailures()
    {
        var problems = new List<string>();
        var lambda = new Regex(@"async\s*(\([^()]*\)|[A-Za-z_]\w*)\s*=>");
        var allowedBefore = new[] { "AsyncHandler.Run(", "Task.Run(", "RunAsync(", "LinkButton(" };
        var method = new Regex(@"\basync\s+void\s+(\w+)\s*\(");
        foreach (var file in ViewFiles())
        {
            var text = File.ReadAllText(file);
            var lines = text.Split('\n');
            for (var i = 0; i < lines.Length; i++)
            {
                var line = lines[i];
                if (line.TrimStart().StartsWith("//") || line.TrimStart().StartsWith("///")) continue;
                foreach (Match m in lambda.Matches(line))
                {
                    var before = line[..m.Index];
                    if (!allowedBefore.Any(a => before.TrimEnd().EndsWith(a.TrimEnd('(') + "(") || before.Contains(a)))
                        problems.Add($"{Name(file)}:{i + 1}: async lambda outside AsyncHandler.Run: {line.Trim()}");
                }
            }
            foreach (Match m in method.Matches(text))
            {
                if (m.Groups[1].Value == "Run" && file.EndsWith("AsyncHandler.cs")) continue;
                var bodyStart = text.IndexOf('{', m.Index);
                var depth = 0;
                var end = bodyStart;
                for (; end < text.Length; end++)
                {
                    if (text[end] == '{') depth++;
                    else if (text[end] == '}' && --depth == 0) break;
                }
                var body = text[bodyStart..end];
                if (!body.Contains("catch")) problems.Add($"{Name(file)}: async void {m.Groups[1].Value} does not catch");
            }
        }
        Assert.True(problems.Count == 0, string.Join("\n", problems));
    }

    /// <summary>No leftover markers or stubs in what ships.</summary>
    [SourceFact]
    public void NoTodosOrStubsInTheApp()
    {
        var marker = new Regex(@"//.*\b(TODO|FIXME|HACK)\b|NotImplementedException|Lorem ipsum");
        var found = SourceTree.CSharpFiles("src")
            .SelectMany(f => File.ReadLines(f).Select((line, i) => (f, i, line)))
            .Where(x => marker.IsMatch(x.line))
            .Select(x => $"{Name(x.f)}:{x.i + 1}: {x.line.Trim()}")
            .ToList();
        Assert.True(found.Count == 0, string.Join("\n", found));
    }

    /// <summary>
    /// User-visible text in view code comes from the string tables: a literal with English words set
    /// as a control's text, title, tooltip or accessible name is reported. Product names, key names and
    /// example addresses are allowed.
    /// </summary>
    [SourceFact]
    public void NoHardCodedEnglishInViewCode()
    {
        var sinks = new Regex(
            @"\b(Text|Content|Title|PlaceholderText|Header|Message|PrimaryButtonText|SecondaryButtonText|CloseButtonText|OnContent|OffContent|Description)\s*=\s*\$?""(?<s>(?:[^""\\]|\\.)*)""" +
            @"|\b(SetName|SetToolTip|SetHelpText)\([^,()]+,\s*\$?""(?<s>(?:[^""\\]|\\.)*)""" +
            @"|\b(?:Ui|UI)\.(?:Button|Text|MenuItem|Outline|Filled|Chip|SectionTitle|EmptyState)\(\$?""(?<s>(?:[^""\\]|\\.)*)""");
        var allowed = new Regex(@"\bD1V\b|\bPAI\b|\bOllama\b|\bLM Studio\b|\bEsc\b|\bCtrl\+\w+|https?://\S+|\\u[0-9A-Fa-f]{4}|\{[^}]*\}");
        var word = new Regex(@"[A-Za-z]{3,}");
        var found = new List<string>();
        foreach (var file in ViewFiles())
        {
            var lines = File.ReadAllLines(file);
            for (var i = 0; i < lines.Length; i++)
            {
                if (lines[i].TrimStart().StartsWith("//")) continue;
                foreach (Match m in sinks.Matches(lines[i]))
                {
                    var rest = allowed.Replace(m.Groups["s"].Value, " ");
                    if (word.IsMatch(rest)) found.Add($"{Name(file)}:{i + 1}: \"{m.Groups["s"].Value}\"");
                }
            }
        }
        Assert.True(found.Count == 0, "Hard-coded text (move it to a .resw):\n" + string.Join("\n", found));
        // The check itself catches the forms it looks for.
        Assert.Matches(sinks, "new TextBlock { Text = \"Hello there\" }");
        Assert.Matches(sinks, "AutomationProperties.SetName(button, \"Close panel\")");
    }

    /// <summary>Every string key the views look up exists in its English table (the Chinese one is checked against it).</summary>
    [SourceFact]
    public void EveryKeyLookedUpExists()
    {
        var root = SourceTree.Require();
        HashSet<string> Keys(string table) =>
            Regex.Matches(File.ReadAllText(Path.Combine(root, table)), "<data name=\"([^\"]+)\"").Select(m => m.Groups[1].Value).ToHashSet();
        var tables = new (Regex Lookup, string Table, string Folder)[]
        {
            (new(@"\bLoc\.(?:Get|Format)\(""([^""]+)"""), "src/D1V.App/Strings/en-US/Resources.resw", "src/D1V.App"),
            (new(@"(?<![\w.])(?:Strings|CStrings)\.(?:Get|Format)\(""([^""]+)"""), "src/D1V.Controls/Strings/en-US/Resources.resw", "src"),
            (new(@"\bViewStrings\.TF?\(""([^""]+)"""), "src/D1V.Workbench/Strings/en-US/Views.resw", "src"),
            (new(@"\bConversationStrings\.(?:Get|Format)\(""([^""]+)"""), "src/D1V.Workbench/Strings/en-US/Conversation.resw", "src"),
            (new(@"\bAccountStrings\.TF?\(""([^""]+)"""), "src/D1V.Workbench/Strings/en-US/Account.resw", "src"),
        };
        var missing = new List<string>();
        foreach (var (lookup, table, folder) in tables)
        {
            var keys = Keys(table);
            foreach (var file in SourceTree.CSharpFiles(folder).Where(f => !f.Contains("Gallery")))
                foreach (Match m in lookup.Matches(File.ReadAllText(file)))
                {
                    var key = m.Groups[1].Value.Replace('/', '.');
                    if (key.EndsWith('_')) continue; // a prefix completed at run time
                    if (!keys.Contains(key)) missing.Add($"{Name(file)}: {key} not in {table}");
                }
        }
        // The conversation's rows also read the controls' table through CStrings.
        Assert.True(missing.Count == 0, string.Join("\n", missing.Distinct()));
    }
}

/// <summary>An approval card drawn from an older state never answers: only an approval the store still has pending is sent, once.</summary>
public sealed class StaleApprovalTests
{
    [Fact]
    public Task OnlyAPendingApprovalIsAnsweredAndOnlyOnce() => OnUi(async ui =>
    {
        using var fixture = await StartAsync(ui);
        var store = fixture.Store;
        var id = DemoLocalDaemon.CheckoutSession;
        store.Open(id);
        await Eventually(() => store.TranscriptState(id).PendingApprovals.Count > 0, "no pending approval");
        using var model = new ConversationViewModel(store, id, fixture.Center);
        model.Refresh();
        var entry = model.RowList().OfType<ApprovalRow>().Single(r => r.Entry.IsPending).Entry;

        // A card for an approval the store does not have (stale: decided elsewhere, or after a rebuild).
        var stale = entry with { Approval = entry.Approval with { Id = "apr_gone" } };
        Assert.False(model.Respond(stale, LocalDecision.AllowOnce, null));

        // The real one: sent once; a second click on the same card sends nothing.
        Assert.True(model.Respond(entry, LocalDecision.AllowOnce, null));
        Assert.False(model.Respond(entry, LocalDecision.AllowOnce, null));
        await Eventually(() => store.TranscriptState(id).PendingApprovals.All(a => a.Approval.Id != entry.Approval.Id), "not answered");
        Assert.Single(fixture.Daemon.ReceivedParams<LocalApprovalsRespondParams>(LocalMethod.ApprovalsRespond));
        // Decided now: the old entry stays refused.
        Assert.False(model.Respond(entry, LocalDecision.Reject, "late"));
    });
}
