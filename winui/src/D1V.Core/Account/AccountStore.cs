using System.ComponentModel;
using System.Security.Cryptography;
using D1V.Core.Store;
using D1V.Core.Workbench;

namespace D1V.Core.Account;

/// <summary>Where the session is (AuthStore.Phase).</summary>
public enum AccountPhase
{
    /// <summary>Reading the stored session at launch.</summary>
    Restoring,
    SignedOut,
    SignedIn,
}

/// <summary>Why a session ended.</summary>
public enum AccountSessionEnd { SignedOut, Expired }

/// <summary>
/// The signed-in session: the token (in <see cref="IAccountTokenStore"/>), the current user and
/// plan, and every sign-in flow (AuthStore.swift and the plan part of MembershipStore.swift).
///
/// Lives on the UI thread (<see cref="IUiDispatcher"/>), like <c>LocalAgentStore</c>: call it there,
/// and <see cref="PropertyChanged"/> is raised there. Signals from the API client (a refreshed
/// token, a session the server rejected) arrive from any thread and are posted to it.
///
/// The token is kept only in the token store and in the API client's memory. The user and plan
/// (no secrets) are cached in the settings store so an offline launch still shows them.
/// </summary>
public sealed class AccountStore : INotifyPropertyChanged
{
    /// <summary>New accounts are attached to this invitation (AuthStore.defaultInviteCode).</summary>
    public const string DefaultInviteCode = "D1VLAB";
    public const string UserCacheKey = "account.userCache";
    public const string MembershipCacheKey = "account.membershipCache";
    /// <summary>A web sign-in waits this long for its callback.</summary>
    public static readonly TimeSpan OAuthWindow = TimeSpan.FromMinutes(15);
    /// <summary>How often a signed-in app checks whether the token is due for a refresh.</summary>
    public static readonly TimeSpan RefreshCheckInterval = TimeSpan.FromMinutes(30);

    private readonly AccountApiClient _api;
    private readonly IAccountTokenStore _tokens;
    private readonly ISettingsStore _cache;
    private readonly IUiDispatcher _ui;
    private readonly IAccountLog? _log;
    private readonly TimeProvider _time;
    private PendingOAuth? _pending;
    private (BrowserSignIn Request, DateTimeOffset StartedAt)? _browser;
    private ITimer? _refreshTimer;
    private int _membershipGeneration;
    private Task? _membershipLoad;

    private AccountPhase _phase = AccountPhase.Restoring;
    private AccountUser? _user;
    private AccountMembership? _membership;
    private bool _sessionExpired;

    public AccountStore(AccountApiClient api, IAccountTokenStore tokens, ISettingsStore cache, IUiDispatcher ui, IAccountLog? log = null, TimeProvider? time = null)
    {
        _api = api;
        _tokens = tokens;
        _cache = cache;
        _ui = ui;
        _log = log;
        _time = time ?? TimeProvider.System;
        _api.SessionInvalid += () => _ui.Post(ExpireSession);
        _api.TokenRefreshed += OnTokenRefreshed;
    }

