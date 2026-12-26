using D1V.Core.Options;
using D1V.Core.Workbench;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Tests;

// Port of ComposerTests.swift. The tests over DemoLocalDaemon run against FakeComposerHost
// (ComposerTestSupport.cs) where the assertions stay meaningful.

/// <summary>The composer's wire types: attachments and mentions, file search, custom commands, fork, side questions, subtasks and compaction.</summary>
public class ComposerProtocolTests
{
    private static JsonValue Json<TValue>(TValue value) where TValue : IWire<TValue> => JsonValue.Parse(Wire.Encode(value));

    [Fact]
    public void SendParamsCarryAttachmentsAndMentionsOnlyWhenPresent()
    {
        var plain = Json(new LocalSessionsSendParams("s", "hi"));
        Assert.Equal(["delivery", "session_id", "text"], plain.ObjectValue!.Keys.Order()); // an older daemon sees the same request as before

        var parameters = new LocalSessionsSendParams("s", "look @src/parser.rs @Helper", LocalDelivery.Steer,
            [new LocalAttachment("/tmp/shot.png", "shot.png", "image/png", LocalAttachmentKind.Image), new LocalAttachment("/tmp/data.csv", "data.csv")],
            [LocalMention.File("src/parser.rs"), LocalMention.Session("ses_2", "Helper")]);
        var json = Json(parameters);
        Assert.Equal("steer", json["delivery"]?.StringValue);
        var attachments = json["attachments"]!.ArrayValue!;
        Assert.Equal("image", attachments[0]["kind"]?.StringValue);
        Assert.Equal("image/png", attachments[0]["mime"]?.StringValue);
        Assert.Null(attachments[1]["mime"]); // no mime for a plain file
        Assert.Null(attachments[0]["size"]); // the size is the daemon's to fill in
        var mentions = json["mentions"]!.ArrayValue!;
        Assert.Equal(T.O(("kind", "file"), ("path", "src/parser.rs")), mentions[0]);
        Assert.Equal(T.O(("kind", "session"), ("session_id", "ses_2"), ("title", "Helper")), mentions[1]);

        Assert.Equal(parameters, Wire.Decode<LocalSessionsSendParams>(Wire.Encode(parameters)));
        // Empty text with an attachment is a valid message.
        var empty = Wire.Decode<LocalSessionsSendParams>("""{"session_id":"s","attachments":[{"path":"/a.pdf","name":"a.pdf","kind":"pdf"}]}""");
        Assert.Equal("", empty.Text);
        Assert.Equal(LocalAttachmentKind.Pdf, empty.Attachments[0].Kind);
    }

