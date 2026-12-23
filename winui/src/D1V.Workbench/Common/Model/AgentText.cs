using System.Globalization;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Workbench.Common;

/// <summary>What the usage views say about an agent (the Text properties of AgentUsage.swift).</summary>
public static class AgentText
{
    /// <summary>Under the agent's name when it has no limits to show.</summary>
    public static string Detail(LocalAgentUsage.Provider agent)
    {
        if (!agent.IsSignedIn) return ViewStrings.T(agent.ReasonKey);
        var names = agent.ConnectedNames;
        return names.Length == 0 ? ViewStrings.T("Agent_SignedIn")
            : ViewStrings.TF("Agent_SignedInWith", string.Join(L.Language == L.SimplifiedChinese ? "\u3001" : ", ", names));
    }

    public static string SignInTitle(LocalAgentUsage.Provider agent) => ViewStrings.T(
        !agent.IsInstalled ? "Agent_InstallSignIn" : agent.NeedsNewLogin ? "Agent_SignInAgain" : "Agent_SignIn");

    public static string WindowTitle(LocalAgentUsage.Window window) => window.Label switch
    {
        "AI" => ViewStrings.T("Agent_Premium"),
        "credits" => ViewStrings.T("Agent_Credits"),
        _ => window.Title,
    };

    public static string? CreditsLeft(LocalAgentUsage.Window window) =>
        window is { Left: { } left, Total: { } total }
            ? ViewStrings.TF("Agent_CreditsLeft", Math.Floor(left).ToString("N0", CultureInfo.CurrentCulture), total.ToString("N0", CultureInfo.CurrentCulture))
            : null;

    public static string Week(LocalAgentUsage.WeekUsage week)
    {
        var count = Compact(week.Tokens);
        return week.Cost < 0.01 ? ViewStrings.TF("Agent_Week", count)
            : ViewStrings.TF("Agent_WeekCost", count, "$" + week.Cost.ToString("N2", CultureInfo.CurrentCulture));
    }

    private static string Compact(double tokens) => tokens switch
    {
        >= 1e9 => (tokens / 1e9).ToString("0.##", CultureInfo.CurrentCulture) + "B",
        >= 1e6 => (tokens / 1e6).ToString("0.##", CultureInfo.CurrentCulture) + "M",
        >= 1e3 => (tokens / 1e3).ToString("0.#", CultureInfo.CurrentCulture) + "K",
        _ => tokens.ToString("0", CultureInfo.CurrentCulture),
    };
}
