using System.Text.RegularExpressions;
using D1V.Core.Options;
using D1V.Core.Workbench;
using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>
/// The composer's state machine over a fake store: ComposerStateTests.swift (which drives the demo
/// daemon) and the logic of ComposerViewDrivingTests.swift, with the key presses the view reports.
/// </summary>
public sealed class ComposerStateTests : IDisposable
{
    private readonly FakeComposerHost _host = new();
    private readonly ComposerCenter _center = ComposerKeys.Center();
    private readonly string _folder = Path.Combine(Path.GetTempPath(), "composer-tests-" + Guid.NewGuid().ToString("N"));
    private readonly List<(string Text, string Name)> _exported = [];
    private readonly List<string> _copied = [];
    private readonly List<string> _newSessions = [];
    private Exception? _copyFailure;
    private Exception? _exportFailure;
    private bool _exportSaves = true;

    public ComposerStateTests()
    {
        Directory.CreateDirectory(_folder);
        ComposerOutbox.OverrideDirectory = Path.Combine(_folder, "outbox");
        _center.ExportHandler = (_, text, name) =>
        {
            _exported.Add((text, name));
            return _exportFailure is { } failure ? Task.FromException<bool>(failure) : Task.FromResult(_exportSaves);
        };
        _center.CopyHandler = (_, text) =>
        {
            if (_copyFailure is { } failure) throw failure;
            _copied.Add(text);
        };
        _center.NewSessionHandler = (_, folder) => _newSessions.Add(folder);
    }

    public void Dispose()
    {
        ComposerOutbox.OverrideDirectory = null;
        try { Directory.Delete(_folder, recursive: true); } catch (IOException) { }
    }

    private ComposerSessionState State(string sessionId = FakeComposerHost.Docs) => _center.State(sessionId, _host);

    private string WriteFile(string name, string contents)
    {
        var path = Path.Combine(_folder, name);
        File.WriteAllText(path, contents);
        return path;
    }

    private static IReadOnlyList<string> Titles(ComposerSessionState state, string? section = null) =>
        state.Menu?.Items.Where(r => section is null || r.Section == section).Select(r => r.Title).ToList() ?? [];

    // MARK: Built-in commands that the platform performs

    [Fact]
    public void CopyWithoutAHandlerSaysItIsNotAvailableAndCopiesNothing()
    {
        var state = ComposerKeys.Center().State(FakeComposerHost.Docs, _host);
        state.RunFromMenu("copy");
        Assert.Null(state.Notice);
        Assert.Equal("/copy is not available here.", state.Error);
    }

    [Fact]
    public void CopyFailureShowsTheErrorNotTheSuccessNotice()
    {
        _copyFailure = new InvalidOperationException("The clipboard is in use by another app. Try again.");
        var state = State();
        state.RunFromMenu("copy");
        Assert.Empty(_copied);
        Assert.Null(state.Notice);
        Assert.Equal("Could not copy the reply: The clipboard is in use by another app. Try again.", state.Error);
    }

    [Fact]
    public async Task ExportShowsNothingWhenTheSaveDialogIsCancelled()
    {
        _exportSaves = false;
        var state = State();
        state.RunFromMenu("export");
        await state.WhenIdleAsync();
        Assert.Single(_exported);
        Assert.Null(state.Notice);
        Assert.Null(state.Error);
    }

    [Fact]
    public async Task ExportReportsSavedOnlyAfterTheFileWasWritten()
    {
        var state = State();
        state.RunFromMenu("export");
        await state.WhenIdleAsync();
        Assert.Equal("Saved the conversation.", state.Notice?.Text);
        Assert.Null(state.Error);
    }

    [Fact]
    public async Task ExportFailureShowsTheError()
    {
        _exportFailure = new UnauthorizedAccessException("Access to the path is denied.");
        var state = State();
        state.RunFromMenu("export");
        await state.WhenIdleAsync();
        Assert.Null(state.Notice);
        Assert.Equal("Could not save the conversation: Access to the path is denied.", state.Error);
    }

    [Fact]
    public async Task ExportWithoutAHandlerSaysItIsNotAvailable()
    {
        var state = ComposerKeys.Center().State(FakeComposerHost.Docs, _host);
        state.RunFromMenu("export");
        await state.WhenIdleAsync();
        Assert.Null(state.Notice);
        Assert.Equal("/export is not available here.", state.Error);
    }

    [Fact]
    public void NewWithoutAHandlerSaysItIsNotAvailable()
    {
        var state = ComposerKeys.Center().State(FakeComposerHost.Docs, _host);
        state.RunFromMenu("new");
        Assert.Equal("/new is not available here.", state.Error);
    }

    // MARK: ComposerStateTests.swift

    [Fact]
    public void BtwOpensASideChat()
    {
        var state = State();
        state.SetPlainText("/btw why sqlite?");
        state.Submit();
        var side = Assert.Single(_host.All.Values, s => s.SideOf == FakeComposerHost.Docs);
        Assert.Equal("why sqlite?", side.Title);
        Assert.Equal(LocalPermissionPreset.ReadOnly, side.Preset);
        Assert.Equal(InspectorPane.SideChat, _center.PaneRequest?.Pane);
        Assert.Equal(side.Id, _center.SideSelection(FakeComposerHost.Docs));
        Assert.DoesNotContain(_host.Sessions, s => s.Id == side.Id); // side sessions are not listed
        Assert.True(state.IsEmpty); // the command left the field
        Assert.Empty(_center.OpeningSide);
    }

