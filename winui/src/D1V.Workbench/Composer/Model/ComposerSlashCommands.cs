using D1V.Core.Composer;

namespace D1V.Workbench.Composer;

/// <summary>
/// The session composer's rules for slash commands picked from the menu: Tab, Enter on the menu or a
/// click on a row only completes a command into the field (<c>/archive </c>); the command runs when
/// the message is sent, and a destructive one (<c>/archive</c>) asks first, with Cancel as the
/// default. The option pickers (<c>/model</c>, <c>/effort</c>, <c>/mode</c>) still open their list,
/// which changes nothing by itself; mentions and folders are accepted as before.
/// </summary>
public static class ComposerSlashCommands
{
    /// <summary>Built-ins that only open a second-level list when picked.</summary>
    public static bool IsPicker(ComposerBuiltin builtin) =>
        builtin is ComposerBuiltin.Model or ComposerBuiltin.Effort or ComposerBuiltin.Mode;

    /// <summary>Built-ins that ask before they run.</summary>
    public static bool NeedsConfirmation(ComposerBuiltin builtin) => builtin == ComposerBuiltin.Archive;

    /// <summary>
    /// The command name a menu row completes to instead of running, or null when the row is accepted
    /// as usual (Core's <see cref="ComposerSessionState.Accept"/>).
    /// </summary>
    public static string? CompletionName(ComposerMenuItem item) => item.Action switch
    {
        ComposerMenuAction.Builtin { Command: var builtin } when !IsPicker(builtin) && !builtin.TakesArguments() => builtin.Name(),
        ComposerMenuAction.Custom { Command: var command } when string.IsNullOrEmpty(command.ArgumentHint) => command.Name,
        _ => null,
    };

    /// <summary>
    /// Accepts <paramref name="item"/> (a menu row picked with Tab, Enter or a click): a command is
    /// completed into the field as a <c>/name </c> token and the menu closes; anything else goes to
    /// Core as before. Never runs a command.
    /// </summary>
    public static void Accept(ComposerSessionState state, ComposerMenuItem item)
    {
        if (!item.IsEnabled) return;
        if (CompletionName(item) is not { } name)
        {
            state.Accept(item);
            return;
        }
        var text = state.Text;
        var range = ComposerTriggerParser.Detect(text.String, state.Selection) is { Kind: ComposerTriggerKind.Slash } trigger
            ? trigger.Range
            : new ComposerTextRange(0, 0);
        var token = ComposerText.CommandToken(name);
        state.SetText(text.Replacing(range, token));
        // SetText puts the caret at the end; put it after the token (and its space), which closes the menu.
        state.ViewSelectionChanged(ComposerTextRange.Caret(range.Location + token.Length));
        state.CloseMenu();
        state.RequestFocus();
    }

    /// <summary>The selected menu row, completed or accepted (<see cref="Accept"/>). False with no menu.</summary>
    public static bool AcceptSelection(ComposerSessionState state)
    {
        if (state.Menu is not { } menu) return false;
        if (menu.SelectedItem is { } item) Accept(state, item);
        return true;
    }

    /// <summary>The built-in that sending the draft now would run, if it must be confirmed first.</summary>
    public static ComposerBuiltin? PendingConfirmation(ComposerSessionState state)
    {
        if (state.IsDraft || state.Menu is not null) return null;
        if (ComposerCommandLine.Parse(state.Exported.Text.Trim()) is not { } line) return null;
        return ComposerBuiltins.FromName(line.Name) is { } builtin && NeedsConfirmation(builtin) ? builtin : null;
    }
}
