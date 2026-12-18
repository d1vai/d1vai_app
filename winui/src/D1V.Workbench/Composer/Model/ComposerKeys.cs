using D1V.Core.Composer;

namespace D1V.Workbench.Composer;

/// <summary>The keys the conversation composer looks at, independent of the UI framework's key enum.</summary>
public enum ComposerViewKey { Enter, Up, Down, Tab, Escape, Period, Other }

/// <summary>What the view does after <see cref="ComposerKeyRouter.Handle"/>.</summary>
public enum ComposerKeyOutcome
{
    /// <summary>Not ours: the text box handles it (typing, Shift+Enter newline, IME, caret moves, Tab focus).</summary>
    NotHandled,
    /// <summary>Taken (sent, queued, menu moved, history recalled, turn stopped): mark the key handled.</summary>
    Handled,
}

/// <summary>
/// The composer's key rules on Windows (WorkbenchComposer.swift, with Ctrl for ⌘):
/// Enter sends, or steers while a turn runs; Ctrl+Enter queues until the turn ends; Shift+Enter is
/// a new line; Ctrl+. stops the turn; Up/Down move in an open menu, else recall earlier messages
/// when the caret is on the first/last line; Tab accepts a menu row; Shift+Tab cycles the
/// permission mode; Esc closes the menu. While an input method composes, every key belongs to it:
/// Enter commits the composition and never sends.
/// </summary>
public static class ComposerKeyRouter
{
    public static ComposerKeyOutcome Handle(ComposerSessionState state, ComposerViewKey key, bool shift, bool control, bool alt, bool imeComposing,
        bool caretOnFirstLine = true, bool caretOnLastLine = true)
    {
        if (imeComposing) return ComposerKeyOutcome.NotHandled;
        switch (key)
        {
            case ComposerViewKey.Period when control && !shift && !alt:
                if (!state.IsTurnRunning) return ComposerKeyOutcome.NotHandled;
                state.Host.Interrupt(state.SessionId);
                return ComposerKeyOutcome.Handled;
            case ComposerViewKey.Enter:
                if (alt || shift) return ComposerKeyOutcome.NotHandled;
                return Taken(state.HandleKey(control ? ComposerKey.ForceSubmit : ComposerKey.Submit));
            case ComposerViewKey.Up when !control && !alt && !shift:
                return Taken(state.HandleKey(ComposerKey.Up, caretOnFirstLine));
            case ComposerViewKey.Down when !control && !alt && !shift:
                return Taken(state.HandleKey(ComposerKey.Down, caretOnLastLine));
            case ComposerViewKey.Tab when !control && !alt:
                return Taken(state.HandleKey(shift ? ComposerKey.Backtab : ComposerKey.Tab));
            case ComposerViewKey.Escape:
                return state.Menu is null ? ComposerKeyOutcome.NotHandled : Taken(state.HandleKey(ComposerKey.Cancel));
            default:
                return ComposerKeyOutcome.NotHandled;
        }
    }

    private static ComposerKeyOutcome Taken(bool handled) => handled ? ComposerKeyOutcome.Handled : ComposerKeyOutcome.NotHandled;

    /// <summary>The trailing button: Stop while a turn runs and the field is empty, Send otherwise (shown only with something to send while running).</summary>
    public static (bool ShowsStop, bool ShowsSend) TrailingButtons(bool isTurnRunning, bool hasContent) =>
        isTurnRunning ? (true, hasContent) : (false, true);

    /// <summary>The field's placeholder: steering while a turn runs.</summary>
    public static string Placeholder(bool isTurnRunning) =>
        Conversation.ConversationStrings.Get(isTurnRunning ? "PlaceholderRunning" : "PlaceholderIdle");
}