    [Fact]
    public void MessageEventCarriesAttachmentsAndMentions()
    {
        var line = """
            {"session_id":"s","seq":3,"at":1,"agent_path":["main"],"type":"message","source":{"kind":"user"},"text":"see",
             "attachments":[{"path":"/home/attachments/s/ab12.png","name":"shot.png","mime":"image/png","kind":"image","size":12345}],
             "mentions":[{"kind":"file","path":"src/a.rs"},{"kind":"session","session_id":"ses_9","title":"Helper"},{"kind":"url","url":"x"}]}
            """;
        var ev = Wire.Decode<LocalEvent>(line);
        var message = Assert.IsType<LocalEventBody.Message>(ev.Body);
        Assert.Equal(LocalMessageSource.User, message.Source);
        Assert.Equal("see", message.Text);
        Assert.Equal([new LocalAttachment("/home/attachments/s/ab12.png", "shot.png", "image/png", LocalAttachmentKind.Image, 12345)], message.Extras.Attachments);
        Assert.Equal([LocalMention.File("src/a.rs"), LocalMention.Session("ses_9", "Helper"), LocalMention.Unknown("url")], message.Extras.Mentions);

        // The daemon's resolution of mentions.
        var resolved = Assert.IsType<LocalEventBody.Message>(Wire.Decode<LocalEvent>("""
            {"session_id":"s","seq":4,"at":1,"agent_path":["main"],"type":"message","source":{"kind":"user"},"text":"x",
             "mentions":[{"kind":"file","path":"a.rs","resolved_path":"/p/a.rs","exists":false},{"kind":"session","session_id":"ses_9","title":"Helper","state":"idle"}]}
            """).Body);
        Assert.Equal([LocalMention.File("a.rs", "/p/a.rs", false), LocalMention.Session("ses_9", "Helper", LocalSessionState.Idle)], resolved.Extras.Mentions);
        Assert.Equal("a.rs", resolved.Extras.Mentions[0].Label);

        // A plain message has no extras and encodes without the keys.
        var plain = Json(new LocalEvent("s", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "hi")));
        Assert.Null(plain["attachments"]);
        Assert.Null(plain["mentions"]);
        // The extras survive a round trip, except mentions this client does not know.
        Assert.Equal(ev.Body, Wire.Decode<LocalEvent>(Wire.Encode(ev)).Body);
    }

    [Fact]
    public void SessionInfoLinksAndCreateReportTo()
    {
        var info = Wire.Decode<LocalSessionInfo>("""
            {"id":"ses_2","title":"why sqlite?","cwd":"/p","state":"running","preset":"read_only","engine":"native","model":"m","color":1,
             "last_seq":0,"created_at":1,"updated_at":2,"side_of":"ses_1","forked_from":"ses_0","report_to":"ses_7"}
            """);
        Assert.Equal("ses_1", info.SideOf);
        Assert.Equal("ses_0", info.ForkedFrom);
        Assert.Equal("ses_7", info.ReportTo);
        Assert.Equal(1, info.OriginNoteSeq); // a linked subtask's note is its first event
        var side = Wire.Decode<LocalSessionInfo>("""
            {"id":"ses_3","title":"q","cwd":"/p","state":"idle","preset":"read_only","engine":"native","model":"m","color":1,
             "last_seq":9,"created_at":1,"updated_at":2,"side_of":"ses_1","seeded_through":7}
            """);
        Assert.Equal(7, side.SeededThrough);
        Assert.Equal(8, side.OriginNoteSeq); // the note for the model follows the copied history
        Assert.Equal(1, (T.Session("x") with { ReportTo = "p" }).OriginNoteSeq);
        Assert.True(info.IsSide);
        var older = Wire.Decode<LocalSessionInfo>("""
            {"id":"ses_2","title":"t","cwd":"/p","state":"idle","preset":"ask","engine":"native","model":"m","color":1,"last_seq":0,"created_at":1,"updated_at":2}
            """);
        Assert.Null(older.SideOf);
        Assert.False(older.IsSide);

        Assert.Null(Json(new LocalSessionsCreateParams { Cwd = "/p" })["report_to"]);
        Assert.Equal("ses_1", Json(new LocalSessionsCreateParams { Cwd = "/p", ReportTo = "ses_1" })["report_to"]?.StringValue);
    }

    [Fact]
    public void NewMethodParamsAndResults()
    {
        Assert.Equal(T.O(("cwd", "/p"), ("query", "pars"), ("limit", 50)), Json(new LocalFilesSearchParams("/p", "pars")));
        var result = Wire.Decode<LocalFilesSearchResult>("""{"items":[{"path":"src/parser.rs","kind":"file"},{"path":"src/parse/","kind":"dir"}],"truncated":true}""");
        Assert.Equal(["parser.rs", "parse"], result.Items.Select(i => i.Name));
        Assert.Equal([false, true], result.Items.Select(i => i.IsDirectory));
        Assert.Equal(["src/", "src/"], result.Items.Select(i => i.Parent));
        Assert.True(result.Truncated);

        var commands = Wire.Decode<LocalCommandsListResult>("""
            {"commands":[{"name":"review","description":"Review the diff","argument_hint":"[path]","source":"project","path":"/p/.claude/commands/review.md"},
                         {"name":"git:log","source":"user"}]}
            """).Commands;
        Assert.Equal(new LocalCustomCommand("review", "Review the diff", "[path]", LocalCommandSource.Project, "/p/.claude/commands/review.md"), commands[0]);
        Assert.Equal("", commands[1].Description);
        Assert.Equal(LocalCommandSource.User, commands[1].Source);
        Assert.Equal(T.O(("cwd", "/p"), ("name", "review"), ("arguments", "src/")), Json(new LocalCommandsExpandParams("/p", "review", "src/")));
        Assert.Equal("Review src/", Wire.Decode<LocalCommandsExpandResult>("""{"text":"Review src/"}""").Text);

        Assert.Equal(T.O(("session_id", "s")), Json(new LocalSessionsForkParams("s")));
        Assert.Equal(T.O(("session_id", "s"), ("text", "why?")), Json(new LocalSessionsSideParams("s", "why?")));
        Assert.True(LocalMethod.FilesSearch == "files.search" && LocalMethod.SessionsSide == "sessions.side" && LocalMethod.SessionsCompact == "sessions.compact");
    }

    [Fact]
    public void MessageExtrasReachTheTranscriptRow()
    {
        var extras = new LocalMessageExtras([new LocalAttachment("/a.png", "a.png", "image/png", LocalAttachmentKind.Image, 3)], [LocalMention.File("src/")]);
        var transcript = T.Reduce([
            new LocalEvent("s1", 1, 0, new LocalEventBody.Message(LocalMessageSource.User, "", extras)),
            new LocalEvent("s1", 2, 0, new LocalEventBody.Message(LocalMessageSource.User, "plain")),
        ]);
        Assert.Equal(2, transcript.Items.Count);
        Assert.Equal(extras, transcript.Items[0].Extras);
        Assert.Null(transcript.Items[1].Extras);
        var row = Assert.IsType<LocalTranscriptKind.Message>(transcript.Items[0].Kind);
        Assert.Equal("", row.Text); // a message can be attachments only
    }

    [Fact]
    public void SideSessionsAreNotSessionsOfTheirOwn()
    {
        static LocalSessionInfo Session(string id, long updated, string? sideOf = null, LocalSessionState state = LocalSessionState.Idle) =>
            new() { Id = id, Title = id, Cwd = "/p", State = state, Model = "m", CreatedAt = updated, UpdatedAt = updated, SideOf = sideOf };
        var directory = new LocalSessionDirectory([
            Session("main", 1), Session("side1", 5, "main"), Session("side2", 3, "main"),
            Session("old", 4, "main", LocalSessionState.Archived), Session("other", 2),
        ]);
        Assert.Equal(["other", "main"], directory.Sorted.Select(s => s.Id)); // the sidebar and the task page never list side sessions
        Assert.Equal(["side2", "side1"], directory.SideSessions("main").Select(s => s.Id)); // oldest first, archived ones closed
    }
}

