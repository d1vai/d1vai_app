using D1V.App.Hosting;
using D1V.App.Services;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;

namespace D1V.App.Shell;

/// <summary>How the title bar names and colours a session's state (the sidebar rows are the workbench's).</summary>
public static class SessionStatus
{
    public static string StateTitle(ShellSession session) => session.State switch
    {
        ShellSessionState.Running => Loc.Get("State_Running"),
        ShellSessionState.Waiting => Loc.Get("State_Waiting"),
        ShellSessionState.Failed => Loc.Get("State_Failed"),
        ShellSessionState.Done => Loc.Get("State_Done"),
        ShellSessionState.Interrupted => Loc.Get("State_Interrupted"),
        _ => Loc.Get("State_Idle"),
    };

    /// <summary>The state's brush in <paramref name="themeSource"/>'s theme (which can differ from the app's start-up theme).</summary>
    public static Brush BrushFor(ShellSession session, FrameworkElement themeSource)
    {
        var key = session.NeedsYou ? "StatusWaitingBrush" : session.State switch
        {
            ShellSessionState.Running => "StatusRunningBrush",
            ShellSessionState.Waiting => "StatusWaitingBrush",
            ShellSessionState.Failed => "StatusFailureBrush",
            ShellSessionState.Done => "StatusSuccessBrush",
            _ => session.IsUnread ? "StatusRunningBrush" : "StatusIdleBrush",
        };
        return WindowChrome.ThemeResource<Brush>(themeSource, key);
    }
}
