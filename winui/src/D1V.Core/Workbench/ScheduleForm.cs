using System.Globalization;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Workbench;

// SchedulesView.swift without UI: the words of a scheduled task and the form's values.

public static class ScheduleText
{
    private static CultureInfo Culture => CultureInfo.GetCultureInfo(L.IsChinese ? "zh-CN" : "en-US");

    public static string Time(long milliseconds) =>
        DateTimeOffset.FromUnixTimeMilliseconds(milliseconds).ToLocalTime().ToString("g", Culture);

    /// <summary>A weekday as the daemon counts it: 1 is Monday, 7 is Sunday.</summary>
    public static string Weekday(int day) => Culture.DateTimeFormat.GetAbbreviatedDayName((DayOfWeek)(day % 7));

    public static string Rule(LocalScheduleRule rule)
    {
        switch (rule)
        {
            case LocalScheduleRule.Once once: return Time(once.At);
            case LocalScheduleRule.Every every:
                return every.Minutes % 60 == 0 ? L.T("Every {0} hours", every.Minutes / 60) : L.T("Every {0} minutes", every.Minutes);
            case LocalScheduleRule.Daily daily:
                var time = $"{daily.Hour:00}:{daily.Minute:00}";
                return daily.Weekdays.IsEmpty ? L.T("Every day at {0}", time)
                    : L.JoinList(daily.Weekdays.Order().Select(Weekday).ToList()) + " " + time;
            case LocalScheduleRule.Other other: return other.Kind;
            default: return "";
        }
    }

    public static string Preset(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => L.T("Read only"),
        LocalPermissionPreset.AcceptEdits => L.T("Can edit files"),
        LocalPermissionPreset.FullAccess => L.T("Full access"),
        _ => preset.ToString(),
    };

    public static string Run(LocalScheduleRun run)
    {
        var status = run.Status switch
        {
            LocalScheduleRunStatus.Running => L.T("Running"),
            LocalScheduleRunStatus.Succeeded => L.T("Succeeded"),
            LocalScheduleRunStatus.Failed => L.T("Failed"),
            LocalScheduleRunStatus.Skipped => L.T("Skipped, still running"),
            _ => L.T("Unknown"),
        };
        return run.Denied > 0 ? status + " · " + L.T("{0} refused", run.Denied) : status;
    }

    private static readonly Dictionary<string, string> Agents = new(StringComparer.Ordinal)
    {
        ["claude"] = "Claude Code", ["codex"] = "Codex", ["copilot"] = "GitHub Copilot", ["codebuddy"] = "CodeBuddy", ["opencode"] = "OpenCode",
        ["antigravity"] = "Antigravity", ["zcode"] = "ZCode", ["minimax"] = "MiniMax Code", ["deepseek"] = "DeepSeek",
    };

    /// <summary>Installed agents are stored as <c>agent:&lt;id&gt;</c>; their names are shown.</summary>
    public static string ProviderName(string id)
    {
        if (!id.StartsWith("agent:", StringComparison.Ordinal)) return id;
        var agent = id["agent:".Length..];
        return Agents.GetValueOrDefault(agent, agent);
    }
}

/// <summary>An engine, provider and model a scheduled task can run with.</summary>
public sealed record ScheduleModelChoice(LocalEngine Engine, string? Provider, string Model)
{
    public string Title => string.Join(" · ", new[]
    {
        Engine == LocalEngine.Native ? null : Engine == LocalEngine.ClaudeCode ? "Claude Code" : Engine.ToString(),
        Provider is { } p && !p.StartsWith("prov_", StringComparison.Ordinal) ? ScheduleText.ProviderName(p) : null, Model,
    }.Where(s => !string.IsNullOrEmpty(s)));

    /// <summary>The task's own choice first, then what sessions used, newest first.</summary>
    public static IReadOnlyList<ScheduleModelChoice> Choices(LocalScheduleSpec spec, IEnumerable<LocalSessionInfo> sessions)
    {
        var own = spec.Model is { } model ? new[] { new ScheduleModelChoice(spec.Engine, spec.Provider, model) } : [];
        return own.Concat(sessions.OrderByDescending(s => s.UpdatedAt).Where(s => s.Model.Length > 0)
            .Select(s => new ScheduleModelChoice(s.Engine, s.Provider, s.Model))).Distinct().ToList();
    }
}

public enum ScheduleKind { Daily, Every, Once }

/// <summary>The values of the form, and the spec they make.</summary>
public sealed class ScheduleDraft
{
    public const int MinMinutes = 5;
    public const int MaxMinutes = 10_080;

    private readonly LocalScheduleSpec _spec;

    public ScheduleDraft(LocalScheduleSpec spec, DateTimeOffset now)
    {
        _spec = spec;
        Name = spec.Name;
        Prompt = spec.Prompt;
        Cwd = spec.Cwd;
        Preset = spec.Preset;
        Model = spec.Model is { } model ? new ScheduleModelChoice(spec.Engine, spec.Provider, model) : null;
        Date = now.AddHours(1);
        switch (spec.Rule)
        {
            case LocalScheduleRule.Once once:
                Kind = ScheduleKind.Once;
                Date = DateTimeOffset.FromUnixTimeMilliseconds(once.At).ToLocalTime();
                break;
            case LocalScheduleRule.Every every:
                Kind = ScheduleKind.Every;
                Minutes = every.Minutes;
                break;
            case LocalScheduleRule.Daily daily:
                TimeOfDay = new TimeSpan(daily.Hour, daily.Minute, 0);
                Weekdays.UnionWith(daily.Weekdays);
                break;
        }
    }

    public string Name { get; set; }
    public string Prompt { get; set; }
    public string Cwd { get; set; }
    public LocalPermissionPreset Preset { get; set; }
    public ScheduleModelChoice? Model { get; set; }
    public ScheduleKind Kind { get; set; } = ScheduleKind.Daily;
    public TimeSpan TimeOfDay { get; set; } = new(9, 0, 0);
    public DateTimeOffset Date { get; set; }
    public int Minutes { get; set; } = 60;
    public HashSet<int> Weekdays { get; } = [];
    public bool IsNew => _spec.Id is null;

    public bool CanSave => Name.Trim().Length > 0 && Prompt.Trim().Length > 0 && Cwd.Length > 0;

    public LocalScheduleSpec Spec()
    {
        LocalScheduleRule rule = Kind switch
        {
            ScheduleKind.Once => new LocalScheduleRule.Once(Date.ToUnixTimeMilliseconds()),
            ScheduleKind.Every => new LocalScheduleRule.Every(Math.Clamp(Minutes, MinMinutes, MaxMinutes)),
            _ => new LocalScheduleRule.Daily(TimeOfDay.Hours, TimeOfDay.Minutes, new(Weekdays.Order().ToArray())),
        };
        // A rule of a kind this app does not know stays unless the form's kind was changed.
        if (_spec.Rule is LocalScheduleRule.Other && Kind == ScheduleKind.Daily && Weekdays.Count == 0 && TimeOfDay == new TimeSpan(9, 0, 0))
            rule = _spec.Rule;
        return _spec with
        {
            Name = Name.Trim(), Prompt = Prompt, Cwd = Cwd, Preset = Preset, Rule = rule,
            Engine = Model?.Engine ?? _spec.Engine, Provider = Model is null ? _spec.Provider : Model.Provider, Model = Model?.Model ?? _spec.Model,
            // A one-off that already ran is switched off; saving it again switches it on.
            Enabled = (!IsNew && Kind == ScheduleKind.Once) || _spec.Enabled,
        };
    }
}
