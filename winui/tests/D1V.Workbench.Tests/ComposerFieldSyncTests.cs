using System.ComponentModel;
using D1V.Core.Composer;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Workbench.Composer;
using static D1V.Workbench.Tests.ConversationFixture;

namespace D1V.Workbench.Tests;

/// <summary>
/// The session composer's text box against Core's draft, driven with the events WinUI's TextBox raises
/// in the order it raises them (SelectionChanged before TextChanged; TextComposition* around an IME).
/// <see cref="FakeBox"/> is wired as ConversationComposerView is: the model's Text/Selection
/// notifications go through <see cref="ComposerFieldSync.ModelChanged"/> and whatever it returns is
/// written into the box. The defects these cover: Backspace and Ctrl+A, Backspace undid themselves
/// (a stale model written back), and Pinyin never committed (the box written during a composition).
/// </summary>
public sealed class ComposerFieldSyncTests
{
    /// <summary>A text box: its text, its selection, and the writes the composer made into it.</summary>
    private sealed class FakeBox
    {
        private readonly ComposerFieldSync _sync;
        private bool _applying;

        public FakeBox(ComposerSessionState state)
        {
            State = state;
            _sync = new ComposerFieldSync(state);
            state.PropertyChanged += OnStateChanged;
            Show(_sync.ModelChanged(Text, Start, Length, force: true));
            Writes = 0;
        }

        public ComposerSessionState State { get; }
        public ComposerFieldSync Sync => _sync;
        public string Text { get; private set; } = "";
        public int Start { get; private set; }
        public int Length { get; private set; }
        /// <summary>Times the composer set the box's text (what cancels an IME composition).</summary>
        public int Writes { get; private set; }

        private void OnStateChanged(object? sender, PropertyChangedEventArgs e)
        {
            if (e.PropertyName is nameof(ComposerSessionState.Text) or nameof(ComposerSessionState.Selection) && !_applying)
                Show(_sync.ModelChanged(Text, Start, Length));
        }

        private void Show(ComposerFieldSync.FieldContent? content)
        {
            if (content is not { } c) return;
            _applying = true;
            try
            {
                if (Text != c.Text) { Text = c.Text; Writes++; }
                Start = c.SelectionStart;
                Length = c.SelectionLength;
            }
            finally { _applying = false; }
        }

        /// <summary>The user's edit as WinUI reports it: the box changes, SelectionChanged, then TextChanged.</summary>
        public void Edit(string text, int caret, int length = 0)
        {
            var textChanged = text != Text;
            Text = text;
            if (Start != caret || Length != length)
            {
                Start = caret;
                Length = length;
                _sync.ViewSelectionChanged(Text, Start, Length);
            }
            // Something the composer wrote in between wins (that was the bug): report what the box holds.
            if (textChanged) Show(_sync.ViewTextChanged(Text, Start, Length));
        }

        public void Type(string chars)
        {
            foreach (var c in chars)
            {
                var text = Text[..Start] + c + Text[(Start + Length)..];
                Edit(text, Start + 1);
            }
        }

        public void Backspace()
        {
            if (Length > 0) Edit(Text[..Start] + Text[(Start + Length)..], Start);
            else if (Start > 0) Edit(Text[..(Start - 1)] + Text[Start..], Start - 1);
        }

        public void SelectAll() => Edit(Text, 0, Text.Length);

        public void CompositionStarted() => _sync.CompositionStarted();
        public void CompositionEnded() => Show(_sync.CompositionEnded(Text, Start, Length));
    }

    private static async Task WithBox(Func<FakeBox, ConversationFixture, Task> body) => await OnUi(async ui =>
    {
        using var fixture = await StartAsync(ui);
        var state = fixture.Center.State(DemoLocalDaemon.DocsSession, fixture.Store);
        state.SetPlainText("");
        await body(new FakeBox(state), fixture);
    });

    [Fact]
    public Task BackspaceDeletesAndTypingContinues() => WithBox((box, _) =>
    {
        box.Type("abcd");
        box.Backspace();
        Assert.Equal("abc", box.Text);
        Assert.Equal("abc", box.State.Text.String);
        box.Type("e");
        Assert.Equal("abce", box.Text);
        Assert.Equal("abce", box.State.Text.String);
        Assert.Equal(ComposerTextRange.Caret(4), box.State.Selection);
        Assert.Equal(0, box.Writes);
        return Task.CompletedTask;
    });