/// <summary>When the <c>/</c> and <c>@</c> menus open and what they hold.</summary>
public class ComposerTriggerTests
{
    private static ComposerTrigger? Detect(string text, int? caret = null) => ComposerTriggerParser.Detect(text, caret ?? text.Length);

    [Fact]
    public void SlashOpensOnlyAtTheStartOfTheMessage()
    {
        Assert.Equal(new ComposerTrigger(ComposerTriggerKind.Slash, 0, ""), Detect("/"));
        Assert.Equal(new ComposerTrigger(ComposerTriggerKind.Slash, 0, "bt"), Detect("/bt"));
        Assert.Equal("re", Detect("  /re")?.Query); // after leading whitespace
        Assert.Equal(1, Detect("\n/re")?.Location); // after an empty first line
        Assert.Null(Detect("hello /btw")); // not in the middle of a message
        Assert.Null(Detect("a\n/btw")); // not after text on an earlier line
        Assert.Null(Detect("/btw ")); // closes once arguments start
        Assert.Null(Detect("/Users/me")); // a path is not a command
        Assert.Null(Detect("x/y"));
        Assert.Equal("bt", Detect("/btw why", 3)?.Query); // the query ends at the caret
    }

    [Fact]
    public void MentionOpensAtAWordStart()
    {
        Assert.Equal(new ComposerTrigger(ComposerTriggerKind.Mention, 0, ""), Detect("@"));
        Assert.Equal(new ComposerTrigger(ComposerTriggerKind.Mention, 8, "src/pa"), Detect("look at @src/pa"));
        Assert.Equal("文件", Detect("看看 @文件")?.Query);
        Assert.Null(Detect("mail@example.com")); // not inside a word
        Assert.Null(Detect("@src/a.rs done")); // closed after a space
        Assert.Equal("src", Detect("@src/a.rs done", 4)?.Query);
        Assert.Equal(new ComposerTextRange(0, 3), Detect("@ab")?.Range);
        Assert.Null(ComposerTriggerParser.Detect("@abc", new ComposerTextRange(1, 2))); // a selection opens nothing
    }

