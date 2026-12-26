using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Workbench.Composer;

/// <summary>
/// The Segoe Fluent glyphs of the composer's menus and option chips, by the SF Symbol names Core's
/// rows carry. Segoe Fluent Icons has no raised hand, the Mac's mark for Ask: that one is drawn
/// from <see cref="Hand"/>.
/// </summary>
public static class ComposerIcons
{
    /// <summary>A raised hand, 16 x 16.</summary>
    public const string Hand =
        "F1 M4,8 L12.8,8 L12.8,10.5 C12.8,13.2 11,15 8.6,15 C7,15 5.8,14.4 4.9,13.2 L2,9.6 C1.4,8.8 2.6,7.8 3.4,8.5 L4,9.1 Z " +
        "M4,8.5 L4,3.95 A0.95,0.95 0 0 1 5.9,3.95 L5.9,8.5 Z " +
        "M6.3,8.5 L6.3,1.95 A0.95,0.95 0 0 1 8.2,1.95 L8.2,8.5 Z " +
        "M8.6,8.5 L8.6,2.45 A0.95,0.95 0 0 1 10.5,2.45 L10.5,8.5 Z " +
        "M10.9,8.5 L10.9,4.45 A0.95,0.95 0 0 1 12.8,4.45 L12.8,8.5 Z";

    /// <summary>Not a glyph: the app's own drawn fork, the one the conversation's Fork action uses.</summary>
    public const string ForkSymbol = "fork";

    public const string Model = "\uE950"; // Component
    public const string Effort = "\uEC4A"; // SpeedHigh
    public const string Plan = "\uF0E3"; // ClipboardList

    /// <summary>The permission mode's glyph; null for Ask, drawn from <see cref="Hand"/>.</summary>
    public static string? Preset(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => "\uE7B3", // RedEye
        LocalPermissionPreset.Ask => null,
        LocalPermissionPreset.AcceptEdits => "\uE70F", // Edit
        LocalPermissionPreset.FullAccess => "\uE730", // ReportHacked: a shield with an exclamation mark
        _ => "\uE897", // Help
    };

    /// <summary>The glyph of a menu row; null for the raised hand.</summary>
    public static string? Menu(string symbol) => symbol switch
    {
        "hand.raised" => null,
        "folder" => "\uE8B7",
        "doc" or "doc.text" => "\uE8A5",
        "bubble.left.and.bubble.right" => "\uE8F2", // ChatBubbles: a session
        "bubble.left.and.text.bubble.right" => "\uE8BD", // Message: a side question
        "arrow.triangle.branch" => ForkSymbol,
        "arrow.branch" => "\uF003", // Relationship
        "arrow.turn.down.right" => "\uE71B", // Link: a linked session
        "plus.bubble" => "\uE932", // the sidebar's New Session
        "rectangle.compress.vertical" or "arrow.down.right.and.arrow.up.left" => "\uE73F", // BackToWindow
        "list.bullet.clipboard" => Plan,
        "cpu" or "brain" => Model,
        "gauge" or "gauge.medium" or "gauge.with.dots.needle.50percent" => Effort,
        "lock" or "lock.shield" => "\uE72E", // Lock
        "eye" => "\uE7B3",
        "pencil.line" => "\uE70F",
        "exclamationmark.shield" => "\uE730",
        "questionmark.circle" => "\uE897",
        "list.bullet.rectangle" => "\uE9D5", // CheckList
        "doc.badge.plus" => "\uE81C", // History: what changed
        "terminal" => "\uE756",
        "pencil" => "\uE8AC", // Rename
        "doc.on.doc" => "\uE8C8", // Copy
        "square.and.arrow.down" => "\uE792", // SaveAs
        "stop.circle" => "\uE71A", // Stop
        "trash" or "archivebox" => "\uE7B8", // Package
        _ => "\uE943", // Code: a custom command
    };
}
