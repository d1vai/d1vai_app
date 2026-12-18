namespace D1V.Workbench.Common;

/// <summary>Whether the internet (the D1V server) is reachable. The view layer adapts Platform's ConnectivityMonitor.</summary>
public interface IOnlineState
{
    bool IsOnline { get; }

    /// <summary>Raised on the UI thread when <see cref="IsOnline"/> changes.</summary>
    event Action<bool>? Changed;
}

/// <summary>An <see cref="IOnlineState"/> set by hand: tests, the demo, and <c>--offline</c>.</summary>
public sealed class ManualOnlineState(bool online = true) : IOnlineState
{
    private bool _online = online;

    public bool IsOnline
    {
        get => _online;
        set
        {
            if (_online == value) return;
            _online = value;
            Changed?.Invoke(value);
        }
    }

    public event Action<bool>? Changed;
}

/// <summary>Whether things that need the D1V server can be used.</summary>
public enum CloudAvailability
{
    Available,
    /// <summary>No connection.</summary>
    Offline,
    /// <summary>Online, but nobody is signed in (the local workbench without an account).</summary>
    SignedOut,
}

/// <summary>Whether a control that needs the D1V server is usable, and how to say why not (RequiresOnline.swift).</summary>
public enum OnlineGate
{
    Enabled,
    /// <summary>No connection: dimmed, with a no-network badge on hover.</summary>
    Offline,
    /// <summary>Online but nobody is signed in.</summary>
    NeedsAccount,
}

public static class OnlineGates
{
    /// <summary>How dimmed a blocked control is drawn.</summary>
    public const double DimmedOpacity = 0.42;

    public static CloudAvailability Availability(bool isOnline, bool isSignedIn) =>
        !isOnline ? CloudAvailability.Offline : isSignedIn ? CloudAvailability.Available : CloudAvailability.SignedOut;

    public static OnlineGate Make(bool requiresCloud, CloudAvailability availability)
    {
        if (!requiresCloud) return OnlineGate.Enabled;
        return availability switch
        {
            CloudAvailability.Available => OnlineGate.Enabled,
            CloudAvailability.Offline => OnlineGate.Offline,
            _ => OnlineGate.NeedsAccount,
        };
    }

    public static bool IsBlocked(this OnlineGate gate) => gate != OnlineGate.Enabled;

    /// <summary>The tooltip and accessible hint of a blocked control.</summary>
    public static string? Message(this OnlineGate gate) => gate switch
    {
        OnlineGate.Offline => ViewStrings.T("Gate_Offline"),
        OnlineGate.NeedsAccount => ViewStrings.T("Gate_NeedsAccount"),
        _ => null,
    };
}
