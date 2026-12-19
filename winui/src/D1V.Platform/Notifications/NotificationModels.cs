namespace D1V.Platform.Activation
{
    public enum NotificationVerb { Open, Approve, Reject }

    /// <summary>What a toast (or one of its buttons) asks for. Round-trips through the toast's argument string.</summary>
    public sealed record NotificationAction(NotificationVerb Verb, string SessionId, string? RequestId = null)
    {
        /// <summary>Approve/Reject are handled without showing a window.</summary>
        public bool IsBackground => Verb is NotificationVerb.Approve or NotificationVerb.Reject;

        /// <summary>The toast argument string: <c>action=approve;session=…;request=…</c> (values escaped).</summary>
        public string ToArguments()
        {
            var verb = Verb.ToString().ToLowerInvariant();
            var text = $"action={verb};session={Uri.EscapeDataString(SessionId)}";
            if (RequestId is not null) text += $";request={Uri.EscapeDataString(RequestId)}";
            return text;
        }

        public static NotificationAction? Parse(IReadOnlyDictionary<string, string> arguments)
        {
            if (!arguments.TryGetValue("action", out var verbText) || !arguments.TryGetValue("session", out var session)) return null;
            if (!ActivationParser.IsValidSessionId(session)) return null;
            NotificationVerb? verb = verbText.ToLowerInvariant() switch
            {
                "open" => NotificationVerb.Open,
                "approve" => NotificationVerb.Approve,
                "reject" => NotificationVerb.Reject,
                _ => null,
            };
            if (verb is null) return null;
            arguments.TryGetValue("request", out var request);
            if (verb != NotificationVerb.Open && string.IsNullOrEmpty(request)) return null;
            if (request is { Length: > 256 }) return null;
            return new NotificationAction(verb.Value, session, string.IsNullOrEmpty(request) ? null : request);
        }

        public static NotificationAction? Parse(string arguments)
        {
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var pair in arguments.Split(';', StringSplitOptions.RemoveEmptyEntries))
            {
                var eq = pair.IndexOf('=');
                if (eq <= 0) continue;
                map.TryAdd(pair[..eq].Trim(), Uri.UnescapeDataString(pair[(eq + 1)..]));
            }
            return Parse(map);
        }
    }
}

namespace D1V.Platform.Notifications
{
    using D1V.Platform.Activation;

    public enum AttentionKind { TurnFinished, NeedsApproval, Failed }

    /// <summary>A toast to show. One per (session, kind): a newer one replaces the older (tag + group).</summary>
    public sealed record SessionNotification(string SessionId, AttentionKind Kind, string Title, string Body, string? RequestId = null);

    public interface INotificationService
    {
        /// <summary>Registers the toast activator. Call once early in Main.</summary>
        void Register();

        void Show(SessionNotification notification);

        /// <summary>The session was looked at: its toasts go from Action Center.</summary>
        Task ClearSessionAsync(string sessionId);

        Task ClearAllAsync();

        /// <summary>A toast or one of its buttons was used while the app runs (raised on a background thread).</summary>
        event Action<NotificationAction>? Invoked;

        void Unregister();
    }

    /// <summary>Taskbar feedback: progress while a turn runs, a count of sessions that need the user, flashing.</summary>
    public interface ITaskbarService
    {
        void SetProgress(IntPtr window, TaskbarProgress state, double value = 0);

        /// <summary>The needs-you count as an overlay icon (and the badge where available); 0 clears it.</summary>
        void SetAttentionCount(IntPtr window, int count);

        /// <summary>Flashes the taskbar button until the window comes to the front.</summary>
        void Flash(IntPtr window);

        void StopFlashing(IntPtr window);
    }

    public enum TaskbarProgress { None, Indeterminate, Normal, Paused, Error }
}

