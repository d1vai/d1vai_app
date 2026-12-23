using System.ComponentModel;
using D1V.Core.Account;

namespace D1V.Workbench.Onboarding;

/// <summary>The sidebar's account row (accountFooter / LocalOnlyFooter in RootView.swift).</summary>
public sealed record AccountSummary(bool IsSignedIn, string Title, string Subtitle, string? PlanBadge, string Initials, string? PictureUrl)
{
    public static AccountSummary Make(AccountUser? user, AccountMembership? membership, bool signedIn)
    {
        if (!signedIn || user is null)
            return signedIn
                ? new AccountSummary(true, AccountStrings.T("Acct_Account"), "", membership?.Plan.DisplayName(), "D", null)
                : new AccountSummary(false, AccountStrings.T("Acct_NotSignedIn"), AccountStrings.T("Acct_LocalModelsOnly"), null, "", null);
        var subtitle = user.Email is { Length: > 0 } email && email != user.DisplayName ? email : "";
        return new AccountSummary(true, user.DisplayName, subtitle, (membership?.Plan ?? AccountPlan.Free).DisplayName(), user.Initials,
            Uri.TryCreate(user.Picture, UriKind.Absolute, out var picture) && picture.Scheme == Uri.UriSchemeHttps ? picture.AbsoluteUri : null);
    }

    /// <summary>What a screen reader says: "Avery, Build plan" or "Not signed in, Local and LAN models only".</summary>
    public string AccessibleText => PlanBadge is null ? $"{Title}, {Subtitle}" : $"{Title}, {PlanBadge}";
}

/// <summary>Where the sign-in screen is (LoginView.swift with its sheets, inline on Windows).</summary>
public enum SignInStep
{
    /// <summary>Continue with D1V, Apple, Google, Other Sign-In Options, and the local-only offer.</summary>
    Choose,
    /// <summary>Email, GitHub, Microsoft.</summary>
    OtherOptions,
    /// <summary>The address; Continue emails a code.</summary>
    Email,
    /// <summary>The code we emailed.</summary>
    Code,
    /// <summary>Address and password instead of a code.</summary>
    Password,
    /// <summary>A web sign-in is open in the browser; waiting for <c>d1vai://login</c>.</summary>
    Browser,
}

/// <summary>
/// The sign-in screen without UI (LoginView.swift and EmailSignInSheet.swift): the steps, field
/// validation, the resend countdown, the busy state and the error to show. The password is held
/// only while its field shows; it is cleared after each attempt and when leaving the step.
/// </summary>
public sealed class SignInModel : INotifyPropertyChanged
{
    public static readonly TimeSpan ResendDelay = TimeSpan.FromSeconds(60);

    private readonly AccountStore _account;
    private readonly Func<Uri, bool> _openBrowser;
    private readonly TimeProvider _time;
    private SignInStep _step = SignInStep.Choose;
    private string _email = "";
    private string _code = "";
    private string _password = "";
    private bool _isWorking;
    private string? _error;
    private DateTimeOffset? _resendAvailableAt;
    private OAuthProvider? _browserProvider;

