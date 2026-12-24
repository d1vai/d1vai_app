using System.Globalization;
using D1V.Core.Localization;

namespace D1V.Core.Environments;

/// <summary>
/// The services of a D1V project environment (DevEnvironmentService.swift): all on by default,
/// and "Sign in with d1v" is an add-on that needs at least one other service.
/// </summary>
public enum EnvironmentService { Pai, Storage, Payments, Database, EmailLogin, D1vLogin }

public static class EnvironmentServices
{
    /// <summary>Every service, in the order the form shows them.</summary>
    public static IReadOnlyList<EnvironmentService> All { get; } = Enum.GetValues<EnvironmentService>();

    /// <summary>The server's name of the service (also searched by the form).</summary>
    public static string WireId(this EnvironmentService service) => service switch
    {
        EnvironmentService.Pai => "newapi",
        EnvironmentService.Storage => "storage",
        EnvironmentService.Payments => "pay",
        EnvironmentService.Database => "database",
        EnvironmentService.EmailLogin => "resend",
        _ => "d1v_login",
    };

    public static string Title(this EnvironmentService service) => service switch
    {
        EnvironmentService.Pai => L.T("D1V PAI"),
        EnvironmentService.Storage => L.T("Storage"),
        EnvironmentService.Payments => L.T("Payments"),
        EnvironmentService.Database => L.T("Database"),
        EnvironmentService.EmailLogin => L.T("Email Login"),
        _ => L.T("Sign in with d1v"),
    };

    public static string Detail(this EnvironmentService service) => service switch
    {
        EnvironmentService.Pai => L.T("OpenAI-compatible models and a project-scoped API key"),
        EnvironmentService.Storage => L.T("Project storage credentials and public file URLs"),
        EnvironmentService.Payments => L.T("Checkout API access and a starter pricing product"),
        EnvironmentService.Database => L.T("Dedicated Postgres database and connection credentials"),
        EnvironmentService.EmailLogin => L.T("Resend API key for email sign-in and transactional email"),
        _ => L.T("OAuth client so app users can sign in with their d1v account"),
    };

    /// <summary>True when <paramref name="query"/> is empty or every word of it is in the title, description or id.</summary>
    public static bool Matches(this EnvironmentService service, string query) =>
        TextSearch.Matches($"{service.Title()} {service.Detail()} {service.WireId()}", query);

    public static IReadOnlyList<EnvironmentService> Matching(string query) => All.Where(s => s.Matches(query)).ToList();

    /// <summary>True when the selection can be created: at least one service besides "Sign in with d1v".</summary>
    public static bool IsValid(IReadOnlySet<EnvironmentService> selection) => selection.Any(s => s != EnvironmentService.D1vLogin);

    /// <summary>Whether <paramref name="service"/> may be turned off: the last core service stays on.</summary>
    public static bool CanDeselect(EnvironmentService service, IReadOnlySet<EnvironmentService> selection)
    {
        if (service == EnvironmentService.D1vLogin || !selection.Contains(service)) return true;
        return selection.Count(s => s != EnvironmentService.D1vLogin) > 1;
    }
}

/// <summary>Word search that ignores case and diacritics.</summary>
internal static class TextSearch
{
    public static bool Matches(string haystack, string query) =>
        query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).All(word =>
            CultureInfo.InvariantCulture.CompareInfo.IndexOf(haystack, word, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0);
}