    [Fact]
    public void SendsAttachmentsAndMentions()
    {
        var csv = WriteFile("data.csv", "a,b\n1,2\n");
        var state = State();
        state.SetText(ComposerText.Plain("check ") + ComposerText.Chip(LocalMention.File("README.md")));
        state.AddFiles([csv]);
        Assert.Equal([LocalAttachmentKind.File], state.Attachments.Select(a => a.Kind));
        Assert.Equal(8, state.Attachments[0].Bytes);
        Assert.True(state.CanSend);
        state.Submit();
        var sent = _host.Sends[^1];
        Assert.Equal("check @README.md", sent.Text);
        Assert.Equal([LocalMention.File("README.md")], sent.Mentions);
        Assert.Equal("data.csv", sent.Attachments[0].Name);
        Assert.Equal(csv, sent.Attachments[0].Path);
        Assert.Equal(LocalDelivery.Queue, sent.Delivery); // nothing runs: queued
        Assert.True(state.IsEmpty && state.Attachments.IsEmpty); // the draft is cleared
        Assert.Equal("check @README.md", _center.Sent(FakeComposerHost.Docs)[^1]);
    }

    [Fact]
    public void AttachmentLimitIsEnforced()
    {
        var state = State();
        state.AddFiles(Enumerable.Range(0, 12).Select(i => $"/tmp/file{i}.txt").ToList());
        Assert.Equal(10, state.Attachments.Count);
        Assert.Equal(ComposerAttachmentLimits.TooManyError, state.Error);
        Assert.False(state.CanAddAttachments);
        state.RemoveAttachment(state.Attachments[0].Id);
        Assert.Equal(9, state.Attachments.Count);
    }

    [Fact]
    public async Task CustomCommandExpandsAndUnknownSlashTextIsSent()
    {
        var cwd = _host.Session(FakeComposerHost.Docs)!.Cwd;
        Assert.True(await _center.RefreshCommandsAsync(cwd, _host));
        Assert.Equal(2, _center.CustomCommands(cwd).Count);
        var state = State();
        state.SetPlainText("/review docs/");
        state.Submit();
        Assert.Contains(_host.UserMessages(FakeComposerHost.Docs), m => m.StartsWith("Review the uncommitted changes in docs/", StringComparison.Ordinal));
        state.SetPlainText("/nothing here");
        state.Submit();
        Assert.Contains("/nothing here", _host.UserMessages(FakeComposerHost.Docs));
    }

    // MARK: ComposerViewDrivingTests.swift, the logic

    [Fact]
    public void SlashMenuFiltersMovesClosesAndRunsBtw()
    {
        var state = State();
        state.Type("/");
        Assert.Equal(ComposerMenuMode.Slash, state.Menu?.Mode);
        var titles = Titles(state);
        Assert.Equal(19, titles.Count); // 17 built-ins and the two custom commands
        Assert.Equal(ComposerBuiltins.All.Select(b => "/" + b.Name()), titles.Take(17));
        Assert.Equal(["/review", "/release:notes"], titles.Skip(17));
        // Up from the first row wraps to the last.
        state.Press(ComposerKey.Up);
        Assert.Equal("/release:notes", state.Menu?.SelectedItem?.Title);
        state.Press(ComposerKey.Down);
        Assert.Equal(0, state.Menu?.Selection);

        state.Type("bt");
        Assert.Equal("/btw", state.Menu?.Items[0].Title);
        Assert.Equal(0, state.Menu?.Selection);
        var filtered = state.Menu!.Items.Count;
        state.Press(ComposerKey.Down);
        Assert.Equal(filtered > 1 ? 1 : 0, state.Menu?.Selection);
        state.Press(ComposerKey.Up);
        Assert.Equal(0, state.Menu?.Selection);

        state.Press(ComposerKey.Cancel);
        Assert.Null(state.Menu); // Esc closes the menu
        state.Type("w");
        Assert.Null(state.Menu); // typing more does not reopen it
        state.Backspace(4);
        Assert.Equal("", state.Text.String);
        state.Type("/bt");
        Assert.Equal("/btw", state.Menu?.SelectedItem?.Title); // retyping the trigger opens it again
        Assert.True(state.HandleKey(ComposerKey.Tab));
        Assert.Equal("/btw ", state.Text.String);
        Assert.Null(state.Menu);

        state.Type("why sqlite?");
        state.Press(ComposerKey.Submit);
        Assert.Equal("", state.Text.String); // the field is empty
        Assert.Contains($"side:{FakeComposerHost.Docs}:why sqlite?", _host.Calls);
        Assert.Equal(new WorkbenchPaneRequest(FakeComposerHost.Docs, InspectorPane.SideChat, 2), _center.PaneRequest);
        Assert.False(state.HandleKey(ComposerKey.Tab)); // without a menu, Tab moves the focus
    }

    [Fact]
    public void ModeModelAndEffortLists()
    {
        var state = State();
        state.RunFromMenu("mode");
        Assert.Equal("", state.Text.String);
        Assert.Equal(ComposerMenuMode.Mode, state.Menu?.Mode);
        Assert.Equal(ComposerOptions.PresetTitle(LocalPermissionPreset.AcceptEdits), state.Menu?.SelectedItem?.Title); // opens on the current mode
        state.Highlight(ComposerOptions.PresetTitle(LocalPermissionPreset.ReadOnly));
        state.Press(ComposerKey.Submit);
        Assert.Null(state.Menu);
        Assert.Equal(LocalPermissionPreset.ReadOnly, _host.Session(FakeComposerHost.Docs)?.Preset);

        state.RunFromMenu("model");
        Assert.Equal(ComposerMenuMode.Model, state.Menu?.Mode);
        Assert.Equal("d1v-coder", state.Menu?.SelectedItem?.Title);
        Assert.False(state.Menu!.Items.First(r => r.Title == "Claude Sonnet 4.5").IsEnabled); // a provider without a key is offered disabled
        state.Highlight("Qwen3 Coder");
        state.Press(ComposerKey.Submit);
        Assert.Equal("qwen/qwen3-coder", _host.Session(FakeComposerHost.Docs)?.Model);
        Assert.Equal("openrouter", _host.Session(FakeComposerHost.Docs)?.Provider);
        Assert.Null(_host.Session(FakeComposerHost.Docs)?.Effort); // Qwen3 Coder has no effort
        Assert.Equal("qwen/qwen3-coder", _host.Remembered[^1].Model);

        // A model without a reasoning effort has none to change.
        state.RunFromMenu("effort");
        Assert.Null(state.Menu);
        Assert.Equal("Qwen3 Coder has no reasoning effort to change.", state.Error);

        state.RunFromMenu("model");
        state.Highlight("GPT-5.1");
        state.Press(ComposerKey.Submit);
        Assert.Equal("openai/gpt-5.1", _host.Session(FakeComposerHost.Docs)?.Model);
        Assert.Equal(LocalEffort.Medium, _host.Session(FakeComposerHost.Docs)?.Effort); // a model with efforts starts at medium
        state.RunFromMenu("effort");
        Assert.Equal(ComposerMenuMode.Effort, state.Menu?.Mode);
        Assert.Equal(LocalEffort.Medium.Title(), state.Menu?.SelectedItem?.Title);
        state.Highlight(LocalEffort.High.Title());
        state.Press(ComposerKey.Submit);
        Assert.Equal(LocalEffort.High, _host.Session(FakeComposerHost.Docs)?.Effort);
        Assert.Equal("openai/gpt-5.1", _host.Session(FakeComposerHost.Docs)?.Model);

        // Bypass Permissions asks first until it was accepted once.
        state.RunFromMenu("mode");
        state.Highlight(ComposerOptions.PresetTitle(LocalPermissionPreset.FullAccess));
        state.Press(ComposerKey.Submit);
        Assert.True(state.ConfirmingBypass);
        Assert.Equal(LocalPermissionPreset.ReadOnly, _host.Session(FakeComposerHost.Docs)?.Preset);
        // Shift+Tab cycles the mode, skipping Bypass until it was accepted.
        state.Press(ComposerKey.Backtab);
        Assert.Equal(LocalPermissionPreset.Ask, _host.Session(FakeComposerHost.Docs)?.Preset);
    }