    [Fact]
    public void TrackerHoldsStillWhileComposingAndHonoursEsc()
    {
        var tracker = new ComposerTriggerTracker();
        Assert.Equal("sr", tracker.Update("@sr", ComposerTextRange.Caret(3), isComposing: false)?.Query);
        // Pinyin being composed after the trigger is not a query yet.
        Assert.Equal("sr", tracker.Update("@srwen'jian", ComposerTextRange.Caret(11), isComposing: true)?.Query);
        Assert.Equal("sr文件", tracker.Update("@sr文件", ComposerTextRange.Caret(5), isComposing: false)?.Query);

        tracker.Dismiss();
        Assert.Null(tracker.Current);
        Assert.Null(tracker.Update("@sr文件x", ComposerTextRange.Caret(6), isComposing: false)); // a dismissed trigger stays closed while it lasts
        Assert.Null(tracker.Update("", ComposerTextRange.Caret(0), isComposing: false));
        Assert.NotNull(tracker.Update("@", ComposerTextRange.Caret(1), isComposing: false)); // a new trigger opens again
    }
}

/// <summary>Slash commands: parsing, the built-ins, ranking and the menu rows.</summary>
public class ComposerCommandTests
{
    [Fact]
    public void ParsesCommandLines()
    {
        Assert.Equal(new ComposerCommandLine("btw", "why?"), ComposerCommandLine.Parse("/btw why?"));
        Assert.Equal(new ComposerCommandLine("fork", ""), ComposerCommandLine.Parse("  /fork"));
        Assert.Equal(new ComposerCommandLine("subtask", "write the tests\nthen run them"), ComposerCommandLine.Parse("/subtask write the tests\nthen run them "));
        Assert.Equal("git:log", ComposerCommandLine.Parse("/git:log --oneline")?.Name);
        Assert.Null(ComposerCommandLine.Parse("/Users/me/file.txt is broken"));
        Assert.Null(ComposerCommandLine.Parse("/ hello"));
        Assert.Null(ComposerCommandLine.Parse("hi /btw"));
        Assert.Equal(ComposerBuiltin.Btw, ComposerBuiltins.FromName("btw"));
        Assert.True(ComposerBuiltin.Btw.TakesArguments());
        Assert.False(ComposerBuiltin.Fork.TakesArguments());
        Assert.Equal(17, ComposerBuiltins.All.Count);
    }

    [Fact]
    public void FuzzyRanking()
    {
        Assert.NotNull(ComposerFuzzy.Score("", "anything"));
        Assert.Null(ComposerFuzzy.Score("xyz", "compact"));
        Assert.True(ComposerFuzzy.Score("co", "copy") > ComposerFuzzy.Score("co", "compact")); // shorter prefix matches first
        Assert.True(ComposerFuzzy.Score("com", "compact") > ComposerFuzzy.Score("com", "recommit")); // prefix before substring
        Assert.True(ComposerFuzzy.Score("log", "git:log") > ComposerFuzzy.Score("log", "blogger")); // word start before inside
        Assert.True(ComposerFuzzy.Score("rnm", "rename") > 0); // letters in order
        var names = ComposerBuiltins.All.Select(b => b.Name()).ToList();
        Assert.Equal(["copy", "compact"], ComposerFuzzy.Rank(names, "co", n => [n]).Take(2));
        Assert.Equal(names, ComposerFuzzy.Rank(names, "", n => [n])); // no query keeps the order
        Assert.Equal("tasks", ComposerFuzzy.Rank(names, "ta", n => [n])[0]);
    }

    [Fact]
    public void SlashMenuRowsBuiltInsThenCustom()
    {
        LocalCustomCommand[] custom =
        [
            new("review", "Review the diff", "[path]", LocalCommandSource.Project),
            new("notes", "Release notes", null, LocalCommandSource.User),
            new("fork", "shadowed", null, LocalCommandSource.Project),
        ];
        var all = ComposerSessionState.SlashItems("", ComposerBuiltins.All, custom);
        Assert.Equal(19, all.Count); // 17 built-ins and two custom commands; a custom `fork` is shadowed
        Assert.Equal("/notes", all[^1].Title); // user commands after project ones
        Assert.Equal("[path]", all[17].Hint);
        var filtered = ComposerSessionState.SlashItems("re", ComposerBuiltins.All, custom);
        Assert.Equal("/rename", filtered[0].Title);
        Assert.Contains(filtered, r => r.Title == "/review");
        var withoutSide = ComposerSessionState.SlashItems("bt", ComposerBuiltins.All.Where(b => b != ComposerBuiltin.Btw).ToList(), []);
        Assert.DoesNotContain(withoutSide, r => r.Title == "/btw"); // hidden when the daemon cannot answer side questions
    }

