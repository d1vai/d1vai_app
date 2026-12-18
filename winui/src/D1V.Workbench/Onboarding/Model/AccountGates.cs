using D1V.Core.Account;
using D1V.Workbench.Common;

namespace D1V.Workbench.Onboarding;

/// <summary>Whether D1V's own models (PAI through the account) can be used, and if not, why.</summary>
public enum HostedModels
{
    /// <summary>Signed in and online: the daemon gets this PC's default project.</summary>
    Available,
    /// <summary>Not signed in (local-only, or never signed in).</summary>
    NeedsSignIn,
    /// <summary>The session expired; signing in again brings them back.</summary>
    SessionExpired,
    /// <summary>No connection: D1V models are in the cloud. Local and LAN models keep working.</summary>
    Offline,
}

/// <summary>What the window shows and allows for one combination of account, choice and connection.</summary>
public sealed record EntryState(EntryPhase Phase, CloudAvailability Cloud, HostedModels Models, bool ShowsExpiredNotice, bool ShowsOfflineNotice, bool CanStartSignIn);

/// <summary>
/// The gating rules of RootView.swift and RequiresOnline.swift, as one pure function so the
/// whole matrix is tested: signed in → workbench; signed out → the sign-in screen unless the
/// local workbench without an account was chosen; restoring counts as signed out (the stored
/// session is read synchronously at launch, so it never shows). Offline never closes the
/// workbench: the local agent and LAN models work without the internet.
/// </summary>
public static class AccountGates
{
    public static EntryState Evaluate(AccountPhase phase, bool sessionExpired, bool localOnlyChosen, bool online)
    {
        var signedIn = phase == AccountPhase.SignedIn;
        var entryPhase = signedIn || localOnlyChosen ? EntryPhase.Workbench : EntryPhase.SignIn;
        var models = !online ? HostedModels.Offline
            : signedIn ? HostedModels.Available
            : sessionExpired ? HostedModels.SessionExpired
            : HostedModels.NeedsSignIn;
        return new EntryState(
            entryPhase,
            OnlineGates.Availability(online, signedIn),
            models,
            ShowsExpiredNotice: !signedIn && sessionExpired,
            ShowsOfflineNotice: !online && !signedIn,
            CanStartSignIn: online && !signedIn);
    }

    /// <summary>The explanation under the model picker, or null when D1V models are there.</summary>
    public static string? ModelsNote(HostedModels models) => models switch
    {
        HostedModels.NeedsSignIn => AccountStrings.T("Acct_ModelsSignIn"),
        HostedModels.SessionExpired => AccountStrings.T("Acct_ModelsExpired"),
        HostedModels.Offline => AccountStrings.T("Acct_ModelsOffline"),
        _ => null,
    };
}