    [Fact]
    public void CommandsActOnTheSession()
    {
        var state = State();
        state.Type("/rename New title");
        Assert.Null(state.Menu); // the menu closes once arguments start
        state.Press(ComposerKey.Submit);
        Assert.Equal("", state.Text.String);
        Assert.Equal("New title", _host.Session(FakeComposerHost.Docs)?.Title);

        state.RunFromMenu("compact");
        Assert.Contains("compact:" + FakeComposerHost.Docs, _host.Calls);
        Assert.Equal("The conversation was compacted.", state.Notice?.Text);

        foreach (var (name, pane) in new[] { ("tasks", InspectorPane.Tasks), ("changes", InspectorPane.Changes), ("terminal", InspectorPane.Terminal) })
        {
            var before = _center.PaneRequest?.Nonce ?? 0;
            state.RunFromMenu(name);
            Assert.Equal(pane, _center.PaneRequest?.Pane);
            Assert.Equal(FakeComposerHost.Docs, _center.PaneRequest?.SessionId);
            Assert.True(_center.PaneRequest?.Nonce > before);
        }

        state.RunFromMenu("copy");
        Assert.Equal([_host.LastAssistantText(FakeComposerHost.Docs)!], _copied);
        Assert.Equal("Copied the last reply.", state.Notice?.Text);

        _host.Items[FakeComposerHost.Docs] =
        [
            new(1, 0, ["main"], new D1V.Core.Transcript.LocalTranscriptKind.Message(LocalMessageSource.User, "Fix the broken links in the docs")),
        ];
        state.RunFromMenu("export");
        var export = Assert.Single(_exported);
        Assert.Equal("New title.md", export.Name);
        Assert.StartsWith("# New title\n", export.Text);
        Assert.Contains("Fix the broken links in the docs", export.Text);

        state.Type("/subtask write the changelog");
        state.Press(ComposerKey.Submit);
        var subtask = Assert.Single(_host.Sessions, s => s.ReportTo == FakeComposerHost.Docs);
        Assert.Contains(_host.Sends, s => s.SessionId == subtask.Id && s.Text == "write the changelog");
        Assert.Equal(subtask.Id, state.Notice?.SessionId);

        state.RunFromMenu("new");
        Assert.Equal([FakeComposerHost.DocsFolder], _newSessions); // /new opens the New Session page on the folder

        state.RunFromMenu("fork");
        Assert.Contains("fork:" + FakeComposerHost.Docs, _host.Calls);

        // A command that needs text puts itself back.
        state.SetPlainText("/btw");
        state.Submit();
        Assert.Equal("/btw ", state.Text.String);
        Assert.Equal("/btw needs <question>", state.Error);
        state.Clear();

        // A running session: /interrupt stops its turn, /archive archives it.
        var running = State(FakeComposerHost.Release);
        Assert.Equal(LocalSessionState.Running, _host.Session(FakeComposerHost.Release)?.State);
        running.RunFromMenu("interrupt");
        Assert.Equal(LocalSessionState.Idle, _host.Session(FakeComposerHost.Release)?.State);
        running.RunFromMenu("archive");
        Assert.Contains("archive:" + FakeComposerHost.Release, _host.Calls);
    }

    [Fact]
    public void CustomCommandsExpandAndUnknownCommandsAreSentAsText()
    {
        var state = State();
        state.Type("/rev");
        Assert.Equal("/review", state.Menu?.Items[0].Title);
        Assert.Equal("[path]", state.Menu?.Items[0].Hint);
        state.Press(ComposerKey.Tab);
        Assert.Equal("/review ", state.Text.String); // a command with arguments waits for them
        Assert.Equal(["review"], state.Text.CommandNames);
        state.Type("src/");
        state.Press(ComposerKey.Submit);
        Assert.Equal("", state.Text.String);
        var expanded = FakeComposerHost.Expanded("src/");
        Assert.Equal(expanded, _host.Sends[^1].Text);
        // The transcript shows what was typed.
        Assert.Equal("/review src/", _center.TypedCommand(expanded, FakeComposerHost.Docs));
        // Up recalls the typed form too.
        state.Press(ComposerKey.Up);
        Assert.Equal("/review src/", state.Text.String);
        state.SetPlainText("");

        // A custom command without arguments runs from the menu.
        state.Type("/release");
        Assert.Equal("/release:notes", state.Menu?.SelectedItem?.Title);
        state.Press(ComposerKey.Submit);
        Assert.StartsWith("Draft release notes", _host.Sends[^1].Text);

        state.Type("/foo bar");
        Assert.Null(state.Menu); // nothing matches
        state.Press(ComposerKey.Submit);
        Assert.Equal("/foo bar", _host.Sends[^1].Text); // sent as text
    }

