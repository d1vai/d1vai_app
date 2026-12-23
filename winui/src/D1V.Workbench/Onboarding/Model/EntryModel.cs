using System.ComponentModel;
using D1V.Core.Account;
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
/// screen offers D1V sign-in and the local workbench without an account, online and offline. The
/// local-only choice is remembered so the next launch opens the workbench directly; signing in
/// clears it (as on the Mac), so signing out or an expired session comes back to this screen.
/// Cloud availability (online and signed in) gates the cloud-only controls; see
/// <see cref="AccountGates"/> for the whole matrix.
/// </summary>
public sealed class EntryModel : INotifyPropertyChanged, IDisposable
{
    /// <summary>The same key as the macOS app's @AppStorage.</summary>
    public const string LocalOnlyKey = "localWorkbench.localOnly";

    private readonly ISettingsStore _settings;
    private readonly IOnlineState _online;
    private readonly LocalAgentStore _store;
    private readonly AccountStore? _account;
    private bool _wasConnected;
    private bool _localOnly;

    /// <param name="openBrowser">Opens a web sign-in page in the system browser (D1V.Platform.Auth); needed with an account.</param>
    public EntryModel(ISettingsStore settings, IOnlineState online, LocalAgentStore store, AccountStore? account = null, Func<Uri, bool>? openBrowser = null)
    {
        SignIn = account is null ? null : new SignInModel(account, openBrowser ?? (_ => false));
        _settings = settings;
        _online = online;
        _store = store;
        _account = account;
        _localOnly = RememberedLocalOnly;
        _online.Changed += OnOnlineChanged;
        _store.PropertyChanged += OnStoreChanged;
        if (_account is not null)
        {
            _account.PropertyChanged += OnAccountChanged;
            _account.SignedInEvent += OnSignedIn;
        }
        _wasConnected = store.Connection.IsConnected;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The account, when this build signs in (null: local workbench only, e.g. old tests).</summary>
    public AccountStore? Account => _account;

    /// <summary>The sign-in screen's flow (null without an account). Kept for the app's lifetime, so a browser callback finds it.</summary>
    public SignInModel? SignIn { get; }

    /// <summary>A <c>d1vai://login</c> link reached the app: finish the web sign-in it belongs to (or ignore it).</summary>
    public Task<bool> HandleSignInCallbackAsync(Uri url) => SignIn?.HandleCallbackAsync(url) ?? Task.FromResult(false);

    /// <summary>Everything the window gates on, for the current account, choice and connection.</summary>
    public EntryState State => AccountGates.Evaluate(_account?.Phase ?? AccountPhase.SignedOut, _account?.SessionExpired == true, _localOnly, _online.IsOnline);

    public EntryPhase Phase => State.Phase;

    /// <summary>Signed in to D1V.</summary>
    public bool IsSignedIn => _account?.IsSignedIn == true;

    public bool IsOnline => _online.IsOnline;

    public bool IsLocalOnly => Phase == EntryPhase.Workbench && !IsSignedIn;

    public bool RememberedLocalOnly => _settings.GetBool(LocalOnlyKey);

    public CloudAvailability Cloud => State.Cloud;

    /// <summary>Whether D1V's hosted models can be used, and if not, why (the model picker explains it).</summary>
    public HostedModels HostedModels => State.Models;

    /// <summary>The note under a model picker, or null when D1V models are available.</summary>
    public string? HostedModelsNote => AccountGates.ModelsNote(HostedModels);

    /// <summary>The gate of a control that needs the D1V server.</summary>
    public OnlineGate Gate(bool requiresCloud = true) => OnlineGates.Make(requiresCloud, Cloud);

    /// <summary>Signing in needs the connection, not an account.</summary>
    public OnlineGate SignInGate => OnlineGates.Make(true, _online.IsOnline ? CloudAvailability.Available : CloudAvailability.Offline);

    /// <summary>The offer's text under the button: what local-only means, and when to sign in.</summary>
    public string OfferDetail => AccountStrings.T(_online.IsOnline ? "Acct_LocalDetailOnline" : "Acct_LocalDetailOffline");

    /// <summary>The sidebar's account row.</summary>
    public AccountSummary Summary => AccountSummary.Make(_account?.IsSignedIn == true ? _account.User : null, _account?.Membership, IsSignedIn);

    /// <summary>"Use Local Workbench Without an Account": opens the workbench and remembers it.</summary>
    public void ChooseLocalOnly()
    {
        _settings.SetBool(LocalOnlyKey, true);
        _localOnly = true;
        _store.Connect(launchDaemon: true);
        Raise();
    }

    /// <summary>"Sign In" in the sidebar's account row: back to the sign-in screen; the remembered choice is cleared.</summary>
    public void LeaveLocalOnly()
    {
        _settings.SetBool(LocalOnlyKey, false);
        _localOnly = false;
        Raise();
    }

    /// <summary>"Sign Out": ends the session; the sign-in screen (with the local-only offer) comes back.</summary>
    public void SignOut() => _account?.SignOut();

    private void OnSignedIn()
    {
        // As RootView.swift: signing in ends the local-only choice, and the workbench (with the
        // same daemon and sessions) stays open.
        _settings.SetBool(LocalOnlyKey, false);
        _localOnly = false;
        _store.Connect(launchDaemon: true);
        Raise();
    }

    private void OnAccountChanged(object? sender, PropertyChangedEventArgs e) => Raise();

    public const int NoAnswerAttempts = 4;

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
                // It accepts connections but does not complete the handshake: a failure, with Try Again.
                LocalConnectionKind.Reconnecting when connection.Attempt >= NoAnswerAttempts => AgentStatus.CouldNotStart,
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
        _ => (ViewStrings.T("Agent_CouldNotStart"), _store.LaunchProblem ?? ViewStrings.T("Agent_NoAnswer")),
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
        if (_account is not null)
        {
            _account.PropertyChanged -= OnAccountChanged;
            _account.SignedInEvent -= OnSignedIn;
        }
    }
}

/// <summary>The cloud pages of the macOS app; on Windows they hand off to d1v.ai in the browser.</summary>
public enum CloudPage { Projects, Community, Chat }

public static class CloudPages
{
    /// <summary>Where the page lives on the website (the web app's routes: dashboard, community, chat).</summary>
    public static Uri WebUrl(CloudPage page) => new(page switch
    {
        CloudPage.Projects => "https://www.d1v.ai/dashboard",
        CloudPage.Community => "https://www.d1v.ai/community",
        _ => "https://www.d1v.ai/chat",
    });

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