    [Fact]
    public Task SelectAllThenBackspaceClears() => WithBox((box, _) =>
    {
        box.Type("abce");
        box.SelectAll();
        Assert.Equal(new ComposerTextRange(0, 4), box.State.Selection);
        box.Backspace();
        Assert.Equal("", box.Text);
        Assert.True(box.State.IsEmpty);
        Assert.Equal(0, box.Writes);
        return Task.CompletedTask;
    });

    [Fact]
    public Task EditingInTheMiddleKeepsTheCaret() => WithBox((box, _) =>
    {
        box.Type("held");
        box.Edit(box.Text, 2);   // caret between "he" and "ld"
        box.Backspace();         // "hld"
        box.Type("ae");          // "haeld"
        Assert.Equal("haeld", box.Text);
        Assert.Equal("haeld", box.State.Text.String);
        Assert.Equal(ComposerTextRange.Caret(3), box.State.Selection);
        Assert.Equal(0, box.Writes);
        return Task.CompletedTask;
    });

    [Fact]
    public Task PinyinCommitsWithoutTheBoxBeingWritten() => WithBox((box, _) =>
    {
        box.Type("ab");
        box.CompositionStarted();
        // Microsoft Pinyin shows the syllables in the box while composing, then replaces them.
        foreach (var marked in new[] { "n", "ni", "ni'h", "ni'ha", "ni'hao" }) box.Edit("ab" + marked, 2 + marked.Length);
        Assert.True(box.Sync.IsComposing);
        Assert.Null(box.State.Menu);
        box.Edit("ab你好", 4);
        box.CompositionEnded();
        Assert.False(box.Sync.IsComposing);
        Assert.Equal("ab你好", box.Text);
        Assert.Equal("ab你好", box.State.Text.String);
        Assert.Equal(ComposerTextRange.Caret(4), box.State.Selection);
        Assert.Equal(0, box.Writes);
        // And typing goes on after the committed text.
        box.Type("!");
        Assert.Equal("ab你好!", box.State.Text.String);
        return Task.CompletedTask;
    });

    [Fact]
    public Task CompositionEndedBeforeTheLastTextChangeIsTakenToo() => WithBox((box, _) =>
    {
        box.CompositionStarted();
        box.Edit("ni'hao", 6);
        box.CompositionEnded();  // ended first, the committed text follows
        box.Edit("你好", 2);
        Assert.Equal("你好", box.State.Text.String);
        Assert.Equal(0, box.Writes);
        return Task.CompletedTask;
    });

    [Fact]
    public Task AModelChangeWaitsForTheCompositionToEnd() => WithBox((box, _) =>
    {
        box.CompositionStarted();
        box.Edit("ni", 2);
        // Something writes the model meanwhile (a returned draft): the box is not touched while composing.
        Assert.Null(box.Sync.ModelChanged(box.Text, box.Start, box.Length));
        Assert.Equal(0, box.Writes);
        return Task.CompletedTask;
    });

    [Fact]
    public Task ARecalledOrClearedDraftIsShown() => WithBox((box, _) =>
    {
        box.Type("hello");
        box.State.SetPlainText("recalled message");
        Assert.Equal("recalled message", box.Text);
        Assert.Equal(16, box.Start);
        box.State.SetPlainText("");
        Assert.Equal("", box.Text);
        return Task.CompletedTask;
    });

    [Fact]
    public Task BackspaceIntoAChipTakesItWhole() => WithBox((box, _) =>
    {
        box.State.SetText(ComposerText.Plain("see ") + ComposerText.Chip(LocalMention.File("src/a.ts")));
        Assert.Equal("see @src/a.ts ", box.Text);
        box.Edit(box.Text, box.Text.Length - 1); // caret right after the token
        box.Backspace();
        Assert.Equal("see  ", box.Text);
        Assert.Empty(box.State.Text.Chips);
        return Task.CompletedTask;
    });

    // MARK: Slash commands