    [Fact]
    public void MentionMenuChipsAndSend()
    {
        var state = State();
        var sessions = "Sessions";
        var files = "Files";

        state.Type("hello @");
        Assert.Equal(ComposerMenuMode.Mention, state.Menu?.Mode);
        Assert.False(state.Menu?.IsSearching);
        var sections = state.Menu!.Items.Select(r => r.Section).ToList();
        Assert.Equal(sessions, sections[0]); // sessions first
        Assert.Equal(sections.LastIndexOf(sessions) + 1, sections.IndexOf(files)); // then files
        Assert.DoesNotContain("Fix docs links", Titles(state, sessions)); // not the session itself
        Assert.Equal("Checkout flow", Titles(state, sessions)[0]); // this folder's first
        Assert.Equal(["docs/", "src/", "tests/", "README.md", "package.json"], Titles(state, files));
        Assert.Equal(new LocalFilesSearchParams(FakeComposerHost.DocsFolder, "", 50), _host.Searches[^1]);

        state.Type("par");
        Assert.Equal(["parser.ts"], Titles(state, files));
        Assert.Empty(Titles(state, sessions));

        state.Backspace(3);
        Assert.Contains("src/", Titles(state, files));
        state.Highlight("src/");
        state.Press(ComposerKey.Tab);
        Assert.Equal("hello @src/", state.Text.String);
        Assert.Equal(ComposerMenuMode.Mention, state.Menu?.Mode); // accepting a folder keeps the menu open inside it
        Assert.Equal(["lib/", "routes/"], Titles(state, files));
        Assert.Empty(Titles(state, sessions)); // sessions do not match a folder
        state.Highlight("lib/");
        state.Press(ComposerKey.Submit);
        Assert.Equal(["components/", "payments/"], Titles(state, files));
        state.Highlight("payments/");
        state.Press(ComposerKey.Tab);
        Assert.Equal(["intent.ts", "parser.ts"], Titles(state, files));
        state.Highlight("parser.ts");
        state.Press(ComposerKey.Submit);
        Assert.Null(state.Menu);
        Assert.Equal("hello @src/lib/payments/parser.ts ", state.Exported.Text);
        Assert.Equal(1, state.Text.String.Count(c => c == ComposerChip.Placeholder)); // one chip character
        Assert.Equal("parser.ts", state.Text.Chips[0].Chip.Display);

        // Backspace right after the chip takes the whole mention.
        state.Backspace();
        Assert.Equal("hello @src/lib/payments/parser.ts", state.Exported.Text); // the space after the chip
        state.Backspace();
        Assert.Equal("hello ", state.Text.String);
        Assert.Empty(state.Exported.Mentions);

        state.Type("@parser");
        Assert.Equal("parser.ts", Titles(state, files)[0]);
        state.Highlight("parser.ts");
        state.Press(ComposerKey.Submit);
        state.Type("check it");
        state.Press(ComposerKey.Submit);
        Assert.Equal("hello @src/lib/payments/parser.ts check it", _host.Sends[^1].Text);
        Assert.Equal([LocalMention.File("src/lib/payments/parser.ts")], _host.Sends[^1].Mentions);
        Assert.Equal("", state.Text.String);

        // A session mention.
        state.Type("ask @");
        var session = state.Menu!.Items.First(r => r.Section == sessions);
        var action = Assert.IsType<ComposerMenuAction.Session>(session.Action);
        state.Highlight(session.Title);
        state.Press(ComposerKey.Submit);
        Assert.Null(state.Menu);
        state.Press(ComposerKey.Submit);
        Assert.Equal($"ask @{action.Title}", _host.Sends[^1].Text);
        Assert.Equal([LocalMention.Session(action.SessionId, action.Title)], _host.Sends[^1].Mentions);
    }

    [Fact]
    public void SearchFailureOfAnOlderDaemonHidesFileSearch()
    {
        var older = new OlderDaemonHost(_host);
        _center.NoteConnection(older.Connection);
        var state = _center.State(FakeComposerHost.Docs, older);
        state.Type("@");
        Assert.Contains(LocalMethod.FilesSearch, _center.Unsupported);
        Assert.False(state.Menu?.IsSearching); // the session rows stay
        state.Press(ComposerKey.Cancel);
        state.Backspace();
        state.Type("/btw why");
        state.Press(ComposerKey.Submit);
        Assert.Equal("The local agent on this PC is too old for /btw. Update D1V to use it.", state.Error);
        Assert.Contains(LocalMethod.SessionsSide, _center.Unsupported);
        state.Clear();
        state.Type("/");
        Assert.DoesNotContain("/btw", Titles(state)); // hidden once the daemon cannot answer side questions
        Assert.Contains("/fork", Titles(state));
    }

