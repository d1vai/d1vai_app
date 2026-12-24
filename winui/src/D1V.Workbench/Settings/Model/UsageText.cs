using System.Globalization;
using D1V.Core.Protocol;
using D1V.Workbench.Common;

namespace D1V.Workbench.Settings;

/// <summary>The daemon's account names and limit labels ("default", "5h", "Claude and GPT") in the user's language.</summary>
public static class UsageText
{
    public static string Account(string account) => account == "default" ? ViewStrings.T("AgentDefault") : account;

    public static string Group(string group) => group == "Claude and GPT" ? ViewStrings.T("Agent_GroupClaudeGpt") : group;

    private static string Hours(int count) => ViewStrings.TF("Agent_Hours", count);

    private static string Days(int count) => ViewStrings.TF("Agent_Days", count);

    /// <summary>"5 hours", "7 days"; a label of another shape is left as the provider wrote it.</summary>
    public static string Period(string label)
    {
        var text = label.Trim().ToLowerInvariant();
        if (text is "5-hour" or "five_hour") return Hours(5);
        if (text is "weekly" or "week") return Days(7);
        if (text.Length >= 2 && int.TryParse(text[..^1], NumberStyles.None, CultureInfo.InvariantCulture, out var count))
        {
            if (text[^1] == 'h') return Hours(count);
            if (text[^1] == 'd') return count == 1 ? Hours(24) : Days(count);
        }
        return label;
    }

    /// <summary>The name of a limit, with its group of models where the agent has several.</summary>
    public static string Window(LocalAgentUsage.Window window)
    {
        if (window.Label is "AI" or "credits") return AgentText.WindowTitle(window);
        var period = Period(window.Label);
        return window.Group is { } group ? $"{Group(group)} \u00B7 {period}" : period;
    }

    /// <summary>One line per group of models, when there is more than one.</summary>
    public static string[] GroupLines(LocalAgentUsage.Provider agent)
    {
        var groups = agent.Windows.Select(w => w.Group).OfType<string>().Distinct().ToArray();
        if (groups.Length <= 1) return [];
        return groups.Select(g => Group(g) + "  " + string.Join(" \u00B7 ",
            agent.Windows.Where(w => w.Group == g).Select(w => $"{Period(w.Label)} {w.Percent}"))).ToArray();
    }
}
