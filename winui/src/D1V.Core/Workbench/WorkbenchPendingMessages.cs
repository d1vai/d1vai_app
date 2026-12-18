using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Workbench;

/// <summary>
/// One of the user's messages the session has not taken yet, shown dimmed under the transcript
/// with its actions always visible: Send now (a queued message while the agent works), Cancel and
/// edit (back into the composer), Copy. The logic of WorkbenchPendingMessages.swift.
/// </summary>
/// <param name="Item">The pending message.</param>
/// <param name="IsWorking">The session's agent is working (a turn runs).</param>
/// <param name="IsConnected">The local agent is connected.</param>
/// <param name="Busy">A Send now or Cancel and edit of this row is in flight.</param>
/// <param name="TypedCommand">How the composer shows the text when it is a slash command (<c>/review …</c>); null otherwise.</param>
public sealed record PendingMessageRowModel(LocalInboxEntry Item, bool IsWorking, bool IsConnected, bool Busy = false, string? TypedCommand = null)
{
    /// <summary>"Sending…" for a steered message, "Queued" for one that waits for the turn to end.</summary>
    public string Caption => Item.Delivery == LocalDelivery.Steer ? L.T("Sending…") : L.T("Queued");

    /// <summary>The caption's icon key: an arrow for a steered message, a clock for a queued one.</summary>
    public string CaptionSymbol => Item.Delivery == LocalDelivery.Steer ? "arrow.up.circle" : "clock";

    /// <summary>The text shown in the bubble; the full text is the tooltip when it differs.</summary>
    public string ShownText => TypedCommand ?? Item.Text;

    /// <summary>The tooltip of the bubble: the raw text when a typed command is shown instead; null otherwise.</summary>
    public string? Tooltip => TypedCommand is null ? null : Item.Text;

    /// <summary>What Copy puts on the clipboard.</summary>
    public string CopyText => TypedCommand ?? Item.Text;

    public bool ShowsBubble => Item.Text.Length > 0;
    public bool ShowsExtras => !Item.Extras.IsEmpty;

    /// <summary>Send now is offered for a queued message while the agent works.</summary>
    public bool ShowsSendNow => Item.Delivery == LocalDelivery.Queue && IsWorking;
    public bool SendNowEnabled => !Busy && IsConnected;
    public bool CancelEnabled => !Busy && IsConnected;

    public static string AccessibilityLabel => L.T("Not sent yet");
    public static string SendNowTitle => L.T("Send now");
    public static string SendNowDetail => L.T("The agent reads it before its next step instead of after this turn.");
    public static string CancelTitle => L.T("Cancel and edit");
    public static string CancelDetail => L.T("Takes the message back and puts it in the message field.");
    public static string CopyTitle(bool copied) => copied ? L.T("Copied") : L.T("Copy");

    /// <summary>Shown in the composer when Cancel and edit came after the agent had read the message.</summary>
    public static string TooLateToEdit => L.T("Too late to edit: the agent has already read that message.");
}
