using D1V.Core.Client;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

// PermissionPresetStyle of SessionOptionMenus.swift and LocalAgentStore.message(for:): the texts the
// composer's menus and errors need. The model and mode rules live in Options/LocalSessionOptions.cs.

/// <summary>Titles, details and icons of the permission modes (PermissionPresetStyle in SessionOptionMenus.swift).</summary>
public static class ComposerOptions
{
    public static string PresetTitle(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => L.T("Read Only"),
        LocalPermissionPreset.Ask => L.T("Ask"),
        LocalPermissionPreset.AcceptEdits => L.T("Accept Edits"),
        LocalPermissionPreset.FullAccess => L.T("Bypass Permissions"),
        _ => L.T("Custom"),
    };

    public static string PresetDetail(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => L.T("Reads and searches; never edits files or runs commands that change things."),
        LocalPermissionPreset.Ask => L.T("Asks before editing files or running commands."),
        LocalPermissionPreset.AcceptEdits => L.T("Edits files without asking; asks before running commands."),
        LocalPermissionPreset.FullAccess => L.T("Edits files and runs commands without asking."),
        _ => L.T("A mode this app does not know."),
    };

    public static string PresetSystemImage(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => "eye",
        LocalPermissionPreset.Ask => "hand.raised",
        LocalPermissionPreset.AcceptEdits => "pencil.line",
        LocalPermissionPreset.FullAccess => "exclamationmark.shield",
        _ => "questionmark.circle",
    };

    /// <summary>
    /// A running or waiting local agent keeps the permissions its turn started with, so a mode change
    /// applies from the next turn (the Mac's PermissionModeMenu note).
    /// </summary>
    public static bool PresetAppliesNextTurn(string? provider, LocalSessionState state) =>
        provider?.StartsWith("agent:", StringComparison.Ordinal) == true && state is LocalSessionState.Running or LocalSessionState.Waiting;
}

public static class ComposerErrors
{
    /// <summary>A failed call as a sentence for the composer (LocalAgentStore.message(for:)).</summary>
    public static string Message(Exception error) => error switch
    {
        LocalClientException { Kind: LocalClientErrorKind.Rpc } rpc => rpc.Rpc?.Message ?? rpc.Message,
        LocalClientException { Kind: LocalClientErrorKind.TimedOut } => L.T("The local agent did not answer in time."),
        LocalClientException { Kind: LocalClientErrorKind.NotConnected or LocalClientErrorKind.Disconnected } => L.T("The local agent is not connected."),
        _ => error.Message,
    };
}
