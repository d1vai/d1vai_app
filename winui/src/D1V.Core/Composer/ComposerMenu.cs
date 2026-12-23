using D1V.Core.Options;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

// Port of the menu and notice types of ComposerState.swift.

/// <summary>What accepting a menu row does.</summary>
public abstract record ComposerMenuAction
{
    private ComposerMenuAction() { }

    public sealed record Builtin(ComposerBuiltin Command) : ComposerMenuAction;
    public sealed record Custom(LocalCustomCommand Command) : ComposerMenuAction;
    public sealed record Session(string SessionId, string Title) : ComposerMenuAction;
    public sealed record File(LocalFileHit Hit) : ComposerMenuAction;
    public sealed record Model(LocalModelChoice Choice) : ComposerMenuAction;
    public sealed record Effort(LocalEffort Value) : ComposerMenuAction;
    public sealed record Preset(LocalPermissionPreset Value) : ComposerMenuAction;
}

/// <summary>One row of the composer's <c>/</c> or <c>@</c> menu.</summary>
/// <param name="Section">Header of the section the row belongs to; rows of one section are adjacent.</param>
/// <param name="SystemImage">Icon key (SF Symbol name in the Swift app).</param>
public sealed record ComposerMenuItem(string Id, string Section, string Title, ComposerMenuAction Action, string SystemImage,
    string? Detail = null, string? Hint = null, bool IsCurrent = false, bool IsEnabled = true,
    /// <summary>A model PAI offers free of charge: drawn with a "Free" tag.</summary>
    bool IsFree = false);

public enum ComposerMenuMode
{
    Slash,
    Mention,
    /// <summary>Second-level list of <c>/model</c>.</summary>
    Model,
    /// <summary>Second-level list of <c>/effort</c>.</summary>
    Effort,
    /// <summary>Second-level list of <c>/mode</c>.</summary>
    Mode,
}

/// <summary>The open menu: its rows and the highlighted one. Immutable; the operations return a new menu.</summary>
/// <param name="IsSearching">File results are on their way.</param>
/// <param name="Title">A title above the rows for second-level lists.</param>
/// <param name="Footer">A note below the rows, e.g. when a change applies from the next turn.</param>
public sealed record ComposerMenu(ComposerMenuMode Mode, ValueList<ComposerMenuItem> Items, int Selection = 0, bool IsSearching = false, string? Title = null, string? Footer = null)
{
    public ComposerMenuItem? SelectedItem => Selection >= 0 && Selection < Items.Count ? Items[Selection] : null;

    /// <summary>Moves the highlight by <paramref name="delta"/>, wrapping, skipping disabled rows.</summary>
    public ComposerMenu Moved(int delta)
    {
        if (Items.IsEmpty) return this;
        var next = Selection;
        for (var i = 0; i < Items.Count; i++)
        {
            next = ((next + delta) % Items.Count + Items.Count) % Items.Count;
            if (Items[next].IsEnabled) break;
        }
        return this with { Selection = next };
    }

    /// <summary>Replaces the rows, keeping the highlighted row when it is still there.</summary>
    public ComposerMenu WithItems(ValueList<ComposerMenuItem> items)
    {
        var selectedId = SelectedItem?.Id;
        var selection = 0;
        if (selectedId is not null)
        {
            for (var i = 0; i < items.Count; i++)
                if (items[i].Id == selectedId) { selection = i; break; }
        }
        var firstEnabled = -1;
        for (var i = 0; i < items.Count; i++)
            if (items[i].IsEnabled) { firstEnabled = i; break; }
        if (firstEnabled >= 0 && !(selection < items.Count && items[selection].IsEnabled)) selection = firstEnabled;
        return this with { Items = items, Selection = selection };
    }

    public ComposerMenu Selecting(int index) => index >= 0 && index < Items.Count ? this with { Selection = index } : this;
}

/// <summary>A short line above the field after a command: what happened, and a session to open.</summary>
public sealed record ComposerNotice(string Text, string? SessionId = null, string SystemImage = "checkmark.circle")
{
    public Guid Id { get; init; } = Guid.NewGuid();
}