    [Fact]
    public void PasteDropAndLimits()
    {
        var state = State();
        // An image.
        state.AddImageData([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
        var image = Assert.Single(state.Attachments);
        Assert.Equal(LocalAttachmentKind.Image, image.Kind);
        Assert.True(image.IsReady);
        Assert.Equal(ComposerOutbox.OverrideDirectory, Path.GetDirectoryName(image.Path));
        Assert.True(File.Exists(image.Path));
        Assert.Equal("", state.Text.String); // nothing pasted into the text

        // A file.
        var csv = WriteFile("data.csv", "a,b\n1,2\n");
        Assert.True(state.AcceptFiles([csv]));
        Assert.Equal(LocalAttachmentKind.File, state.Attachments[^1].Kind);
        Assert.Equal(csv, state.Attachments[^1].Path);

        // Long text becomes a file.
        var longText = new string('x', ComposerPaste.LongPasteLimit + 1);
        Assert.True(ComposerPaste.IsLongPaste(longText));
        state.AcceptLongText(longText);
        var pasted = state.Attachments[^1];
        Assert.Equal("Pasted Text.txt", pasted.Name);
        Assert.Equal(ComposerPaste.LongPasteLimit + 1, File.ReadAllText(pasted.Path).Length);
        Assert.Equal(longText, pasted.PastedText);
        // Its text is edited on its card; the file sent changes with it.
        state.UpdatePastedText(pasted.Id, "edited text");
        Assert.Equal("edited text", state.Attachments[^1].PastedText);
        Assert.Equal("edited text", File.ReadAllText(pasted.Path));
        Assert.Equal(11, state.Attachments[^1].Bytes);
        state.RemoveAttachment(pasted.Id);
        Assert.Equal(2, state.Attachments.Count);

        // A file dropped from another app.
        var notes = WriteFile("notes.md", "# Notes");
        state.AcceptFiles([notes], isDrop: true);
        Assert.Equal(notes, state.Attachments[^1].Path);
        Assert.Equal("text/markdown", state.Attachments[^1].Mime);

        // Limits: ten attachments, then an error.
        var extra = Enumerable.Range(0, 8).Select(i => WriteFile($"file{i}.txt", i.ToString())).ToList();
        state.AcceptFiles(extra);
        Assert.Equal(10, state.Attachments.Count);
        Assert.Equal(ComposerAttachmentLimits.TooManyError, state.Error); // the eleventh is refused
        Assert.False(state.CanAddAttachments);
        state.AddImageData([1]);
        Assert.Equal(10, state.Attachments.Count);
        foreach (var attachment in state.Attachments.Skip(5).ToList()) state.RemoveAttachment(attachment.Id);
        Assert.Null(state.Error);

        // An 11 MB PDF.
        var pdf = Path.Combine(_folder, "big.pdf");
        using (var stream = File.Create(pdf)) stream.SetLength(11 * 1024 * 1024);
        state.AcceptFiles([pdf]);
        Assert.Contains("big.pdf", state.Error);
        Assert.Contains("10 MB", state.Error);
        Assert.True(state.Attachments[^1].IsFailed); // the PDF is marked failed
        Assert.False(state.CanSend); // a failed attachment blocks Send
        state.Type("text");
        state.Submit();
        Assert.Empty(_host.Sends);
        foreach (var attachment in state.Attachments.ToList()) state.RemoveAttachment(attachment.Id);
        state.SetPlainText("");

        // An image that cannot be read.
        state.AddImageData("not an image"u8.ToArray());
        Assert.True(state.Attachments[^1].IsFailed);
        Assert.Equal("Pasted Image could not be read as an image.", state.Error);
        state.Clear();
        Assert.Null(state.Error);

        // Attachments without text.
        state.AcceptFiles([csv]);
        Assert.Equal("", state.Text.String);
        Assert.True(state.CanSend);
        state.Press(ComposerKey.Submit);
        Assert.Equal(csv, _host.Sends[^1].Attachments[0].Path);
        Assert.Equal("", _host.Sends[^1].Text);
    }

    [Fact]
    public void ShortPasteStaysTextAndLongPasteBecomesACard()
    {
        var state = State();
        // A short paste is refused, so the view inserts it into the field.
        Assert.False(state.AcceptLongText("hello"));
        Assert.False(state.AcceptLongText(new string('y', ComposerPaste.LongPasteLimit)));
        Assert.Empty(state.Attachments);
        Assert.Null(state.Error);

        // Over the character limit, or over the line limit: a card.
        Assert.True(state.AcceptLongText(new string('x', ComposerPaste.LongPasteLimit + 1)));
        Assert.True(state.AcceptLongText(string.Join("\n", Enumerable.Repeat("l", ComposerPaste.LongPasteLineLimit + 1))));
        Assert.Equal(2, state.Attachments.Count);
        Assert.All(state.Attachments, a => Assert.Equal("Pasted Text.txt", a.Name));
    }

    [Fact]
    public void ShortPasteStillInsertsAtTheAttachmentLimit()
    {
        var state = State();
        var files = Enumerable.Range(0, LocalAttachment.MaxCount).Select(i => WriteFile($"f{i}.txt", "x")).ToList();
        state.AcceptFiles(files);
        Assert.False(state.CanAddAttachments);
        Assert.Null(state.Error);

        // Not a card: no "too many attachments" error, the caller types it.
        Assert.False(state.AcceptLongText("short"));
        Assert.Null(state.Error);
        Assert.Equal(LocalAttachment.MaxCount, state.Attachments.Count);
    }

    [Fact]
    public async Task SendWaitsForAnImageStillBeingEncoded()
    {
        SynchronizationContext.SetSynchronizationContext(null);
        var preparer = new ManualPreparer();
        _center.ImagePreparer = preparer;
        var state = State();
        state.AddImageData([1, 2, 3]);
        Assert.True(state.HasPendingEncodes);
        state.Type("with a picture");
        state.Press(ComposerKey.Submit);
        Assert.True(state.IsSending);
        Assert.False(state.CanSend); // Send is disabled while it waits
        Assert.Empty(_host.Sends);
        preparer.Finish(new ComposerPreparedFile("/outbox/x.jpg", "image/jpeg", 300_000));
        await state.WhenIdleAsync().WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal("with a picture", _host.Sends[^1].Text);
        Assert.Equal([LocalAttachmentKind.Image], _host.Sends[^1].Attachments.Select(a => a.Kind));
        Assert.Equal("image/jpeg", _host.Sends[^1].Attachments[0].Mime);
        Assert.False(state.IsSending);
    }

    [Fact]
    public void ARefusedMessageComesBack()
    {
        var state = State();
        _host.SendError = LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.Conflict, "the session is archived"));
        state.SetText(ComposerText.Plain("see ") + ComposerText.Chip(LocalMention.File("a.rs")));
        state.Press(ComposerKey.Submit);
        Assert.Equal("see @a.rs ", state.Exported.Text); // the draft is given back
        Assert.Equal("the session is archived", state.Error);
        Assert.False(state.IsSending);
    }