    [Fact]
    public void MenuMovesAndKeepsTheSelection()
    {
        static ComposerMenuItem Item(string id, bool enabled = true) =>
            new(id, "s", id, new ComposerMenuAction.Effort(LocalEffort.Low), "doc", IsEnabled: enabled);
        var menu = new ComposerMenu(ComposerMenuMode.Mention, [Item("a"), Item("b", enabled: false), Item("c")]);
        menu = menu.Moved(1);
        Assert.Equal("c", menu.SelectedItem?.Id); // skips disabled rows
        menu = menu.Moved(1);
        Assert.Equal("a", menu.SelectedItem?.Id); // wraps
        menu = menu.Moved(-1);
        Assert.Equal("c", menu.SelectedItem?.Id);
        menu = menu.WithItems([Item("x"), Item("c")]);
        Assert.Equal("c", menu.SelectedItem?.Id); // results arriving keep the highlighted row
        menu = menu.WithItems([Item("y")]);
        Assert.Equal(0, menu.Selection);
    }

    [Fact]
    public void MentionMenuRows()
    {
        static LocalSessionInfo Session(string id, string folder, string? sideOf = null) =>
            new() { Id = id, Title = "T " + id, Cwd = folder, State = LocalSessionState.Idle, Model = "m", SideOf = sideOf };
        var current = Session("me", "/a");
        var rows = ComposerSessionState.SessionItems("", [Session("x", "/b"), current, Session("y", "/a"), Session("z", "/a", "me")], current);
        Assert.Equal(["session:y", "session:x"], rows.Select(r => r.Id)); // this folder first; not itself, not side sessions
        var files = ComposerSessionState.FileItems([new LocalFileHit("src/", LocalFileHitKind.Dir), new LocalFileHit("src/a.rs", LocalFileHitKind.File)]);
        Assert.Equal(["src/", "a.rs"], files.Select(r => r.Title));
        Assert.Equal([null, "src/"], files.Select(r => r.Detail));
        LocalFileHit[] earlier =
        [
            new("src/parser.rs", LocalFileHitKind.File), new("src/lib/", LocalFileHitKind.Dir), new("README.md", LocalFileHitKind.File),
        ];
        Assert.Equal(["src/parser.rs"], ComposerSessionState.CarriedOver(earlier, "pars").Select(h => h.Path)); // never a row the new query does not match
        Assert.Equal(["src/parser.rs", "src/lib/"], ComposerSessionState.CarriedOver(earlier, "src/").Select(h => h.Path));
        Assert.Equal(["README.md"], ComposerSessionState.CarriedOver(earlier, "").Select(h => h.Path)); // only the top level
    }

    [Fact]
    public void PromptHistory()
    {
        var history = new ComposerHistory();
        string[] entries = ["first", "second"];
        Assert.Null(history.Next(entries)); // Down does nothing until browsing
        Assert.Equal("second", history.Previous(entries, "draft"));
        Assert.Equal("first", history.Previous(entries, "second"));
        Assert.Null(history.Previous(entries, "first")); // stops at the oldest
        Assert.Equal("second", history.Next(entries));
        Assert.Equal("draft", history.Next(entries)); // the draft comes back after the newest
        Assert.False(history.IsBrowsing);
        Assert.Null(history.Previous([], ""));
        Assert.Equal(["a", "b", "c"], ComposerHistory.Entries(["a", "b", "b"], ["b", "c"])); // messages not echoed yet come last; repeats collapse
    }