    /// <summary>A store that starts signed in (demo mode, screenshots, tests).</summary>
    public static AccountStore SignedIn(AccountApiClient api, AccountUser user, string token, IUiDispatcher ui, AccountMembership? membership = null)
    {
        var store = new AccountStore(api, new MemoryAccountTokenStore(token), new InMemorySettingsStore(), ui);
        api.Token = token;
        store._user = user;
        store._membership = membership;
        store._phase = AccountPhase.SignedIn;
        return store;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>Signed in (on sign-in and on a restored session). On the UI thread.</summary>
    public event Action? SignedInEvent;

    /// <summary>The session ended: signed out here, or expired. On the UI thread, after the state was cleared.</summary>
    public event Action<AccountSessionEnd>? SessionEnded;

    public AccountApiClient Api => _api;

    public AccountPhase Phase { get => _phase; private set => Set(ref _phase, value, nameof(Phase)); }
    public bool IsSignedIn => _phase == AccountPhase.SignedIn;
    public AccountUser? User { get => _user; private set => Set(ref _user, value, nameof(User)); }
    public AccountMembership? Membership { get => _membership; private set => Set(ref _membership, value, nameof(Membership)); }
    public AccountPlan Plan => _membership?.Plan ?? AccountPlan.Free;

    /// <summary>Set when the server rejected the stored session; the sign-in screen says so. Cleared by the next sign-in or sign-out.</summary>
    public bool SessionExpired { get => _sessionExpired; set => Set(ref _sessionExpired, value, nameof(SessionExpired)); }

    /// <summary>A web sign-in is waiting for its callback from the browser.</summary>
    public OAuthProvider? PendingProvider => _pending is { } p && !p.IsExpired(_time.GetUtcNow()) ? p.Provider : null;

    // MARK: Launch

    /// <summary>Restores the stored session: shows the cached user at once, then refreshes it and the plan.</summary>
    public async Task RestoreAsync()
    {
        if (_phase != AccountPhase.Restoring) return;
        string? token = null;
        try { token = AccountApiClient.NormalizedToken(_tokens.Read()); }
        catch (Exception e) { _log.Trace($"account: the stored session could not be read ({e.GetType().Name})"); }
        if (token is null)
        {
            Phase = AccountPhase.SignedOut;
            return;
        }
        _api.Token = token;
        User = AccountUser.FromCacheJson(_cache.Get(UserCacheKey));
        Membership = AccountMembership.FromCacheJson(_cache.Get(MembershipCacheKey));
        Phase = AccountPhase.SignedIn;
        _log.Trace("account: session restored");
        SignedInEvent?.Invoke();
        StartRefreshTimer();
        // Offline or a failure: keep the cached user; a rejected session ends through SessionInvalid.
        try { await RefreshUserAsync(); } catch (AccountApiException) { }
        _ = RefreshMembershipAsync();
        _ = _api.RefreshIfDueAsync();
    }

    // MARK: Sign-in flows

    public Task SendVerificationCodeAsync(string email) => _api.SendVerificationCodeAsync(email.Trim());

    public async Task SignInWithCodeAsync(string email, string code) =>
        await CompleteLoginAsync(await _api.LoginWithCodeAsync(email.Trim(), code.Trim()), "email code");

    public async Task SignInWithPasswordAsync(string email, string password) =>
        await CompleteLoginAsync(await _api.LoginWithPasswordAsync(email.Trim(), password), "password");

    /// <summary>
    /// Starts a web sign-in: returns the page to open in the system browser. The callback
    /// (<c>d1vai://login?app_state=…&amp;code=…</c>) finishes it through <see cref="HandleCallbackAsync"/>,
    /// within <see cref="OAuthWindow"/>. A new start replaces the previous one.
    /// </summary>
    public Uri BeginOAuth(OAuthProvider provider)
    {
        CancelBrowserSignIn();
        var state = Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
        _pending = new PendingOAuth(provider, state, _time.GetUtcNow());
        Raise(nameof(PendingProvider));
        _log.Trace($"account: web sign-in started ({provider.Id()})");
        return _api.OAuthStartUrl(provider, OAuthCallback.RedirectFor(state));
    }

    /// <summary>The "Continue with D1V" the user is finishing in the browser.</summary>
    public BrowserSignIn? PendingBrowserSignIn => _browser is { } b && _time.GetUtcNow() - b.StartedAt <= OAuthWindow ? b.Request : null;

    /// <summary>Starts "Continue with D1V" and returns the page to open. The answer comes back through <see cref="HandleCallbackAsync"/>.</summary>
    public Uri BeginBrowserSignIn()
    {
        CancelOAuth();
        var request = new BrowserSignIn();
        _browser = (request, _time.GetUtcNow());
        Raise(nameof(PendingBrowserSignIn));
        _log.Trace("account: browser sign-in started");
        return request.Url();
    }

    public void CancelBrowserSignIn()
    {
        if (_browser is null) return;
        _browser = null;
        Raise(nameof(PendingBrowserSignIn));
    }

    private async Task<bool> FinishBrowserSignInAsync(Uri url)
    {
        if (PendingBrowserSignIn is not { } request || !request.Matches(url))
        {
            _log.Trace("account: ignored a sign-in callback with no sign-in waiting");
            return false;
        }
        // A second copy of the same link finds nothing to answer.
        CancelBrowserSignIn();
        var code = OAuthCallback.Code(url);
        await CompleteLoginAsync(await _api.AppExchangeAsync(code, request.Verifier), BrowserSignIn.Provider);
        return true;
    }

    /// <summary>The user gave up waiting for the browser.</summary>
    public void CancelOAuth()
    {
        if (_pending is null) return;
        _pending = null;
        Raise(nameof(PendingProvider));
    }

    /// <summary>
    /// Finishes a web sign-in from the <c>d1vai://login</c> callback. False (nothing done) when the
    /// URL is not a login callback, someone is already signed in, or no sign-in started here is
    /// waiting for this callback (missing, expired, or a different <c>app_state</c>): a link from
    /// any web page must not sign the app into another account. Throws when the provider reported
    /// an error or the exchange failed.
    /// </summary>
    public async Task<bool> HandleCallbackAsync(Uri url)
    {
        if (!OAuthCallback.IsLoginCallback(url) || IsSignedIn) return false;
        if (BrowserSignIn.IsCallback(url)) return await FinishBrowserSignInAsync(url);
        var pending = _pending;
        if (pending is null || pending.IsExpired(_time.GetUtcNow()))
        {
            _log.Trace("account: ignored a sign-in callback with no sign-in waiting");
            return false;
        }
        if (!CryptographicOperations.FixedTimeEquals(System.Text.Encoding.UTF8.GetBytes(OAuthCallback.State(url) ?? ""), System.Text.Encoding.UTF8.GetBytes(pending.State)))
        {
            _log.Trace("account: ignored a sign-in callback for another sign-in");
            return false;
        }
        _pending = null;
        Raise(nameof(PendingProvider));
        var provider = OAuthCallback.Provider(url) is { } named && named == pending.Provider ? named : pending.Provider;
        var code = OAuthCallback.Code(url);
        await CompleteLoginAsync(await _api.OAuthExchangeAsync(provider, code), provider.Id());
        return true;
    }

    // MARK: Session

    public async Task RefreshUserAsync()
    {
        var fresh = await _api.UserInfoAsync();
        if (!IsSignedIn) return;
        User = fresh;
        _cache.Set(UserCacheKey, fresh.ToCacheJson());
    }

    /// <summary>Reloads the plan. Concurrent calls share one request; a failure keeps the last plan.</summary>
    public Task RefreshMembershipAsync()
    {
        if (!IsSignedIn) return Task.CompletedTask;
        if (_membershipLoad is { IsCompleted: false } running) return running;
        var generation = _membershipGeneration;
        _membershipLoad = LoadMembershipAsync(generation);
        return _membershipLoad;
    }

    private async Task LoadMembershipAsync(int generation)
    {
        try
        {
            var fresh = await _api.MembershipAsync();
            if (generation != _membershipGeneration || !IsSignedIn) return;
            Membership = fresh;
            _cache.Set(MembershipCacheKey, fresh.ToCacheJson());
        }
        catch (AccountApiException e)
        {
            _log.Trace($"account: plan not refreshed ({e.Kind})");
        }
    }

    /// <summary>The app came back to the foreground or online: refresh the token if due, and the plan.</summary>
    public async Task RefreshOnActivationAsync()
    {
        if (!IsSignedIn) return;
        await _api.RefreshIfDueAsync();
        await RefreshMembershipAsync();
    }

    /// <summary>Signing out only clears local state (and the daemon's default environment, see AccountWorkbenchLink); the server keeps no session to revoke from here.</summary>
    public void SignOut()
    {
        var wasSignedIn = IsSignedIn;
        ClearSession();
        SessionExpired = false;
        _log.Trace("account: signed out");
        if (wasSignedIn) SessionEnded?.Invoke(AccountSessionEnd.SignedOut);
    }

    private async Task CompleteLoginAsync(string rawToken, string method)
    {
        var token = AccountApiClient.NormalizedToken(rawToken) ?? throw new AccountApiException(AccountErrorKind.Decoding, "Empty token");
        _api.Token = token;
        try
        {
            var fresh = await _api.UserInfoAsync();
            if (!fresh.HasReferralCode)
            {
                // New accounts are attached to the default invitation. Best effort: never blocks sign-in.
                try
                {
                    await _api.AcceptInvitationAsync(DefaultInviteCode);
                    try { fresh = await _api.UserInfoAsync(); } catch (AccountApiException) { }
                }
                catch (AccountApiException) { }
            }
            _tokens.Write(token);
            User = fresh;
            _cache.Set(UserCacheKey, fresh.ToCacheJson());
            SessionExpired = false;
            Phase = AccountPhase.SignedIn;
            _log.Trace($"account: signed in ({method})");
            SignedInEvent?.Invoke();
            StartRefreshTimer();
            _ = RefreshMembershipAsync();
        }
        catch (Exception)
        {
            if (!IsSignedIn) _api.Token = null;
            throw;
        }
    }

    private void ExpireSession()
    {
        if (!IsSignedIn) return;
        ClearSession();
        SessionExpired = true;
        _log.Trace("account: session expired");
        SessionEnded?.Invoke(AccountSessionEnd.Expired);
    }

    private void ClearSession()
    {
        _api.Token = null;
        try { _tokens.Delete(); } catch (Exception e) { _log.Trace($"account: the stored session could not be removed ({e.GetType().Name})"); }
        _cache.Set(UserCacheKey, null);
        _cache.Set(MembershipCacheKey, null);
        _membershipGeneration++;
        _membershipLoad = null;
        _browser = null;
        _pending = null;
        _refreshTimer?.Dispose();
        _refreshTimer = null;
        User = null;
        Membership = null;
        Phase = AccountPhase.SignedOut;
    }

    private void OnTokenRefreshed(string token)
    {
        // Any thread. Stored only while that token is still the session's.
        _ui.Post(() =>
        {
            if (!IsSignedIn || _api.Token != token) return;
            try { _tokens.Write(token); }
            catch (Exception e) { _log.Trace($"account: the refreshed session could not be stored ({e.GetType().Name})"); }
        });
    }

    private void StartRefreshTimer()
    {
        _refreshTimer?.Dispose();
        _refreshTimer = _time.CreateTimer(_ => _ = _api.RefreshIfDueAsync(), null, RefreshCheckInterval, RefreshCheckInterval);
    }

    private void Set<T>(ref T field, T value, string name)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        Raise(name);
        if (name == nameof(Phase)) Raise(nameof(IsSignedIn));
        if (name == nameof(Membership)) Raise(nameof(Plan));
    }

    private void Raise(string name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    private sealed record PendingOAuth(OAuthProvider Provider, string State, DateTimeOffset StartedAt)
    {
        public bool IsExpired(DateTimeOffset now) => now - StartedAt > OAuthWindow;
        public override string ToString() => $"PendingOAuth({Provider})";
    }

    public override string ToString() => $"AccountStore({Phase})";
}
