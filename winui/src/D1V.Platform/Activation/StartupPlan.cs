namespace D1V.Platform.Activation;

/// <summary>How the main window comes up for the activation that started the process.</summary>
public enum StartupWindow
{
    /// <summary>No window at all (a toast button answered in the background, or a sign-in start with the tray on).</summary>
    None,
    /// <summary>On the taskbar, minimised, never activated or brought to the foreground (a sign-in start with the tray off).</summary>
    MinimizedWithoutActivation,
    /// <summary>Shown and activated, then the request is routed (which may bring it to the front).</summary>
    Foreground,
}

/// <summary>What the first activation does: which window state, and whether the request is routed.</summary>
/// <param name="Window">How the main window starts.</param>
/// <param name="RouteRequest">Whether <c>App.Route</c> runs for the request. Never for a background start:
/// its default branch brings the main window to the front, which would undo the minimised start.</param>
/// <param name="AnswerNotificationInBackground">A toast button started the app: answer it, then exit unless something keeps the app running.</param>
public readonly record struct StartupPlan(StartupWindow Window, bool RouteRequest, bool AnswerNotificationInBackground)
{
    /// <summary>Decides the start-up plan for <paramref name="request"/>; <paramref name="keepsRunning"/> is "keep running in the tray".</summary>
    public static StartupPlan For(ActivationRequest request, bool keepsRunning) => request switch
    {
        ActivationRequest.Notification { Action.IsBackground: true } => new(StartupWindow.None, RouteRequest: false, AnswerNotificationInBackground: true),
        // Started at sign-in (--background): the tray keeps it out of sight; without the tray it waits minimised.
        ActivationRequest.Background when keepsRunning => new(StartupWindow.None, RouteRequest: false, AnswerNotificationInBackground: false),
        ActivationRequest.Background => new(StartupWindow.MinimizedWithoutActivation, RouteRequest: false, AnswerNotificationInBackground: false),
        _ => new(StartupWindow.Foreground, RouteRequest: true, AnswerNotificationInBackground: false),
    };
}