namespace D1V.Platform.Notifications
{

/// <summary>Whether Windows lets the app show toasts (AppNotificationManager.Setting, simplified).</summary>
public enum NotificationPermission
{
    Allowed,
    /// <summary>Turned off for D1V in Settings > System > Notifications.</summary>
    DisabledForApp,
    /// <summary>Notifications are off for the whole user (or Do Not Disturb hides them).</summary>
    DisabledForUser,
    /// <summary>A group policy turned them off; the user cannot change it.</summary>
    DisabledByPolicy,
    /// <summary>The system does not support them, or their state cannot be read.</summary>
    Unavailable,
}

public static class NotificationPermissions
{
    /// <summary>Maps the name of an AppNotificationSetting value (kept as text so this stays testable anywhere).</summary>
    public static NotificationPermission From(string setting) => setting switch
    {
        "Enabled" => NotificationPermission.Allowed,
        "DisabledForApplication" => NotificationPermission.DisabledForApp,
        "DisabledForUser" => NotificationPermission.DisabledForUser,
        "DisabledByGroupPolicy" => NotificationPermission.DisabledByPolicy,
        "DisabledByManifest" => NotificationPermission.DisabledForApp,
        _ => NotificationPermission.Unavailable,
    };

    /// <summary>True when the user can fix it in Settings (so the app offers to open the page).</summary>
    public static bool UserCanEnable(NotificationPermission permission) =>
        permission is NotificationPermission.DisabledForApp or NotificationPermission.DisabledForUser;

    /// <summary>
    /// Combines AppNotificationManager.Setting with the switches Windows Settings writes to the
    /// registry (HKCU\...\Notifications\Settings\&lt;AUMID&gt; "Enabled" for this app, and
    /// HKCU\...\PushNotifications "ToastEnabled" for the whole user; null when absent). A switch
    /// that is off wins over a setting that reads as allowed or unknown, so the page can warn
    /// before (or without) the app being registered and before any toast was tried.
    /// </summary>
    public static NotificationPermission Combine(NotificationPermission fromSetting, int? appEnabled, int? userToastsEnabled)
    {
        if (fromSetting is NotificationPermission.DisabledByPolicy or NotificationPermission.DisabledForApp or NotificationPermission.DisabledForUser)
            return fromSetting;
        if (appEnabled == 0) return NotificationPermission.DisabledForApp;
        if (userToastsEnabled == 0) return NotificationPermission.DisabledForUser;
        return fromSetting;
    }
}

/// <summary>How the Settings > Notifications page reports whether D1V can show toasts.</summary>
public enum NotificationStatusKind
{
    /// <summary>Nothing to say: registered and allowed.</summary>
    Hidden,
    /// <summary>Windows (the user or a policy) turned them off; see <see cref="NotificationStatus.Permission"/>.</summary>
    TurnedOff,
    /// <summary>An isolated or test run: it never registers with Windows, so it shows no toasts (not a problem to fix).</summary>
    IsolatedRun,
    /// <summary>A normal run whose registration failed.</summary>
    NotRegistered,
    /// <summary>Registered, but Windows did not say whether toasts are allowed.</summary>
    Unknown,
}

/// <summary>The notifications page's banner: what it says and whether it offers Windows' notification settings.</summary>
public readonly record struct NotificationStatus(NotificationStatusKind Kind, NotificationPermission Permission, bool OffersSystemSettings)
{
    public bool IsShown => Kind != NotificationStatusKind.Hidden;

    /// <summary>
    /// Decides the banner. The permission is read whether or not the app registered (Windows answers
    /// for the process's AppUserModelID either way), so "turned off" shows as soon as the page opens,
    /// not only after a test toast. An isolated run is told apart from a failed registration.
    /// </summary>
    /// <param name="touchesSystem">A normal run (not isolated, not a screenshot run): it registers with Windows.</param>
    /// <param name="registered">The toast activator registered in this process.</param>
    /// <param name="permission">What Windows allows (<see cref="NotificationPermissions.Combine"/>).</param>
    public static NotificationStatus Decide(bool touchesSystem, bool registered, NotificationPermission permission)
    {
        // Turned off is what the user can act on, so it is said first, registered or not.
        if (permission is NotificationPermission.DisabledForApp or NotificationPermission.DisabledForUser or NotificationPermission.DisabledByPolicy)
            return new(NotificationStatusKind.TurnedOff, permission, NotificationPermissions.UserCanEnable(permission));
        if (!touchesSystem) return new(NotificationStatusKind.IsolatedRun, permission, false);
        if (!registered) return new(NotificationStatusKind.NotRegistered, permission, true);
        if (permission == NotificationPermission.Allowed) return new(NotificationStatusKind.Hidden, permission, false);
        return new(NotificationStatusKind.Unknown, permission, true);
    }
}
}