    [Fact]
    public void DeliverySteersWhileATurnRuns()
    {
        var state = State(FakeComposerHost.Release);
        state.Type("also check the footer");
        state.Press(ComposerKey.Submit);
        Assert.Equal(LocalDelivery.Steer, _host.Sends[^1].Delivery);
        state.Type("then deploy");
        state.Press(ComposerKey.ForceSubmit);
        Assert.Equal(LocalDelivery.Queue, _host.Sends[^1].Delivery); // Ctrl+Return queues
        Assert.Equal(LocalDelivery.Steer, state.Delivery);
    }

    [Fact]
    public void PromptHistoryAndDraftsPerSession()
    {
        var state = State();
        state.Type("first message");
        state.Press(ComposerKey.Submit);
        state.Type("second message");
        state.Press(ComposerKey.Submit);
        Assert.Equal("", state.Text.String);
        state.Press(ComposerKey.Up);
        Assert.Equal("second message", state.Text.String);
        state.Press(ComposerKey.Up);
        Assert.Equal("first message", state.Text.String);
        state.Press(ComposerKey.Down);
        Assert.Equal("second message", state.Text.String);
        state.Press(ComposerKey.Down);
        Assert.Equal("", state.Text.String); // back to the (empty) draft
        Assert.False(state.HandleKey(ComposerKey.Down)); // not browsing: the caret moves
        Assert.False(state.HandleKey(ComposerKey.Up, atBoundary: false)); // not on the first line

        state.Type("draft text");
        var csv = WriteFile("draft.csv", "a");
        state.AcceptFiles([csv]);
        var other = State(FakeComposerHost.Emails);
        Assert.Equal("", other.Text.String);
        other.TypeText("other draft");
        Assert.Same(state, State());
        Assert.Equal("draft text", State().Text.String); // the draft survives switching
        Assert.Equal([csv], State().Attachments.Select(a => a.Path)); // and so do its attachments
        Assert.Equal("other draft", State(FakeComposerHost.Emails).Exported.Text);
        // A second store starts afresh.
        Assert.NotSame(state, _center.State(FakeComposerHost.Docs, new FakeComposerHost()));
    }

    [Fact]
    public void CommandTokensGoAsAWhole()
    {
        var state = State();
        var edits = new List<ComposerTextEdit>();
        state.TextEdited += (_, edit) => edits.Add(edit);
        state.Type("/bt");
        state.Press(ComposerKey.Tab);
        Assert.Equal("/btw ", state.Text.String);
        Assert.Equal(["btw"], state.Text.CommandNames);
        Assert.Equal(new ComposerTextRange(0, 3), edits[^1].Range); // the view replaces the trigger
        state.Type("why");
        Assert.Equal(["btw"], state.Text.CommandNames); // text after it stays plain
        state.Backspace(4);
        Assert.Equal("/btw", state.Text.String);
        state.Backspace();
        Assert.Equal("", state.Text.String); // the token goes as a whole
        // Typed, not accepted: plain.
        state.Type("/foo bar");
        state.Press(ComposerKey.Cancel);
        Assert.Empty(state.Text.CommandNames);
        state.Backspace(5);
        Assert.Equal("/fo", state.Text.String); // plain text goes a character at a time
        state.Backspace(3);
        Assert.Equal("", state.Text.String);
        Assert.False(state.DeleteBackward());
        // A surrogate pair goes as one character.
        state.Type("a😀");
        state.Backspace();
        Assert.Equal("a", state.Text.String);
    }

    [Fact]
    public void InputMethodCompositionIsNotAQuery()
    {
        var state = State();
        state.Type("@pa");
        Assert.Equal(ComposerMenuMode.Mention, state.Menu?.Mode);
        var searches = _host.Searches.Count;
        state.TypeText("wen'jian", isComposing: true);
        Assert.Equal(searches, _host.Searches.Count); // the half-typed syllables are not searched
        Assert.Equal(ComposerMenuMode.Mention, state.Menu?.Mode);
        state.ViewReplaced(new ComposerTextRange(3, 8), "文件");
        Assert.Equal("pa文件", _host.Searches[^1].Query);
    }

    [Fact]
    public void RestoreCancelledPutsTheMessageBeforeTheDraft()
    {
        var state = State();
        var csv = WriteFile("restored.csv", "a");
        state.RestoreCancelled(new LocalInboxEntry { Id = "", Text = "first try", Attachments = [new LocalAttachment(csv, "restored.csv"), new LocalAttachment("/gone.txt", "gone.txt")] });
        Assert.Equal("first try", state.Text.String);
        Assert.Equal([csv], state.Attachments.Select(a => a.Path)); // files that are gone are left out
        state.SetPlainText("my draft");
        state.RestoreCancelled(new LocalInboxEntry { Id = "", Text = "second" });
        Assert.Equal("second\n\nmy draft", state.Text.String);
        Assert.Equal(ComposerTextRange.Caret(6), state.Selection);
        // A custom command comes back as typed.
        _center.RememberTyped("/review src/", FakeComposerHost.Expanded("src/"), FakeComposerHost.Docs);
        state.Clear();
        state.RestoreCancelled(new LocalInboxEntry { Id = "", Text = FakeComposerHost.Expanded("src/") });
        Assert.Equal("/review src/", state.Text.String);
    }

    // MARK: The New Session page

