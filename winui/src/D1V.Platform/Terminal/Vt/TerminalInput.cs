using System.Text;

namespace D1V.Platform.Terminal.Vt;

/// <summary>Keys the terminal encodes itself; printable text arrives as text (from the IME/text box).</summary>
public enum TerminalKey
{
    None, Up, Down, Left, Right, Home, End, PageUp, PageDown, Insert, Delete, Backspace, Tab, Enter, Escape,
    F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
}

[Flags]
public enum TerminalModifiers { None = 0, Shift = 1, Alt = 2, Control = 4 }

/// <summary>Turns keys, text, paste and mouse wheel into the bytes a VT program expects (xterm conventions).</summary>
public static class TerminalInput
{
    /// <summary>The sequence for a special key, or null when the key is not one the terminal encodes.</summary>
    public static string? EncodeKey(TerminalKey key, TerminalModifiers modifiers, bool applicationCursorKeys)
    {
        // xterm modifier parameter: 1 + shift(1) + alt(2) + ctrl(4).
        var m = 1 + ((modifiers & TerminalModifiers.Shift) != 0 ? 1 : 0) + ((modifiers & TerminalModifiers.Alt) != 0 ? 2 : 0)
                  + ((modifiers & TerminalModifiers.Control) != 0 ? 4 : 0);
        string Cursor(char c) => m > 1 ? $"\x1b[1;{m}{c}" : applicationCursorKeys ? $"\x1bO{c}" : $"\x1b[{c}";
        string Tilde(int n) => m > 1 ? $"\x1b[{n};{m}~" : $"\x1b[{n}~";
        string Ss3(char c) => m > 1 ? $"\x1b[1;{m}{c}" : $"\x1bO{c}";
        var alt = (modifiers & TerminalModifiers.Alt) != 0;
        var ctrl = (modifiers & TerminalModifiers.Control) != 0;
        return key switch
        {
            TerminalKey.Up => Cursor('A'),
            TerminalKey.Down => Cursor('B'),
            TerminalKey.Right => Cursor('C'),
            TerminalKey.Left => Cursor('D'),
            TerminalKey.Home => Cursor('H'),
            TerminalKey.End => Cursor('F'),
            TerminalKey.Insert => Tilde(2),
            TerminalKey.Delete => Tilde(3),
            TerminalKey.PageUp => Tilde(5),
            TerminalKey.PageDown => Tilde(6),
            TerminalKey.F1 => Ss3('P'),
            TerminalKey.F2 => Ss3('Q'),
            TerminalKey.F3 => Ss3('R'),
            TerminalKey.F4 => Ss3('S'),
            TerminalKey.F5 => Tilde(15),
            TerminalKey.F6 => Tilde(17),
            TerminalKey.F7 => Tilde(18),
            TerminalKey.F8 => Tilde(19),
            TerminalKey.F9 => Tilde(20),
            TerminalKey.F10 => Tilde(21),
            TerminalKey.F11 => Tilde(23),
            TerminalKey.F12 => Tilde(24),
            // Backspace sends DEL; Ctrl+Backspace sends BS (deletes a word in PSReadLine/readline).
            TerminalKey.Backspace => (alt ? "\x1b" : "") + (ctrl ? "\x08" : "\x7f"),
            TerminalKey.Tab => (modifiers & TerminalModifiers.Shift) != 0 ? "\x1b[Z" : "\t",
            TerminalKey.Enter => (alt ? "\x1b" : "") + "\r",
            TerminalKey.Escape => "\x1b",
            _ => null,
        };
    }

    /// <summary>
    /// Ctrl (and Alt) with a character key: Ctrl+A..Z → 0x01..0x1A, Ctrl+[ \ ] ^ _ and Ctrl+Space,
    /// Alt prefixes ESC. Null when the combination has no control encoding (let the text path handle it).
    /// </summary>
    public static string? EncodeControlChar(char ch, TerminalModifiers modifiers)
    {
        var ctrl = (modifiers & TerminalModifiers.Control) != 0;
        var alt = (modifiers & TerminalModifiers.Alt) != 0;
        string? body = null;
        if (ctrl)
        {
            var upper = char.ToUpperInvariant(ch);
            if (upper is >= 'A' and <= 'Z') body = ((char)(upper - 'A' + 1)).ToString();
            else body = ch switch
            {
                ' ' or '2' or '@' => "\0",
                '[' or '3' => "\x1b",
                '\\' or '4' => "\x1c",
                ']' or '5' => "\x1d",
                '^' or '6' => "\x1e",
                '_' or '-' or '7' => "\x1f",
                '/' => "\x1f",
                '8' or '?' => "\x7f",
                _ => null,
            };
        }
        else if (alt) body = ch.ToString();
        if (body is null) return null;
        return alt ? "\x1b" + body : body;
    }

    /// <summary>
    /// Pasted text: line breaks as CR, wrapped in bracketed-paste markers when the program asked for
    /// them. Control characters other than tab and line breaks are dropped (ESC, C1 controls, DEL):
    /// copied text must not be able to send key sequences, end the bracket early or drive the shell.
    /// </summary>
    public static string EncodePaste(string text, bool bracketed)
    {
        var builder = new System.Text.StringBuilder(text.Length + 12);
        if (bracketed) builder.Append("\x1b[200~");
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (c == '\r')
            {
                builder.Append('\r');
                if (i + 1 < text.Length && text[i + 1] == '\n') i++;
            }
            else if (c == '\n') builder.Append('\r');
            else if (c == '\t' || !IsControl(c)) builder.Append(c);
        }
        if (bracketed) builder.Append("\x1b[201~");
        return builder.ToString();
    }

    /// <summary>C0 controls, DEL and C1 controls.</summary>
    private static bool IsControl(char c) => c < 0x20 || c is >= '\x7f' and <= '\x9f';

    /// <summary>
    /// True when a paste should be confirmed first: it has more than one line and the program did
    /// not ask for bracketed paste, so each line break would run what came before it.
    /// </summary>
    public static bool PasteNeedsConfirmation(string text, bool bracketed)
    {
        if (bracketed) return false;
        var trimmed = text.TrimEnd('\r', '\n');
        return trimmed.Contains('\n') || trimmed.Contains('\r');
    }

    /// <summary>
    /// A wheel step. Returns the bytes to send, or null when the viewport should scroll instead
    /// (no mouse tracking and not the alternate screen).
    /// </summary>
    public static string? EncodeWheel(TerminalScreen screen, bool up, int column, int row, int lines = 3)
    {
        if (screen.MouseTracking != MouseTrackingMode.None)
        {
            var button = up ? 64 : 65;
            if (screen.SgrMouse) return $"\x1b[<{button};{column + 1};{row + 1}M";
            if (column > 222 || row > 222) return null;
            return $"\x1b[M{(char)(32 + button)}{(char)(33 + column)}{(char)(33 + row)}";
        }
        if (screen.IsAlternateScreen && screen.AlternateScroll)
        {
            var arrow = EncodeKey(up ? TerminalKey.Up : TerminalKey.Down, TerminalModifiers.None, screen.ApplicationCursorKeys)!;
            var sb = new StringBuilder();
            for (var i = 0; i < lines; i++) sb.Append(arrow);
            return sb.ToString();
        }
        return null;
    }

    /// <summary>Focus in/out report (DEC 1004).</summary>
    public static string? EncodeFocus(TerminalScreen screen, bool focused) => screen.FocusReporting ? (focused ? "\x1b[I" : "\x1b[O") : null;
}
