using D1V.Platform.Activation;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace D1V.Platform.Notifications;

/// <summary>Localised strings the toasts need (the app passes its resource lookup).</summary>
public sealed record NotificationStrings(string Approve, string Reject, string Open);

/// <summary>
/// A needs-approval toast: what is asked (tool and the command or path, one cleaned line), and the
/// ticket its buttons carry. <see cref="OffersApprove"/> is false for anything but a low-risk
/// request (see <see cref="ApprovalToastPolicy.IsLowRisk"/>): those toasts offer only Open and Reject.
/// </summary>
public sealed record ApprovalToast(string SessionId, string Title, string Detail, string Summary, string Ticket, bool OffersApprove);

/// <summary>Shows needs-approval toasts with their content (implemented by <see cref="AppNotificationService"/>).</summary>
public interface IApprovalNotifications
{
    void ShowApproval(ApprovalToast toast);
}

/// <summary>
/// The rules of approving from a toast. Approve is offered only when the request is low risk, and a
/// toast's button only acts on the request it showed: it carries the request id and an HMAC (with a
/// key that lives only in this process) of the session id, request id, tool, subject, summary and
/// diff, and the app checks it against the request still pending before answering. A replaced or
/// changed request, a toast from an earlier run, or arguments made up by another program fail the
/// check, and the session is opened instead.
/// </summary>
public static class ApprovalToastPolicy
{
    /// <summary>Tools whose approval is a file edit; only these can be low risk.</summary>
    public static readonly IReadOnlySet<string> FileEditTools = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "edit", "write", "apply_patch" };

    /// <summary>The per-run key of the toast tickets. Never stored: toasts from an earlier run cannot approve.</summary>
    private static readonly byte[] RunKey = System.Security.Cryptography.RandomNumberGenerator.GetBytes(32);

    public const int DetailLength = 120;
    public const int SummaryLength = 160;

    /// <summary>
    /// Low risk: a file edit (<see cref="FileEditTools"/>) that the daemon did not mark as needing a
    /// local confirmation (<c>local_only</c>, set when the request leaves the sandbox or the
    /// workspace), whose every path is on a local drive inside the session's folder. Shell commands,
    /// other tools, writes outside the folder, network and device paths are not.
    /// </summary>
    public static bool IsLowRisk(D1V.Core.Protocol.LocalApproval approval, string? sessionFolder)
    {
        if (approval.LocalOnly || !FileEditTools.Contains(approval.Tool)) return false;
        if (sessionFolder is null || ActivationParser.NormalizeFolder(sessionFolder) is not { } folder) return false;
        var root = folder.EndsWith('\\') ? folder : folder + "\\";
        var paths = approval.Subject.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (paths.Length == 0) return false;
        foreach (var raw in paths)
        {
            if (ActivationParser.NormalizeFolder(raw) is not { } path) return false;
            if (!path.StartsWith(root, StringComparison.OrdinalIgnoreCase)) return false;
        }
        return true;
    }

    /// <summary>The ticket a toast button carries: <c>&lt;request id&gt;~&lt;hmac&gt;</c>.</summary>
    public static string Ticket(string sessionId, D1V.Core.Protocol.LocalApproval approval) => approval.Id + "~" + Digest(sessionId, approval);

    /// <summary>The request id of a ticket (or of a plain request id), and its HMAC if it has one.</summary>
    public static (string RequestId, string? Digest) ReadTicket(string ticket)
    {
        var at = ticket.LastIndexOf('~');
        return at > 0 && ticket.Length - at - 1 == 32 ? (ticket[..at], ticket[(at + 1)..]) : (ticket, null);
    }

    /// <summary>True when <paramref name="ticket"/> was made by this run for exactly <paramref name="approval"/> of <paramref name="sessionId"/>.</summary>
    public static bool Matches(string ticket, string sessionId, D1V.Core.Protocol.LocalApproval approval)
    {
        var (request, digest) = ReadTicket(ticket);
        if (digest is null || request != approval.Id) return false;
        return System.Security.Cryptography.CryptographicOperations.FixedTimeEquals(
            System.Text.Encoding.ASCII.GetBytes(digest), System.Text.Encoding.ASCII.GetBytes(Digest(sessionId, approval)));
    }

    public static string Digest(string sessionId, D1V.Core.Protocol.LocalApproval approval)
    {
        var text = string.Join('\0', sessionId, approval.Id, approval.Tool, approval.Subject, approval.Summary, approval.Diff ?? "", approval.LocalOnly ? "1" : "0");
        var mac = System.Security.Cryptography.HMACSHA256.HashData(RunKey, System.Text.Encoding.UTF8.GetBytes(text));
        return Convert.ToHexString(mac, 0, 16).ToLowerInvariant();
    }

    /// <summary>The toast for <paramref name="approval"/>: tool and command/path as one clean line, the summary, the ticket.</summary>
    public static ApprovalToast Build(string sessionId, string sessionTitle, string? sessionFolder, D1V.Core.Protocol.LocalApproval approval)
    {
        var tool = OneLine(approval.Tool, 32);
        var detail = OneLine($"{tool}: {approval.Subject}", DetailLength);
        return new ApprovalToast(sessionId, OneLine(sessionTitle, 80), detail, OneLine(approval.Summary, SummaryLength),
            Ticket(sessionId, approval), IsLowRisk(approval, sessionFolder));
    }

    /// <summary>
    /// One line for a toast: control characters (line breaks included) become spaces, bidirectional
    /// overrides and isolates and zero-width characters are removed (they can make a command read as
    /// something else), runs of spaces collapse, and the text is cut to <paramref name="max"/> with "…".
    /// </summary>
    public static string OneLine(string? text, int max)
    {
        if (string.IsNullOrEmpty(text)) return "";
        var sb = new System.Text.StringBuilder(Math.Min(text.Length, max + 1));
        var space = false;
        foreach (var c in text)
        {
            if (IsInvisibleFormatting(c)) continue;
            if (char.IsControl(c) || char.IsWhiteSpace(c))
            {
                if (sb.Length > 0) space = true;
                continue;
            }
            if (space) { sb.Append(' '); space = false; }
            sb.Append(c);
            if (sb.Length > max) break;
        }
        var line = sb.ToString();
        if (line.Length <= max) return line;
        var cut = max - 1;
        if (char.IsHighSurrogate(line[cut - 1])) cut--;
        return line[..cut] + "…";
    }

    /// <summary>Bidi embeddings, overrides, isolates and marks; zero-width spaces and joiners; the BOM.</summary>
    public static bool IsInvisibleFormatting(char c) =>
        c is >= '\u202A' and <= '\u202E' or >= '\u2066' and <= '\u2069' or '\u200E' or '\u200F' or '\u061C'
            or >= '\u200B' and <= '\u200D' or '\u2060' or '\uFEFF';
}