    [Fact]
    public async Task NewSessionComposerOptionsMentionsAndAttachments()
    {
        var draft = new FakeDraftHost();
        var state = _center.DraftState(_host, draft);
        Assert.True(state.IsDraft);
        Assert.Same(state, _center.DraftState(_host, draft));

        // `/` lists the session's options and the folder's custom commands, nothing else.
        state.Type("/");
        Assert.Equal(["/plan", "/model", "/effort", "/mode", "/review", "/release:notes"], Titles(state));
        state.Press(ComposerKey.Cancel);
        state.Backspace();

        // /model, /effort and /mode change the page's options.
        state.RunFromMenu("model");
        Assert.Equal(ComposerMenuMode.Model, state.Menu?.Mode);
        state.Highlight("GPT-5.1");
        state.Press(ComposerKey.Submit);
        Assert.Null(state.Menu);
        Assert.Equal("openai/gpt-5.1", draft.ComposerChoice?.Model);
        Assert.Equal("openrouter", draft.ComposerChoice?.Provider);
        state.RunFromMenu("effort");
        Assert.Equal(ComposerMenuMode.Effort, state.Menu?.Mode);
        state.Highlight(LocalEffort.High.Title());
        state.Press(ComposerKey.Submit);
        Assert.Equal(LocalEffort.High, draft.ComposerChoice?.Effort);
        state.Type("/mode");
        state.Highlight("/mode");
        state.Press(ComposerKey.Submit);
        Assert.Equal(ComposerMenuMode.Mode, state.Menu?.Mode);
        state.Highlight(ComposerOptions.PresetTitle(LocalPermissionPreset.ReadOnly));
        state.Press(ComposerKey.Submit);
        Assert.Equal(LocalPermissionPreset.ReadOnly, draft.ComposerPreset);
        // Shift+Tab cycles it, as on the page before.
        state.Press(ComposerKey.Backtab);
        Assert.Equal(LocalPermissionPreset.ReadOnly.Next(bypassAllowed: false), draft.ComposerPreset);
        Assert.Equal("", state.Text.String);

        // `@` lists sessions, then the folder's files.
        state.Type("Fix @");
        Assert.Equal(ComposerMenuMode.Mention, state.Menu?.Mode);
        var sections = state.Menu!.Items.Select(r => r.Section).ToList();
        Assert.Equal("Sessions", sections[0]);
        Assert.Equal("Files", sections[^1]);
        Assert.Equal(FakeComposerHost.Shop, _host.Searches[^1].Cwd);
        state.Type("par");
        Assert.Equal("parser.ts", state.Menu?.Items[0].Title);
        state.Press(ComposerKey.Submit);
        Assert.Equal([LocalMention.File("src/lib/payments/parser.ts")], state.Exported.Mentions);
        state.Type("please");
        Assert.Equal("Fix @src/lib/payments/parser.ts please", state.Exported.Text);

        // Attachments, and a folder dropped on the field picks the folder.
        var csv = WriteFile("data.csv", "a,b\n1,2\n");
        var changes = draft.Changes;
        state.AcceptFiles([csv]);
        Assert.True(draft.Changes > changes);
        state.AcceptFiles([_folder], isDrop: true);
        Assert.Equal([_folder], draft.DroppedFolders);
        Assert.Single(state.Attachments);

        // Return asks the page to start the session.
        state.Press(ComposerKey.Submit);
        Assert.Equal(1, draft.Submits);
        Assert.Empty(_host.Sends);
        var message = await state.OutgoingMessageAsync(FakeComposerHost.Shop);
        Assert.Equal("Fix @src/lib/payments/parser.ts please", message.Text);
        Assert.Null(message.Typed);
        Assert.Equal([LocalMention.File("src/lib/payments/parser.ts")], message.Mentions);
        Assert.Equal(csv, message.Attachments[0].Path);
        state.DraftStarted(message, "ses_new");
        Assert.True(state.IsEmpty);
        Assert.True(state.Attachments.IsEmpty);
        Assert.Equal(["Fix @src/lib/payments/parser.ts please"], _center.Sent(ComposerCenter.NewSessionDraftId));
    }

    [Fact]
    public async Task NewSessionStartsWithACustomCommandAndAttachmentsOnly()
    {
        var draft = new FakeDraftHost();
        var state = _center.DraftState(_host, draft);
        // An attachment alone is a message.
        state.AddImageData([0xFF, 0xD8, 0xFF, 0xE0, 0]);
        state.Press(ComposerKey.Submit);
        Assert.Equal(1, draft.Submits);
        var imageOnly = await state.OutgoingMessageAsync(FakeComposerHost.Shop);
        Assert.Equal("", imageOnly.Text);
        Assert.Equal([LocalAttachmentKind.Image], imageOnly.Attachments.Select(a => a.Kind));
        state.DraftStarted(imageOnly, "ses_a");

        // A custom command is expanded; the session's transcript shows what was typed.
        state.Type("/rev");
        Assert.Equal("/review", state.Menu?.Items[0].Title);
        state.Press(ComposerKey.Tab);
        Assert.Equal("/review ", state.Text.String); // the command waits for Send
        state.Type("src/");
        state.Press(ComposerKey.Submit);
        Assert.Equal(2, draft.Submits);
        var message = await state.OutgoingMessageAsync(FakeComposerHost.Shop);
        Assert.Equal(FakeComposerHost.Expanded("src/"), message.Text);
        Assert.Equal("/review src/", message.Typed);
        state.DraftStarted(message, "ses_b");
        Assert.Equal("/review src/", _center.TypedCommand(FakeComposerHost.Expanded("src/"), "ses_b"));
        // Other built-ins are not offered and go as text.
        state.Type("/fo");
        Assert.DoesNotContain("/fork", Titles(state));
        state.Press(ComposerKey.Cancel);
        state.Type("rk");
        state.Press(ComposerKey.Submit);
        Assert.Equal(3, draft.Submits);
        Assert.DoesNotContain("fork:" + FakeComposerHost.Docs, _host.Calls);
    }

    [Fact]
    public void AdoptDraftTakesTheTextAndFiles()
    {
        var draft = _center.DraftState(_host, new FakeDraftHost());
        var csv = WriteFile("first.csv", "a");
        draft.SetText(ComposerText.Plain("hi ") + ComposerText.Chip(LocalMention.File("a.rs")));
        draft.AcceptFiles([csv]);
        var state = State(FakeComposerHost.Emails);
        state.AdoptDraft(draft);
        Assert.Equal("hi @a.rs ", state.Exported.Text);
        Assert.Equal([csv], state.Attachments.Select(a => a.Path));
        Assert.True(draft.IsEmpty && draft.Attachments.IsEmpty);
    }