    /// <param name="openBrowser">Opens a web sign-in page in the system browser; false when nothing opened.</param>
    public SignInModel(AccountStore account, Func<Uri, bool> openBrowser, TimeProvider? time = null)
    {
        _account = account;
        _openBrowser = openBrowser;
        _time = time ?? TimeProvider.System;
        _account.PropertyChanged += (_, e) =>
        {
            // A callback finished (or the browser sign-in was cancelled elsewhere).
            if (e.PropertyName is nameof(AccountStore.PendingProvider) or nameof(AccountStore.PendingBrowserSignIn)
                && _step == SignInStep.Browser && !IsWaiting) Show(SignInStep.Choose);
            if (e.PropertyName is nameof(AccountStore.Phase) && _account.IsSignedIn) Reset();
        };
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The providers behind "Other Sign-In Options", after email (Apple and Google have their own buttons, as on the Mac).</summary>
    public static readonly IReadOnlyList<OAuthProvider> OtherProviders = [OAuthProvider.GitHub, OAuthProvider.Microsoft];

    public SignInStep Step => _step;
    public bool IsWorking => _isWorking;
    /// <summary>The message of the last failure, or null.</summary>
    public string? Error { get => _error; private set => Set(ref _error, value); }
    public OAuthProvider? BrowserProvider => _browserProvider;
    /// <summary>Whether the browser still owes an answer.</summary>
    private bool IsWaiting => _account.PendingProvider is not null || _account.PendingBrowserSignIn is not null;

    public string Email { get => _email; set => Set(ref _email, value ?? ""); }
    public string Code { get => _code; set => Set(ref _code, value ?? ""); }
    /// <summary>Held only while the password step shows. Never logged.</summary>
    public string Password { get => _password; set => Set(ref _password, value ?? ""); }

    public string TrimmedEmail => _email.Trim();

    public bool IsEmailValid
    {
        get
        {
            var parts = TrimmedEmail.Split('@');
            return parts.Length == 2 && parts[0].Length > 0 && parts[1].Contains('.') && !parts[1].EndsWith('.') && !parts[1].StartsWith('.');
        }
    }

    public bool CanSendCode => IsEmailValid && !_isWorking;

    public bool CanSubmit => !_isWorking && IsEmailValid && _step switch
    {
        SignInStep.Code => _code.Trim().Length >= 4,
        SignInStep.Password => _password.Length > 0,
        _ => false,
    };

    /// <summary>Seconds until Resend is offered again; 0 when it is.</summary>
    public int ResendSeconds => _resendAvailableAt is { } at ? Math.Max(0, (int)Math.Ceiling((at - _time.GetUtcNow()).TotalSeconds)) : 0;

    public void Show(SignInStep step)
    {
        if (step != SignInStep.Password) _password = "";
        if (step != SignInStep.Browser && _step == SignInStep.Browser)
        {
            _browserProvider = null;
            // Set the step first: cancelling raises a change that asks which step shows.
            _step = step;
            _account.CancelOAuth();
            _account.CancelBrowserSignIn();
        }
        _step = step;
        Error = null;
        Raise();
    }

    /// <summary>Back to the first step, forgetting the fields (after sign-in, or Cancel).</summary>
    public void Reset()
    {
        _email = "";
        _code = "";
        _password = "";
        _resendAvailableAt = null;
        _browserProvider = null;
        _step = SignInStep.Choose;
        _error = null;
        Raise();
    }

    /// <summary>Continue on the address step, and Resend: emails a code and shows the code step.</summary>
    public Task SendCodeAsync()
    {
        if (!IsEmailValid) return Task.CompletedTask;
        var email = TrimmedEmail;
        return RunAsync(async () =>
        {
            await _account.SendVerificationCodeAsync(email);
            _code = "";
            _resendAvailableAt = _time.GetUtcNow() + ResendDelay;
            _step = SignInStep.Code;
        });
    }

    /// <summary>Sign In on the code or password step.</summary>
    public Task SubmitAsync()
    {
        if (!CanSubmit) return Task.CompletedTask;
        var email = TrimmedEmail;
        if (_step == SignInStep.Code)
        {
            var code = _code.Trim();
            return RunAsync(() => _account.SignInWithCodeAsync(email, code));
        }
        var password = _password;
        return RunAsync(async () =>
        {
            try { await _account.SignInWithPasswordAsync(email, password); }
            finally { _password = ""; }
        });
    }

    /// <summary>Continue with Apple / Google / GitHub / Microsoft: opens the browser and waits for the callback.</summary>
    public void StartWebSignIn(OAuthProvider provider)
    {
        if (_isWorking) return;
        Error = null;
        var url = _account.BeginOAuth(provider);
        if (!_openBrowser(url))
        {
            _account.CancelOAuth();
            Error = AccountStrings.T("Acct_BrowserFailed");
            return;
        }
        _browserProvider = provider;
        _step = SignInStep.Browser;
        Raise();
    }

    /// <summary>"Continue with D1V": the user's own browser, where they may already be signed in to d1v.ai. Also opens the page again.</summary>
    public void StartBrowserSignIn()
    {
        if (_isWorking) return;
        Error = null;
        // While already waiting, the new request replaces the old one without leaving the step.
        _step = SignInStep.Choose;
        var url = _account.BeginBrowserSignIn();
        if (!_openBrowser(url))
        {
            _account.CancelBrowserSignIn();
            Error = AccountStrings.T("Acct_BrowserFailed");
        }
        else
        {
            _browserProvider = null;
            _step = SignInStep.Browser;
        }
        Raise();
    }

    /// <summary>A <c>d1vai://login</c> callback arrived (from the app's activation). Shows its error, if any.</summary>
    public async Task<bool> HandleCallbackAsync(Uri url)
    {
        if (!OAuthCallback.IsLoginCallback(url)) return false;
        var handled = false;
        await RunAsync(async () => handled = await _account.HandleCallbackAsync(url));
        if (!handled && _step == SignInStep.Browser && !IsWaiting && Error is not null) _step = SignInStep.Choose;
        Raise();
        return handled;
    }

    private async Task RunAsync(Func<Task> operation)
    {
        if (_isWorking) return;
        _isWorking = true;
        Error = null;
        Raise();
        try
        {
            await operation();
        }
        catch (Exception e)
        {
            var api = AccountApiException.From(e);
            if (!api.IsCancelled) Error = AccountStrings.Message(api);
        }
        finally
        {
            _isWorking = false;
            Raise();
        }
    }

    private void Set<T>(ref T field, T value)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        Raise();
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}