/// <summary>
/// Toasts through the Windows App SDK (AppNotificationManager): works packaged and unpackaged
/// (unpackaged, the SDK registers a COM activator for the exe). Tag = kind, Group = session, so a
/// newer toast of a session replaces the older one and viewing the session clears its group.
/// </summary>
public sealed class AppNotificationService : INotificationService, IApprovalNotifications
{
    private readonly Func<NotificationStrings> _strings;
    private bool _registered;

    public AppNotificationService(Func<NotificationStrings> strings) => _strings = strings;

    public event Action<NotificationAction>? Invoked;

    /// <summary>Where failures go (the app's log); notifications never throw into the caller.</summary>
    public Action<string>? Log { get; set; }

    /// <summary>
    /// The name and icon Windows shows on toasts and in Settings > Notifications for an unpackaged
    /// install. Without them the SDK guesses from the process (and a dev build's guess can be empty);
    /// a packaged app takes both from its manifest and must not pass them.
    /// </summary>
    public string? UnpackagedDisplayName { get; set; }
    public string? UnpackagedIconPath { get; set; }

    /// <summary>True when this process registered (packaged, or unpackaged with its explicit AppUserModelID).</summary>
    public bool IsRegistered => _registered;

    /// <summary>Why the last toast was not shown (not registered, turned off, the system refused it), or null.</summary>
    public string? LastProblem { get; private set; }

