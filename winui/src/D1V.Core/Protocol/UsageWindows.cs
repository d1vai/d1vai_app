using System.Globalization;

namespace D1V.Core.Protocol;

public static class UsageWindows
{
    /// <summary>Equal channel weights. Prefer the weekly quota and cap longer fixed periods at one entry.</summary>
    public static (double? FiveHours, double? Weekly) Average(IEnumerable<LocalAgentUsage.Provider> providers)
    {
        var shortValues = new List<double>();
        var weeklyValues = new List<double>();
        foreach (var provider in providers)
        {
            var windows = provider.Windows
                .Where(w => double.IsFinite(w.Used) && w.Used is >= 0 and <= 100)
                .Select(w => (Hours: Hours(w.Label), w.Used))
                .ToArray();
            if (windows.FirstOrDefault(w => w.Hours == 5) is { Hours: 5 } shortWindow)
                shortValues.Add(shortWindow.Used);
            var weekly = windows.Where(w => w.Hours >= 168).OrderBy(w => w.Hours).FirstOrDefault();
            if (weekly.Hours >= 168) weeklyValues.Add(weekly.Used);
        }
        return (shortValues.Count == 0 ? null : shortValues.Average(),
            weeklyValues.Count == 0 ? null : weeklyValues.Average());
    }

    private static double Hours(string raw)
    {
        var label = raw.Trim().ToLowerInvariant();
        if (label is "5-hour" or "five_hour") return 5;
        if (label is "weekly" or "week") return 168;
        if (label.Length < 2 || !double.TryParse(label[..^1], NumberStyles.None, CultureInfo.InvariantCulture, out var duration))
            return 0;
        return label[^1] switch { 'h' => duration, 'd' => duration * 24, _ => 0 };
    }
}
