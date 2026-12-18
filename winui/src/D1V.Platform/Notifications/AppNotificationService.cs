using D1V.Platform.Activation;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace D1V.Platform.Notifications;

/// <summary>Localised strings the toasts need (the app passes its resource lookup).</summary>
public sealed record NotificationStrings(string Approve, string Reject, string Open);

/// <summary>
/// Toasts through the Windows App SDK (AppNotificationManager): works packaged and unpackaged
/// (unpackaged, the SDK registers a COM activator for the exe). Tag = kind, Group = session, so a
/// newer toast of a session replaces the older one and viewing the session clears its group.
/// </summary>
public sealed class AppNotificationService : INotificationService
{
    private readonly Func<NotificationStrings> _strings;
    private bool _registered;

    public AppNotificationService(Func<NotificationStrings> strings) => _strings = strings;

    public event Action<NotificationAction>? Invoked;

    /// <summary>Where failures go (the app's log); notifications never throw into the caller.</summary>
    public Action<string>? Log { get; set; }

    public void Register()
    {
        if (_registered) return;
        try
        {
            AppNotificationManager.Default.NotificationInvoked += OnInvoked;
            AppNotificationManager.Default.Register();
            _registered = true;
        }
        catch (Exception e)
        {
            // Notifications are a convenience: the app runs without them (e.g. policy disabled them).
            Log?.Invoke($"AppNotificationManager.Register failed: {e.Message}");
        }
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
        if (!_registered) { Log?.Invoke("toast skipped: notifications not registered"); return; }
        var strings = _strings();
        var open = new NotificationAction(NotificationVerb.Open, notification.SessionId);
        var builder = new AppNotificationBuilder()
            .AddText(notification.Title, new AppNotificationTextProperties().SetMaxLines(1))
            .AddText(notification.Body);
        foreach (var (key, value) in Pairs(open)) builder.AddArgument(key, value);

        if (notification.Kind == AttentionKind.NeedsApproval && notification.RequestId is { } request)
        {
            var approve = new NotificationAction(NotificationVerb.Approve, notification.SessionId, request);
            var reject = new NotificationAction(NotificationVerb.Reject, notification.SessionId, request);
            builder.AddButton(Button(strings.Approve, approve).SetButtonStyle(AppNotificationButtonStyle.Success));
            builder.AddButton(Button(strings.Reject, reject));
            builder.SetScenario(AppNotificationScenario.Reminder);
        }
        var toast = builder.BuildNotification();
        toast.Tag = notification.Kind.ToString();
        toast.Group = GroupFor(notification.SessionId);
        try
        {
            AppNotificationManager.Default.Show(toast);
            if (toast.Id == 0) Log?.Invoke($"toast not shown (notification setting: {AppNotificationManager.Default.Setting})");
        }
        catch (Exception e) { Log?.Invoke($"toast failed: {e.Message}"); }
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