    /// <summary>
    /// Registers the toast activator. Unpackaged, the Windows App SDK registers the process's
    /// explicit AppUserModelID (Program.Main sets it first, the same id the installer's Start menu
    /// shortcut carries) under HKCU\Software\Classes\AppUserModelId with the display name, icon
    /// and a COM activator CLSID whose LocalServer32 starts this exe: that registration, not a
    /// shortcut, is what lets Windows show and route the toasts.
    /// </summary>
    public void Register()
    {
        if (_registered) return;
        try
        {
            AppNotificationManager.Default.NotificationInvoked += OnInvoked;
            if (UnpackagedDisplayName is { Length: > 0 } name && UnpackagedIconPath is { } icon && File.Exists(icon))
                AppNotificationManager.Default.Register(name, new Uri(icon));
            else
                AppNotificationManager.Default.Register();
            _registered = true;
            Log?.Invoke($"notifications registered (setting: {SafeSetting()})");
        }
        catch (Exception e)
        {
            // Notifications are a convenience: the app runs without them (e.g. policy disabled them).
            AppNotificationManager.Default.NotificationInvoked -= OnInvoked;
            LastProblem = e.Message;
            Log?.Invoke($"AppNotificationManager.Register failed: {e.Message}");
        }
    }

    /// <summary>
    /// Whether Windows lets this app show toasts (Settings > System > Notifications, policy). Read
    /// whether or not this process registered: AppNotificationManager.Setting answers for the
    /// process's AppUserModelID, and the switches Windows Settings writes are read as well
    /// (<see cref="NotificationPermissions.Combine"/>), so a page can warn before any toast is tried.
    /// </summary>
    public NotificationPermission Permission =>
        NotificationPermissions.Combine(NotificationPermissions.From(SafeSetting()), ReadDword(AppSettingsKey(AppUserModelId), "Enabled"),
            ReadDword(@"Software\Microsoft\Windows\CurrentVersion\PushNotifications", "ToastEnabled"));

    /// <summary>The AppUserModelID whose Windows notification switch is read (the unpackaged id unless set).</summary>
    public string AppUserModelId { get; set; } = D1V.Platform.Shell.AppIdentity.UnpackagedAppUserModelId;

    internal static string AppSettingsKey(string aumid) => @"Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\" + aumid;