    private static void SelectRow(ComposerSessionState state, string title)
    {
        var menu = Assert.IsType<ComposerMenu>(state.Menu);
        var index = menu.Items.ToList().FindIndex(i => i.Title == title);
        Assert.True(index >= 0, title + " is not in the menu");
        while (state.Menu!.Selection != index)
            ComposerKeyRouter.Handle(state, state.Menu.Selection < index ? ComposerViewKey.Down : ComposerViewKey.Up, false, false, false, false);
    }

    private static bool Archived(ConversationFixture f) =>
        f.Daemon.ReceivedParams<LocalSessionRef>(LocalMethod.SessionsArchive).Any();

    [Fact]
    public Task TabOnArchiveOnlyCompletesTheCommand() => WithBox(async (box, f) =>
    {
        box.Type("/re");
        Assert.NotNull(box.State.Menu);
        SelectRow(box.State, "/archive");
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(box.State, ComposerViewKey.Tab, false, false, false, false));
        Assert.Equal("/archive ", box.Text);
        Assert.Equal("/archive ", box.State.Text.String);
        Assert.Null(box.State.Menu);
        await Task.Delay(100);
        Assert.False(Archived(f));
        Assert.Contains(f.Store.Sessions, s => s.Id == DemoLocalDaemon.DocsSession);
    });

    [Fact]
    public Task EnterOrAClickOnArchiveOnlyCompletesTheCommand() => WithBox(async (box, f) =>
    {
        box.Type("/arch");
        SelectRow(box.State, "/archive");
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(box.State, ComposerViewKey.Enter, false, false, false, false));
        Assert.Equal("/archive ", box.State.Text.String);

        box.State.SetPlainText("");
        box.Type("/arch");
        var row = box.State.Menu!.Items.First(i => i.Title == "/archive");
        ComposerSlashCommands.Accept(box.State, row); // a click on the row
        Assert.Equal("/archive ", box.State.Text.String);
        await Task.Delay(100);
        Assert.False(Archived(f));
    });

    [Fact]
    public Task SendingArchiveAsksFirstAndRunsOnlyWhenConfirmed() => WithBox(async (box, f) =>
    {
        box.Type("/archive");
        box.State.DismissMenu();
        Assert.Equal(ComposerKeyOutcome.ConfirmSend, ComposerKeyRouter.Handle(box.State, ComposerViewKey.Enter, false, false, false, false));
        Assert.Equal(ComposerKeyOutcome.ConfirmSend, ComposerKeyRouter.Handle(box.State, ComposerViewKey.Enter, false, true, false, false));
        Assert.Equal(ComposerKeyOutcome.ConfirmSend, ComposerKeyRouter.Send(box.State)); // the Send button
        Assert.Equal("/archive", box.State.Text.String); // Cancel leaves the draft alone
        await Task.Delay(100);
        Assert.False(Archived(f));

        ComposerKeyRouter.SendConfirmed(box.State);
        await Eventually(() => Archived(f), "the confirmed /archive did not archive");
        Assert.True(box.State.IsEmpty);
    });

    [Fact]
    public Task OtherCommandsCompleteAndPickersStillOpenTheirList() => WithBox(async (box, f) =>
    {
        box.Type("/exp");
        SelectRow(box.State, "/export");
        ComposerKeyRouter.Handle(box.State, ComposerViewKey.Tab, false, false, false, false);
        Assert.Equal("/export ", box.State.Text.String);
        Assert.Null(ComposerSlashCommands.PendingConfirmation(box.State)); // runs on send without asking

        box.State.SetPlainText("");
        box.Type("/eff");
        SelectRow(box.State, "/effort");
        ComposerKeyRouter.Handle(box.State, ComposerViewKey.Tab, false, false, false, false);
        Assert.Equal(ComposerMenuMode.Effort, box.State.Menu?.Mode);
        await Task.CompletedTask;
    });

    [Fact]
    public Task MentionsAreStillAcceptedWithTab() => WithBox(async (box, _) =>
    {
        box.Type("@");
        await Eventually(() => box.State.Menu is { Items.Count: > 0 }, "no mention rows");
        var first = box.State.Menu!.SelectedItem!;
        Assert.Null(ComposerSlashCommands.CompletionName(first));
        ComposerKeyRouter.Handle(box.State, ComposerViewKey.Tab, false, false, false, false);
        Assert.NotEqual("@", box.State.Text.String);
    });
}