    /// <summary>A preparer that finishes when the test says so.</summary>
    private sealed class ManualPreparer : IComposerImagePreparer
    {
        private readonly TaskCompletionSource<ComposerPreparedFile> _done = new();
        public Task<ComposerPreparedFile> PrepareFileAsync(string path, string? mime, long bytes, CancellationToken cancellationToken = default) => _done.Task;
        public Task<ComposerPreparedFile> PrepareDataAsync(byte[] data, CancellationToken cancellationToken = default) => _done.Task;
        public void Finish(ComposerPreparedFile file) => _done.SetResult(file);
    }

    /// <summary>A daemon from before files.search and sessions.side.</summary>
    private sealed class OlderDaemonHost(FakeComposerHost inner) : IComposerHost
    {
        private static Exception NotFound(string method) => LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.MethodNotFound, method));

        public LocalConnectionState Connection => inner.Connection;
        public IReadOnlyList<LocalSessionInfo> Sessions => inner.Sessions;
        public bool BypassAccepted => inner.BypassAccepted;
        public LocalSessionInfo? Session(string sessionId) => inner.Session(sessionId);
        public IReadOnlyList<string> UserMessages(string sessionId) => inner.UserMessages(sessionId);
        public string? LastAssistantText(string sessionId) => inner.LastAssistantText(sessionId);
        public IReadOnlyList<D1V.Core.Transcript.LocalTranscriptItem> TranscriptItems(string sessionId) => inner.TranscriptItems(sessionId);
        public bool RunningTurn(string sessionId) => inner.RunningTurn(sessionId);
        public LocalModelsListResult? ModelCatalog(string cwd) => inner.ModelCatalog(cwd);
        public Task SendMessageAsync(LocalSessionsSendParams message, CancellationToken cancellationToken = default) => inner.SendMessageAsync(message, cancellationToken);
        public Task<LocalFilesSearchResult> SearchFilesAsync(string cwd, string query, int limit = 50, CancellationToken cancellationToken = default) =>
            Task.FromException<LocalFilesSearchResult>(NotFound(LocalMethod.FilesSearch));
        public Task<ValueList<LocalCustomCommand>> ListCommandsAsync(string cwd, CancellationToken cancellationToken = default) =>
            Task.FromException<ValueList<LocalCustomCommand>>(NotFound(LocalMethod.CommandsList));
        public Task<string> ExpandCommandAsync(string cwd, string name, string arguments, CancellationToken cancellationToken = default) =>
            inner.ExpandCommandAsync(cwd, name, arguments, cancellationToken);
        public Task<LocalSessionInfo> ForkSessionAsync(string sessionId, CancellationToken cancellationToken = default) => inner.ForkSessionAsync(sessionId, cancellationToken);
        public Task<LocalSessionInfo> AskSideAsync(string sessionId, string question, CancellationToken cancellationToken = default) =>
            Task.FromException<LocalSessionInfo>(NotFound(LocalMethod.SessionsSide));
        public Task<LocalSessionInfo> StartSubtaskAsync(LocalSessionInfo parent, string prompt, CancellationToken cancellationToken = default) =>
            inner.StartSubtaskAsync(parent, prompt, cancellationToken);
        public Task SetPlanningAsync(string sessionId, bool plan) => inner.SetPlanningAsync(sessionId, plan);
        public Task CompactSessionAsync(string sessionId, CancellationToken cancellationToken = default) => inner.CompactSessionAsync(sessionId, cancellationToken);
        public void Rename(string sessionId, string title) => inner.Rename(sessionId, title);
        public void Interrupt(string sessionId) => inner.Interrupt(sessionId);
        public void Archive(string sessionId) => inner.Archive(sessionId);
        public void SetModel(string sessionId, LocalModelChoice choice) => inner.SetModel(sessionId, choice);
        public void SetPreset(string sessionId, LocalPermissionPreset preset) => inner.SetPreset(sessionId, preset);
        public void RememberModelChoice(LocalModelChoice choice) => inner.RememberModelChoice(choice);
    }
}

/// <summary>
/// The app's wiring of <see cref="ComposerCenter"/>'s platform handlers, read from the source (the WinUI app
/// project cannot be loaded by these tests). Fails when a handler that <c>/copy</c>, <c>/export</c> or <c>/new</c>
/// calls is never assigned, or when the wiring is never run.
/// </summary>
public sealed class ComposerWiringSourceTests
{
    private static readonly string[] Handlers = ["CopyHandler", "ExportHandler", "NewSessionHandler"];

    [Fact]
    public void EveryComposerHandlerIsAssignedByTheAppWiring()
    {
        var wiring = ReadSource("src/D1V.App/Hosting/ComposerCommandWiring.cs");
        foreach (var handler in Handlers)
            Assert.True(Regex.IsMatch(wiring, $@"\bcenter\.{handler}\s*="), $"{handler} is never assigned by ComposerCommandWiring.Attach");
    }

    [Fact]
    public void TheWiringRunsOnTheAppsSharedCenter()
    {
        var host = ReadSource("src/D1V.App/Hosting/WorkbenchHost.cs");
        Assert.Contains("ComposerCommandWiring.Attach(D1V.Core.Composer.ComposerCenter.Shared);", host);
        // The center the composers use by default is the shared one.
        var center = ReadSource("src/D1V.Core/Composer/ComposerCenter.cs");
        Assert.Contains("public static ComposerCenter Shared { get; } = new();", center);
    }

    /// <summary>Reads a file of winui/ by walking up from the test binaries to the folder that holds src/D1V.App.</summary>
    private static string ReadSource(string relative)
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            var path = Path.Combine(dir.FullName, relative);
            if (File.Exists(path)) return File.ReadAllText(path).ReplaceLineEndings("\n");
        }
        throw new FileNotFoundException("winui source not found above " + AppContext.BaseDirectory + ": " + relative);
    }
}
