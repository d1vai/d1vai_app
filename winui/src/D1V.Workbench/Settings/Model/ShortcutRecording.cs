namespace D1V.Workbench.Settings;

public enum ShortcutKeyKind
{
    /// <summary>Only modifiers so far: <see cref="ShortcutKey.Text"/> previews them.</summary>
    Pending,
    /// <summary>A usable combination: <see cref="ShortcutKey.Text"/> is it.</summary>
    Accept,
    /// <summary>Not usable as a global shortcut; recording goes on.</summary>
    Invalid,
    /// <summary>Esc: keep what was there.</summary>
    Cancel,
    /// <summary>Backspace or Delete alone: no shortcut.</summary>
    Clear,
    /// <summary>Tab: the key moves the focus on, and recording ends.</summary>
    Leave,
}

public sealed record ShortcutKey(ShortcutKeyKind Kind, string Text = "");

/// <summary>What one key press means while the shortcut recorder listens.</summary>
public static class ShortcutRecording
{
    private const int Back = 0x08, Tab = 0x09, Escape = 0x1B, Delete = 0x2E;

    public static ShortcutKey Press(int virtualKey, bool control, bool alt, bool shift, bool win)
    {
        var modifiers = string.Join('+', new[] { control ? "Ctrl" : null, alt ? "Alt" : null, shift ? "Shift" : null, win ? "Win" : null }.OfType<string>());
        // Shift, Ctrl, Alt (both sides) and the Windows keys.
        if (virtualKey is 0x10 or 0x11 or 0x12 or 0x5B or 0x5C or >= 0xA0 and <= 0xA5) return new(ShortcutKeyKind.Pending, modifiers);
        var chord = control || alt || win;
        if (!chord)
        {
            if (virtualKey == Escape) return new(ShortcutKeyKind.Cancel);
            if (virtualKey is Back or Delete) return new(ShortcutKeyKind.Clear);
            if (virtualKey == Tab) return new(ShortcutKeyKind.Leave);
        }
        var key = KeyName(virtualKey);
        // Shift alone would steal typing: a global shortcut needs Ctrl, Alt or Win (as HotkeyGesture.Parse does).
        return key is null || !chord ? new(ShortcutKeyKind.Invalid) : new(ShortcutKeyKind.Accept, modifiers + "+" + key);
    }

    /// <summary>The name HotkeyGesture.Parse reads for a virtual key, or null.</summary>
    private static string? KeyName(int vk) => vk switch
    {
        >= 'A' and <= 'Z' or >= '0' and <= '9' => ((char)vk).ToString(),
        >= 0x70 and <= 0x87 => "F" + (vk - 0x6F),
        0x20 => "Space",
        0x0D => "Enter",
        Tab => "Tab",
        0x24 => "Home",
        0x23 => "End",
        0x2D => "Insert",
        0x21 => "PageUp",
        0x22 => "PageDown",
        0xBE => ".",
        0xBC => ",",
        0xBF => "/",
        0xBA => ";",
        0xDE => "'",
        0xDB => "[",
        0xDD => "]",
        0xC0 => "`",
        0xBD => "-",
        0xBB => "=",
        _ => null,
    };
}