    [Fact]
    public void MarkdownExport()
    {
        LocalTranscriptItem[] items =
        [
            new(1, 0, ["main"], new LocalTranscriptKind.Message(LocalMessageSource.User, "Fix it"),
                new LocalMessageExtras([new LocalAttachment("/tmp/a b.png", "a b.png", null, LocalAttachmentKind.Image)], [])),
            new(2, 0, ["main"], new LocalTranscriptKind.Assistant("t", "Done.")),
            new(3, 0, ["main", "x#1"], new LocalTranscriptKind.Assistant("t", "subagent")),
        ];
        var markdown = ComposerTranscriptExport.Markdown("Session", items);
        Assert.StartsWith("# Session\n", markdown);
        Assert.Contains("Fix it", markdown);
        Assert.Contains("[a b.png](file:///tmp/a%20b.png)", markdown);
        Assert.Contains("Done.", markdown);
        Assert.DoesNotContain("subagent", markdown); // subagent chatter stays out
        Assert.Equal("file:///C:/Users/me/a%20b.png", ComposerTranscriptExport.FileUrl(@"C:\Users\me\a b.png"));
        Assert.Equal("New title.md", ComposerTranscriptExport.FileName("New title"));
        Assert.Equal("a-b-c.md", ComposerTranscriptExport.FileName("a/b:c"));
        Assert.Equal("Session.md", ComposerTranscriptExport.FileName(""));
    }
}

/// <summary>The menu's rows take the highlight only from a pointer that moves.</summary>
public class ComposerHoverGateTests
{
    [Fact]
    public void ARestingPointerNeverSelects()
    {
        var gate = new ComposerHoverGate();
        // The menu opens under the pointer: no selection.
        Assert.False(gate.PointerMoved(120, 300));
        // Typing narrows the list; another row now lies under the same point.
        Assert.False(gate.PointerMoved(120, 300));
        Assert.False(gate.PointerMoved(120, 300));
        // The user moves the mouse.
        Assert.True(gate.PointerMoved(121, 300));
        Assert.True(gate.PointerMoved(121, 330));
        Assert.False(gate.PointerMoved(121, 330));
    }
}

/// <summary>Mention chips in the text, and attachments.</summary>
public class ComposerTextTests
{
    [Fact]
    public void MentionChipsExportAndDeleteAsAUnit()
    {
        var text = ComposerText.Plain("see ")
            + ComposerText.Chip(LocalMention.File("src/parser.rs"), "parser.rs")
            + ComposerText.Plain("and ")
            + ComposerText.Chip(LocalMention.Session("ses_2", "Helper"), "Helper")
            + ComposerText.Chip(LocalMention.File("src/parser.rs"));

        var exported = text.Export();
        Assert.Equal("see @src/parser.rs and @Helper @src/parser.rs ", exported.Text);
        Assert.Equal([LocalMention.File("src/parser.rs"), LocalMention.Session("ses_2", "Helper")], exported.Mentions); // each mention once

        // A chip is one character: deleting it removes the whole mention.
        const int chipLocation = 4;
        Assert.NotNull(text.ChipAt(chipLocation));
        text = text.Replacing(new ComposerTextRange(chipLocation, 1), "");
        var after = text.Export();
        Assert.Equal("see  and @Helper @src/parser.rs ", after.Text);
        Assert.Equal(2, after.Mentions.Count);
        // Removing the last file chip drops the file mention.
        text = text.Replacing(new ComposerTextRange(text.Length - 2, 1), "");
        Assert.Equal([LocalMention.Session("ses_2", "Helper")], text.Export().Mentions);
        Assert.Equal("lib/", ComposerChip.DefaultDisplay(LocalMention.File("src/lib/")));
    }

    [Fact]
    public void ChipsAndCommandTokensFollowEdits()
    {
        var text = ComposerText.CommandToken("btw") + ComposerText.Plain("why");
        Assert.Equal("/btw why", text.String);
        Assert.Equal(["btw"], text.CommandNames);
        // Text typed right after the token stays plain.
        Assert.Equal(new ComposerTextRange(0, 4), text.Replacing(ComposerTextRange.Caret(4), "!").CommandRange(4));
        // Text inserted before it moves it.
        var moved = text.Replacing(ComposerTextRange.Caret(0), "  ");
        Assert.Equal(new ComposerTextRange(2, 4), moved.CommandRange(6));
        // An edit inside takes the token look away.
        Assert.Empty(text.Replacing(new ComposerTextRange(2, 1), "x").CommandNames);
        Assert.Empty(text.Replacing(new ComposerTextRange(3, 1), "").CommandNames);
        // A stray placeholder (pasted rich text) is dropped from what is sent.
        Assert.Equal("ab", ComposerText.Plain("a\uFFFCb").Export().Text);
        // A chip moves with the text before it.
        var chip = ComposerText.Plain("x ") + ComposerText.Chip(LocalMention.File("a.rs"));
        Assert.Equal(5, chip.Replacing(ComposerTextRange.Caret(0), "abc").Chips[0].Location);
        var longName = new ComposerChip(LocalMention.File(new string('a', 30) + new string('b', 30)));
        Assert.Equal(new string('a', 18) + "…" + new string('b', 18), longName.Label);
    }