    private static int? ReadDword(string keyPath, string name)
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(keyPath);
            return key?.GetValue(name) is int value ? value : null;
        }
        catch (Exception) { return null; }
    }

    private string SafeSetting()
    {
        try { return AppNotificationManager.Default.Setting.ToString(); }
        catch (Exception e) { return "Unknown: " + e.Message; }
    }

    /// <summary>The action of a toast activation that started this process (see Program.Main).</summary>
    public static NotificationAction? ParseActivation(AppNotificationActivatedEventArgs args) =>
        args.Arguments is { Count: > 0 } map ? NotificationAction.Parse(map.ToDictionary(p => p.Key, p => p.Value)) : NotificationAction.Parse(args.Argument);

    private void OnInvoked(AppNotificationManager sender, AppNotificationActivatedEventArgs args)
    {
        if (ParseActivation(args) is { } action) Invoked?.Invoke(action);
    }

    public void Show(SessionNotification notification)
    {
        if (!_registered) { Skipped("notifications not registered"); return; }
        var strings = _strings();
        var open = new NotificationAction(NotificationVerb.Open, notification.SessionId);
        var builder = new AppNotificationBuilder()
            .AddText(ApprovalToastPolicy.OneLine(notification.Title, 80), new AppNotificationTextProperties().SetMaxLines(1))
            .AddText(ApprovalToastPolicy.OneLine(notification.Body, 200));
        foreach (var (key, value) in Pairs(open)) builder.AddArgument(key, value);

        if (notification.Kind == AttentionKind.NeedsApproval)
        {
            // Without the request's content (ShowApproval has it) a toast never answers: it opens the session.
            builder.AddButton(Button(strings.Open, open));
            builder.SetScenario(AppNotificationScenario.Reminder);
        }
        Present(builder, notification.Kind, notification.SessionId);
    }

    /// <summary>
    /// A needs-approval toast that says what is asked (tool, then the command or path on one line,
    /// then the summary). Approve only for a low-risk request; otherwise Open and Reject. The buttons
    /// carry <see cref="ApprovalToast.Ticket"/>, which the app checks against the pending request.
    /// </summary>
    public void ShowApproval(ApprovalToast approval)
    {
        if (!_registered) { Skipped("notifications not registered"); return; }
        var strings = _strings();
        var open = new NotificationAction(NotificationVerb.Open, approval.SessionId);
        var builder = new AppNotificationBuilder()
            .AddText(approval.Title, new AppNotificationTextProperties().SetMaxLines(1))
            .AddText(approval.Detail, new AppNotificationTextProperties().SetMaxLines(1))
            .AddText(approval.Summary, new AppNotificationTextProperties().SetMaxLines(2));
        foreach (var (key, value) in Pairs(open)) builder.AddArgument(key, value);
        if (approval.OffersApprove)
            builder.AddButton(Button(strings.Approve, new NotificationAction(NotificationVerb.Approve, approval.SessionId, approval.Ticket))
                .SetButtonStyle(AppNotificationButtonStyle.Success));
        else
            builder.AddButton(Button(strings.Open, open));
        builder.AddButton(Button(strings.Reject, new NotificationAction(NotificationVerb.Reject, approval.SessionId, approval.Ticket)));
        builder.SetScenario(AppNotificationScenario.Reminder);
        Present(builder, AttentionKind.NeedsApproval, approval.SessionId);
    }

    private void Present(AppNotificationBuilder builder, AttentionKind kind, string sessionId)
    {
        var toast = builder.BuildNotification();
        toast.Tag = kind.ToString();
        // A test toast has no session (and no group).
        if (sessionId.Length > 0) toast.Group = GroupFor(sessionId);
        try
        {
            AppNotificationManager.Default.Show(toast);
            if (toast.Id == 0) Skipped($"toast not shown (notification setting: {SafeSetting()})");
            else LastProblem = null;
        }
        catch (Exception e) { Skipped($"toast failed: {e.Message}"); }
    }

    private void Skipped(string problem)
    {
        LastProblem = problem;
        Log?.Invoke(problem);
    }

    private static AppNotificationButton Button(string title, NotificationAction action)
    {
        var button = new AppNotificationButton(title);
        foreach (var (key, value) in Pairs(action)) button.AddArgument(key, value);
        return button;
    }

    private static IEnumerable<(string, string)> Pairs(NotificationAction action)
    {
        yield return ("action", action.Verb.ToString().ToLowerInvariant());
        yield return ("session", action.SessionId);
        if (action.RequestId is not null) yield return ("request", action.RequestId);
    }

    /// <summary>Groups are limited to 64 characters; session ids fit, longer ones are hashed.</summary>
    internal static string GroupFor(string sessionId) =>
        sessionId.Length <= 64 ? sessionId : Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(sessionId)))[..32];

    public async Task ClearSessionAsync(string sessionId)
    {
        if (!_registered) return;
        try { await AppNotificationManager.Default.RemoveByGroupAsync(GroupFor(sessionId)); } catch (Exception) { }
    }

    public async Task ClearAllAsync()
    {
        if (!_registered) return;
        try { await AppNotificationManager.Default.RemoveAllAsync(); } catch (Exception) { }
    }

    public void Unregister()
    {
        if (!_registered) return;
        AppNotificationManager.Default.NotificationInvoked -= OnInvoked;
        // Unregister (not UnregisterAll): keep the activator so toasts in Action Center still launch the app.
        try { AppNotificationManager.Default.Unregister(); } catch (Exception) { }
        _registered = false;
    }
}
