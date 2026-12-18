using System.ComponentModel;
using D1V.Core.Store;
using D1V.Core.Workbench;

namespace D1V.Core.Account;

/// <summary>
/// Connects the account to the local workbench, as AppEnvironment.swift and RootView.swift do on
/// the Mac: the device's default D1V project is handed to the daemon on sign-in, at launch when
/// already signed in, when the user becomes known, whenever the daemon (re)connects and when the
/// connection comes back; sign-out and an expired session clear it on the daemon; a change makes
/// the model catalogues load again so D1V's models appear or disappear. Call it on the UI thread.
/// </summary>
public sealed class AccountWorkbenchLink : IDisposable
{
    private readonly AccountStore _account;
    private readonly LocalAgentStore _store;
    private readonly Func<bool> _isOnline;
    private readonly bool _acceptsDefaultEnvironment;
    private readonly Action? _previousOnConnected;
    private long? _userId;

    /// <param name="acceptsDefaultEnvironment">
    /// False when the daemon must not get the key (a demo account against a real daemon); the
    /// Mac's <c>localAgentAcceptsDefaultEnvironment</c>.
    /// </param>
    public AccountWorkbenchLink(AccountStore account, LocalAgentStore store, IDeviceIdentity device, ISettingsStore settings, Func<bool> isOnline,
        bool acceptsDefaultEnvironment = true, IAccountLog? log = null, TimeProvider? time = null)
    {
        _account = account;
        _store = store;
        _isOnline = isOnline;
        _acceptsDefaultEnvironment = acceptsDefaultEnvironment;
        Bootstrap = new DefaultEnvironmentBootstrap(account.Api, device, settings, Context, isOnline, time: time, log: log);
        Bootstrap.Changed += ReloadCatalogs;
        _previousOnConnected = store.OnConnected;
        store.OnConnected = OnDaemonConnected;
        account.SignedInEvent += EnsureDefaultEnvironment;
        account.SessionEnded += OnSessionEnded;
        account.PropertyChanged += OnAccountChanged;
        _userId = account.User?.Id;
    }

    public DefaultEnvironmentBootstrap Bootstrap { get; }

    /// <summary>
    /// Makes sure this device's default project is on the daemon. Does nothing until signed in,
    /// online and connected; called again by each of those events.
    /// </summary>
    public void EnsureDefaultEnvironment()
    {
        if (!_isOnline() || Context() is null) return;
        Bootstrap.Trigger();
    }

    /// <summary>Back online: catch up on the default environment and the plan.</summary>
    public void OnlineChanged(bool online)
    {
        if (!online || !_account.IsSignedIn) return;
        EnsureDefaultEnvironment();
        _ = _account.RefreshOnActivationAsync();
    }

    private DefaultEnvironmentBootstrap.Context? Context()
    {
        if (!_acceptsDefaultEnvironment || !_account.IsSignedIn || _account.User is not { Id: > 0 } user) return null;
        if (_store.Connection is not { IsConnected: true, DaemonVersion: { } version }) return null;
        return new DefaultEnvironmentBootstrap.Context(user.Id, _store.Client, version);
    }

    private void OnDaemonConnected()
    {
        _previousOnConnected?.Invoke();
        EnsureDefaultEnvironment();
    }

    private void OnAccountChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is not (nameof(AccountStore.User) or null)) return;
        var id = _account.User?.Id;
        if (id == _userId) return;
        _userId = id;
        if (id is not null) EnsureDefaultEnvironment();
    }

    private void OnSessionEnded(AccountSessionEnd end)
    {
        _userId = null;
        // Clear the daemon's default environment; the project and the device tag stay, so signing in again reuses it.
        _ = Bootstrap.SignOutAsync(_acceptsDefaultEnvironment && _store.Connection.IsConnected ? _store.Client : null);
    }

    /// <summary>The PAI provider's availability may have changed: read the model catalogues again.</summary>
    private void ReloadCatalogs()
    {
        _store.Dispatcher.Post(() =>
        {
            foreach (var folder in _store.ModelCatalogs.Keys.ToList()) _ = _store.LoadCatalogAsync(folder.Length == 0 ? null : folder, force: true);
        });
    }

    public void Dispose()
    {
        if (_store.OnConnected == OnDaemonConnected) _store.OnConnected = _previousOnConnected;
        _account.SignedInEvent -= EnsureDefaultEnvironment;
        _account.SessionEnded -= OnSessionEnded;
        _account.PropertyChanged -= OnAccountChanged;
        Bootstrap.Changed -= ReloadCatalogs;
    }
}
