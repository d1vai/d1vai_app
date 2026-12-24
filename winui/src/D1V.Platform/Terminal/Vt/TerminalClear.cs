using System.Text.RegularExpressions;

namespace D1V.Platform.Terminal.Vt;

/// <summary>
/// Clearing the emulator's own screen. These run on the screen only: nothing is written to the shell,
/// so a running program never receives input from them.
/// </summary>
public static class TerminalClear
{
    /// <summary>
    /// Erases the screen and the scrollback, and moves the cursor's line to the top (keeping its column), so
    /// the prompt or the program's current line stays in view. Does nothing on the alternate screen, whose
    /// program draws it. Returns false when it did nothing.
    /// </summary>
    public static bool EraseScreen(TerminalScreen screen)
    {
        lock (screen.SyncRoot)
        {
            if (screen.IsAlternateScreen) return false;
            var parser = new VtParser(screen);
            // SU pushes the lines above the cursor into the scrollback; CUP moves the cursor's line to the top
            // (keeping its column); ED 0 erases below it; ED 3 drops the scrollback.
            if (screen.CursorY > 0) parser.Feed($"\u001b[{screen.CursorY}S");
            parser.Feed($"\u001b[1;{screen.CursorX + 1}H\u001b[J\u001b[3J");
            return true;
        }
    }

    /// <summary>
    /// What makes a shell clear its own screen and scrollback when it is at an idle prompt: Ctrl+L for PowerShell
    /// and bash (their line editors clear the screen), <c>cls</c> for cmd. Null for a shell this does not know.
    /// Sent only at an idle prompt: input typed into a running program would reach the program.
    /// </summary>
    public static string? ShellClearInput(string? executable)
    {
        var name = Path.GetFileNameWithoutExtension(executable ?? "").ToLowerInvariant();
        return name switch
        {
            "powershell" or "pwsh" or "bash" or "sh" => "\f",
            "cmd" => "cls\r",
            _ => null,
        };
    }

    /// <summary>The line a shell shows when it waits for a command (the prompt), for the shells this knows; null otherwise.</summary>
    public static Regex? PromptPattern(string? executable)
    {
        var name = Path.GetFileNameWithoutExtension(executable ?? "").ToLowerInvariant();
        return name switch
        {
            "powershell" or "pwsh" => new Regex(@"^PS [^>]*>\s*$"),
            "cmd" => new Regex(@"^[A-Za-z]:\\[^>]*>\s*$"),
            "bash" or "sh" => new Regex(@"\$\s*$"),
            _ => null,
        };
    }

    /// <summary>
    /// True when the cursor is past the prompt on its row, so the user has typed text there (or the shell is
    /// echoing some). Sending a clear then would run that text together with the clear command.
    /// </summary>
    public static bool HasTypedText(TerminalScreen screen, Regex prompt)
    {
        lock (screen.SyncRoot)
        {
            var row = screen.GetScreenLine(screen.CursorY).ToText();
            var beforeCursor = row[..Math.Min(screen.CursorX, row.Length)].TrimEnd();
            return !prompt.IsMatch(beforeCursor);
        }
    }

    /// <summary>
    /// The input that clears the shell now, or null when none may be sent: the shell is not known or a program
    /// runs under it. Ctrl+L (PowerShell, bash) only redraws: it never runs what is on the line, so any prompt
    /// (oh-my-posh, starship) will do. cmd's <c>cls</c> is typed as a command, so it also needs the cursor right
    /// after a prompt we recognise and no keys just sent.
    /// </summary>
    public static string? ClearInputWhenIdle(TerminalScreen screen, string? executable, bool programRunning, bool recentlyTyped)
    {
        var input = ShellClearInput(executable);
        if (input is null || programRunning) return null;
        if (input == "\f") return input;
        if (PromptPattern(executable) is not { } prompt || recentlyTyped) return null;
        return HasTypedText(screen, prompt) ? null : input;
    }

    /// <summary>Drops the scrollback only (ED 3), for use after the shell has cleared its own screen.</summary>
    public static void DropScrollback(TerminalScreen screen)
    {
        lock (screen.SyncRoot) new VtParser(screen).Feed("\u001b[3J");
    }
}
