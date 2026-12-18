using System.Globalization;
using D1V.Core.Account;
using D1V.Workbench.Onboarding;

namespace D1V.Workbench.Settings;

/// <summary>A labelled line of Settings → Account.</summary>
public sealed record AccountLine(string Label, string Value, double? Fraction = null);

/// <summary>
/// Settings → Account without UI (GeneralSettingsView's account section and Plan &amp; Usage on the
/// Mac): who is signed in, the plan and where it comes from, usage, Manage on d1v.ai, Sign Out.
/// Signed out: says so and offers Sign In.
/// </summary>
public sealed class AccountSettingsModel(EntryModel entry)
{
    public static readonly Uri ManageUrl = new("https://www.d1v.ai/settings");
    public static readonly Uri PricingUrl = new("https://www.d1v.ai/pricing");

    public bool IsSignedIn => entry.IsSignedIn;
    public bool IsOnline => entry.IsOnline;
    public AccountSummary Summary => entry.Summary;
    public AccountMembership? Membership => entry.Account?.Membership;

    /// <summary>"Subscription · until 1 Jan 2027", "Granted by D1V", "Free plan".</summary>
    public string? PlanSource
    {
        get
        {
            if (Membership is not { } m) return null;
            var source = m.Source switch
            {
                "subscription" => AccountStrings.T("Acct_SourceSubscription"),
                "grant" => AccountStrings.T("Acct_SourceGrant"),
                _ => AccountStrings.T("Acct_SourceFree"),
            };
            return Day(m.ExpiresAt) is { } until ? $"{source} · {AccountStrings.TF("Acct_Until", until)}" : source;
        }
    }

    /// <summary>Projects and cloud workspace hours, with how full each is.</summary>
    public IReadOnlyList<AccountLine> Usage
    {
        get
        {
            if (Membership is not { } m) return [];
            var lines = new List<AccountLine>();
            if (m.MaxProjects > 0)
                lines.Add(new AccountLine(AccountStrings.T("Acct_Projects"), AccountStrings.TF("Acct_ProjectsUsage", m.Projects, m.MaxProjects),
                    Math.Clamp((double)m.Projects / m.MaxProjects, 0, 1)));
            if (m.WorkspaceHoursLimit is { } limit)
                lines.Add(new AccountLine(AccountStrings.T("Acct_WorkspaceHours"),
                    AccountStrings.TF("Acct_HoursUsage", Hours(m.WorkspaceHoursUsed), Hours(limit)), limit > 0 ? Math.Clamp(m.WorkspaceHoursUsed / limit, 0, 1) : 1));
            else
                lines.Add(new AccountLine(AccountStrings.T("Acct_WorkspaceHours"), AccountStrings.T("Acct_HoursUnlimited")));
            return lines;
        }
    }

    public string? HostedModelsNote => entry.HostedModels == HostedModels.Available ? AccountStrings.T("Acct_ModelsReady") : entry.HostedModelsNote;

    public void SignOut() => entry.SignOut();

    /// <summary>Back to the sign-in screen (it covers the window).</summary>
    public void SignIn() => entry.LeaveLocalOnly();

    public Task RefreshAsync() => entry.Account?.RefreshMembershipAsync() ?? Task.CompletedTask;

    private static string Hours(double hours) => hours.ToString(hours % 1 == 0 ? "0" : "0.#", CultureInfo.CurrentCulture);

    private static string? Day(string? iso) =>
        DateTimeOffset.TryParse(iso, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date) ? date.ToLocalTime().ToString("d", CultureInfo.CurrentCulture) : null;
}