    [Fact]
    public void AttachmentClassificationAndLimits()
    {
        Assert.Equal(new ComposerFileKind(LocalAttachmentKind.Image, "image/png"), ComposerFileKind.Classify("/a/shot.PNG"));
        Assert.Equal(LocalAttachmentKind.Image, ComposerFileKind.Classify("/a/photo.heic").Kind);
        Assert.Equal(new ComposerFileKind(LocalAttachmentKind.Pdf, "application/pdf"), ComposerFileKind.Classify("/a/spec.pdf"));
        Assert.Equal(LocalAttachmentKind.File, ComposerFileKind.Classify("/a/data.csv").Kind);
        Assert.Equal(LocalAttachmentKind.File, ComposerFileKind.Classify("/a/Makefile").Kind);
        Assert.Equal(LocalAttachmentKind.File, ComposerFileKind.Classify("/a/folder.png", isDirectory: true).Kind);
        Assert.Equal(LocalAttachmentKind.File, ComposerFileKind.Classify(@"C:\a\folder\").Kind);

        Assert.True(ComposerFileKind.ImageIsSendableAsIs("image/jpeg", 400_000, 1600));
        Assert.False(ComposerFileKind.ImageIsSendableAsIs("image/jpeg", 400_000, 4032)); // too many pixels
        Assert.False(ComposerFileKind.ImageIsSendableAsIs("image/heic", 400_000, 1000)); // the model does not read HEIC
        Assert.False(ComposerFileKind.ImageIsSendableAsIs("image/png", 8_000_000, 2000));

        Assert.Equal(2, ComposerAttachmentLimits.Accepted(8, 5));
        Assert.Equal(0, ComposerAttachmentLimits.Accepted(10, 1));
        Assert.Null(ComposerAttachmentLimits.SizeError("big.csv", LocalAttachmentKind.File, 50_000_000)); // plain files are not copied
        Assert.NotNull(ComposerAttachmentLimits.SizeError("big.pdf", LocalAttachmentKind.Pdf, 10 * 1024 * 1024 + 1));
        Assert.Null(ComposerAttachmentLimits.SizeError("ok.png", LocalAttachmentKind.Image, 10 * 1024 * 1024));
        Assert.Equal("big.pdf is 11.5 MB; images and PDFs can be at most 10 MB.", ComposerAttachmentLimits.SizeError("big.pdf", LocalAttachmentKind.Pdf, 11 * 1024 * 1024));
        Assert.Equal("A message can have at most 10 attachments.", ComposerAttachmentLimits.TooManyError);
        Assert.Equal("12 KB", ComposerByteCount.Format(12_000));
        Assert.Equal("999 bytes", ComposerByteCount.Format(999));
    }

    [Fact]
    public void LongPastesBecomeCards()
    {
        Assert.False(ComposerPaste.IsLongPaste(new string('y', ComposerPaste.LongPasteLimit)));
        Assert.True(ComposerPaste.IsLongPaste(new string('x', ComposerPaste.LongPasteLimit + 1)));
        // More lines than that becomes a pasted-text card, though it is short.
        var lines = string.Join("\n", Enumerable.Range(1, 30).Select(i => $"line {i}: let value = compute({i})"));
        Assert.True(lines.Length < ComposerPaste.LongPasteLimit);
        Assert.True(ComposerPaste.IsLongPaste(lines));
    }

    [Fact]
    public void PassThroughPreparerSniffsImageData()
    {
        Assert.Equal(("image/png", "png"), PassThroughImagePreparer.Sniff([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]));
        Assert.Equal(("image/jpeg", "jpg"), PassThroughImagePreparer.Sniff([0xFF, 0xD8, 0xFF, 0xE0]));
        Assert.Null(PassThroughImagePreparer.Sniff("not an image"u8));
        Assert.True(new PassThroughImagePreparer().PrepareDataAsync("not an image"u8.ToArray()).IsFaulted);
    }
}
