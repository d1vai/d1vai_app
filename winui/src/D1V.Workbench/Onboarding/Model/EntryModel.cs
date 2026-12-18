using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.Onboarding;

/// <summary>What the window shows (RootView.swift): the sign-in screen with the local-only offer, or the workbench.</summary>
public enum EntryPhase { SignIn, Workbench }

/// <summary>The local agent's state as the empty and error states show it.</summary>
public enum AgentStatus
{
    Connected,
    /// <summary>Starting (shown only after a short delay, so a quick start shows nothing).</summary>
    Starting,
    /// <summary>Was connected and lost the connection; reconnecting.</summary>
    Restarting,
    /// <summary>Not running, retrying.</summary>
    NotRunning,
    /// <summary>A different protocol version: the app or the agent needs an update.</summary>
    TooOld,
    /// <summary>It could not be started; <see cref="EntryModel.LaunchProblem"/> says why.</summary>
    CouldNotStart,
}

/// <summary>
/// The entry of the app (LoginView.swift, RootView.swift, RequiresOnline.swift): the sign-in
/// screen offers the local workbench without an account, online and offline, and the choice is
/// remembered so the next launch opens the workbench directly. Signing in to D1V is not part of
/// this build: the button says it is coming. Cloud availability (online and signed in) gates the
/// cloud-only controls.
/// </summary>
public sealed class EntryModel : INotifyPropertyChanged, IDisposable
{
    /// <summary>The same key as the macOS app's @AppStorage.</summary>
    public const string LocalOnlyKey = "localWorkbench.localOnly";

    private readonly ISettingsStore _settings;
    private readonly IOnlineState _online;
    private readonly LocalAgentStore _store;
    private bool _wasConnected;

    public EntryModel(ISettingsStore settings, IOnlineState online, LocalAgentStore store)
    {
        _settings = settings;
        _online = online;
        _store = store;
        Phase = RememberedLocalOnly ? EntryPhase.Workbench : EntryPhase.SignIn;
        _online.Changed += OnOnlineChanged;
        _store.PropertyChanged += OnStoreChanged;
        _wasConnected = store.Connection.IsConnected;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public EntryPhase Phase { get; private set; }

    /// <summary>Signed in to D1V. Always false until sign-in ships.</summary>
    public bool IsSignedIn => false;

    public bool IsOnline => _online.IsOnline;

    public bool IsLocalOnly => Phase == EntryPhase.Workbench && !IsSignedIn;

    public bool RememberedLocalOnly => _settings.GetBool(LocalOnlyKey);

    public CloudAvailability Cloud => OnlineGates.Availability(_online.IsOnline, IsSignedIn);

    /// <summary>The gate of a control that needs the D1V server.</summary>
    public OnlineGate Gate(bool requiresCloud = true) => OnlineGates.Make(requiresCloud, Cloud);

    /// <summary>Signing in needs the connection, not an account.</summary>
    public OnlineGate SignInGate => OnlineGates.Make(true, _online.IsOnline ? CloudAvailability.Available : CloudAvailability.Offline);

    /// <summary>The offer's text under the button: what local-only means, and when to sign in.</summary>
    public string OfferDetail => ViewStrings.T(_online.IsOnline ? "Entry_LocalOnlyDetailOnline" : "Entry_LocalOnlyDetailOffline");

    /// <summary>"Use Local Workbench Without an Account": opens the workbench and remembers it.</summary>
    public void ChooseLocalOnly()
    {
        _settings.SetBool(LocalOnlyKey, true);
        Phase = EntryPhase.Workbench;
        _store.Connect(launchDaemon: true);
        Raise();
    }

    /// <summary>"Sign In" in the sidebar's account row: back to the sign-in screen (which says sign-in is coming); the remembered choice is cleared.</summary>
    public void LeaveLocalOnly()
    {
        _settings.SetBool(LocalOnlyKey, false);
        Phase = EntryPhase.SignIn;
        Raise();
    }

    /// <summary>The sign-in button's answer in this build.</summary>
    public string SignInUnavailableMessage => ViewStrings.T("Entry_SignInComing");

    public AgentStatus AgentStatus
    {
        get
        {
            var connection = _store.Connection;
            if (connection.IsConnected) return AgentStatus.Connected;
            if (_store.LaunchProblem is not null) return AgentStatus.CouldNotStart;
            return connection.Kind switch
            {
                LocalConnectionKind.Incompatible => AgentStatus.TooOld,
                LocalConnectionKind.Reconnecting when _wasConnected => AgentStatus.Restarting,
                LocalConnectionKind.Reconnecting or LocalConnectionKind.Stopped => AgentStatus.NotRunning,
                _ => AgentStatus.Starting,
            };
        }
    }

    public string? LaunchProblem => _store.LaunchProblem;

    /// <summary>Title and detail of the agent's empty state, or null when connected.</summary>
    public (string Title, string Detail)? AgentMessage => AgentStatus switch
    {
        AgentStatus.Connected => null,
        AgentStatus.Starting => (ViewStrings.T("Agent_Starting"), ViewStrings.T("Agent_StartingDetail")),
        AgentStatus.Restarting => (ViewStrings.T("Agent_Restarting"), ViewStrings.T("Agent_RestartingDetail")),
        AgentStatus.NotRunning => (ViewStrings.T("Agent_NotRunning"), LocalAgentStyle.ConnectionTitle(_store.Connection)),
        AgentStatus.TooOld => (ViewStrings.T("Agent_TooOld"), LocalAgentStyle.ConnectionTitle(_store.Connection)),
        _ => (ViewStrings.T("Agent_CouldNotStart"), _store.LaunchProblem ?? ""),
    };

    public void RetryAgent() => _store.RetryLaunch();

    private void OnOnlineChanged(bool online) => Raise();

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is not (nameof(LocalAgentStore.Connection) or nameof(LocalAgentStore.LaunchProblem) or null)) return;
        if (_store.Connection.IsConnected) _wasConnected = true;
        Raise();
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));

    public void Dispose()
    {
        _online.Changed -= OnOnlineChanged;
        _store.PropertyChanged -= OnStoreChanged;
    }
}

/// <summary>The cloud pages of the macOS app that this build shows as placeholders.</summary>
public enum CloudPage { Projects, Community, Chat }

public static class CloudPages
{
    public static string Title(CloudPage page) => ViewStrings.T(page switch
    {
        CloudPage.Projects => "Cloud_Projects",
        CloudPage.Community => "Cloud_Community",
        _ => "Cloud_Chat",
    });

    public static string Detail(CloudPage page) => ViewStrings.T(page switch
    {
        CloudPage.Projects => "Cloud_ProjectsDetail",
        CloudPage.Community => "Cloud_CommunityDetail",
        _ => "Cloud_ChatDetail",
    });
}
