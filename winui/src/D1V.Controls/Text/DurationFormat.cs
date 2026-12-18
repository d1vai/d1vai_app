namespace D1V.Controls.Text;

/// <summary>
/// Compact durations as the Mac app shows them: "42s", "3m 05s", "1h 02m", and in Simplified
/// Chinese "42 秒", "3 分 05 秒", "1 小时 02 分" (the formats of D1V.Core's <c>LocalDurationFormat</c>).
/// </summary>
public static class DurationFormat
{
    /// <summary>
    /// The language of the formats ("en-US", "zh-Hans"); null follows the current UI culture.
    /// <see cref="D1V.Controls.Strings"/> keeps it in step with the controls' language.
    /// </summary>
    public static string? Language { get; set; }

    private static bool IsChinese
    {
        get
        {
            var language = (Language ?? System.Globalization.CultureInfo.CurrentUICulture.Name).ToLowerInvariant();
            return language.StartsWith("zh", StringComparison.Ordinal) && !language.Contains("hant") && !language.EndsWith("-tw") && !language.EndsWith("-hk");
        }
    }

    /// <summary><paramref name="duration"/> as a compact duration, rounded down to the second (or minute past an hour).</summary>
    public static string Compact(TimeSpan duration)
    {
        var seconds = Math.Max(0L, (long)Math.Floor(duration.TotalSeconds));
        var zh = IsChinese;
        if (seconds < 60) return zh ? $"{seconds} 秒" : $"{seconds}s";
        if (seconds < 3600) return zh ? $"{seconds / 60} 分 {seconds % 60:00} 秒" : $"{seconds / 60}m {seconds % 60:00}s";
        return zh ? $"{seconds / 3600} 小时 {(seconds % 3600) / 60:00} 分" : $"{seconds / 3600}h {(seconds % 3600) / 60:00}m";
    }

    /// <summary>The compact duration when it is a second or more, else null (not worth showing).</summary>
    public static string? Shown(TimeSpan? duration) =>
        duration is { } d && d.TotalMilliseconds >= 1000 ? Compact(d) : null;

    private static readonly Dictionary<string, string> RelativeEnglish = new()
    {
        ["JustNow"] = "just now", ["MinuteAgo"] = "{0} minute ago", ["MinutesAgo"] = "{0} minutes ago",
        ["HourAgo"] = "{0} hour ago", ["HoursAgo"] = "{0} hours ago", ["DayAgo"] = "{0} day ago", ["DaysAgo"] = "{0} days ago",
    };

    /// <summary>
    /// A relative time like "3 hours ago" for action bars. <paramref name="localize"/> maps the keys
    /// JustNow, MinuteAgo, MinutesAgo, HourAgo, HoursAgo, DayAgo, DaysAgo to format strings.
    /// </summary>
    public static string Relative(DateTimeOffset time, DateTimeOffset now, Func<string, string>? localize = null)
    {
        var l = localize ?? (key => RelativeEnglish[key]);
        var delta = now - time;
        if (delta.TotalSeconds < 60) return l("JustNow");
        if (delta.TotalMinutes < 60)
        {
            var m = (int)delta.TotalMinutes;
            return string.Format(l(m == 1 ? "MinuteAgo" : "MinutesAgo"), m);
        }
        if (delta.TotalHours < 24)
        {
            var h = (int)delta.TotalHours;
            return string.Format(l(h == 1 ? "HourAgo" : "HoursAgo"), h);
        }
        var d = (int)delta.TotalDays;
        return string.Format(l(d == 1 ? "DayAgo" : "DaysAgo"), d);
    }
}
