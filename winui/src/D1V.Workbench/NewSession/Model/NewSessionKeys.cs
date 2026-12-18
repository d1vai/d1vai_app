namespace D1V.Workbench.NewSession;

/// <summary>What a key in the New Session page's "First message" box does.</summary>
public enum NewSessionKeyAction
{
    /// <summary>The text box handles it (a new line, or a key an input method is composing with).</summary>
    TextBox,
    /// <summary>Starts the session.</summary>
    Start,
}

/// <summary>
/// The keys of the first message, as on the Mac (NewSessionPage.swift's ComposerTextView): Return
/// starts the session, Shift+Return (or Alt+Return) adds a line, Ctrl+Return starts it too, and
/// while an input method composes (Chinese, Japanese) Return stays with it to commit the text.
/// </summary>
public static class NewSessionKeys
{
    public static NewSessionKeyAction Enter(bool shift, bool control, bool alt, bool composing)
    {
        if (composing) return NewSessionKeyAction.TextBox;
        if (control) return NewSessionKeyAction.Start;
        return shift || alt ? NewSessionKeyAction.TextBox : NewSessionKeyAction.Start;
    }
}
