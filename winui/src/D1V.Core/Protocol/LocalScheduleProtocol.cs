using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// Scheduled tasks (`schedules.*`, d1v-proto).

/// <summary>When a scheduled task runs, in this computer's local time. Tagged by <c>kind</c>.</summary>
public abstract record LocalScheduleRule : IWire<LocalScheduleRule>
{
    public sealed record Once(long At) : LocalScheduleRule;
    public sealed record Every(int Minutes) : LocalScheduleRule;
    /// <param name="Weekdays">1 is Monday, 7 is Sunday; empty means every day.</param>
    public sealed record Daily(int Hour, int Minute, ValueList<int> Weekdays) : LocalScheduleRule;

    /// <summary>A kind this client does not know: the task is shown, and its rule goes back unchanged.</summary>
    public sealed record Other(string Kind, JsonValue Raw) : LocalScheduleRule;

    public static LocalScheduleRule Read(JsonElement e) => e.Str("kind") switch
    {
        "once" => new Once(e.Long("at")),
        "every" => new Every((int)e.Long("minutes")),
        "daily" => new Daily((int)e.Long("hour"), (int)e.Long("minute"), e.ListOr("weekdays", d => d.GetInt32())),
        var kind => new Other(kind, JsonValue.From(e)),
    };

    public void Write(Utf8JsonWriter w)
    {
        if (this is Other other) { other.Raw.WriteTo(w); return; }
        w.WriteStartObject();
        switch (this)
        {
            case Once once:
                w.WriteString("kind", "once");
                w.WriteNumber("at", once.At);
                break;
            case Every every:
                w.WriteString("kind", "every");
                w.WriteNumber("minutes", every.Minutes);
                break;
            case Daily daily:
                w.WriteString("kind", "daily");
                w.WriteNumber("hour", daily.Hour);
                w.WriteNumber("minute", daily.Minute);
                w.WritePropertyName("weekdays");
                w.WriteStartArray();
                foreach (var day in daily.Weekdays) w.WriteNumberValue(day);
                w.WriteEndArray();
                break;
        }
        w.WriteEndObject();
    }
}

public enum LocalScheduleRunStatus { Running, Succeeded, Failed, Skipped, Unknown }

/// <param name="Denied">Operations refused because the permissions chosen for the task do not cover them.</param>
public sealed record LocalScheduleRun(long StartedAt, LocalScheduleRunStatus Status, string? SessionId = null, long? FinishedAt = null, int Denied = 0)
    : IWire<LocalScheduleRun>
{
    public static LocalScheduleRun Read(JsonElement e) => new(e.Long("started_at"), e.Enum<LocalScheduleRunStatus>("status"), e.OptStr("session_id"),
        e.OptLong("finished_at"), (int)e.LongOr("denied", 0));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteNumber("started_at", StartedAt);
        w.Enum("status", Status);
        w.Opt("session_id", SessionId);
        if (FinishedAt is { } at) w.WriteNumber("finished_at", at);
        w.WriteNumber("denied", Denied);
        w.WriteEndObject();
    }
}

/// <summary>What the user sets, and the params of <c>schedules.save</c>: without <see cref="Id"/> a new task.</summary>
public sealed record LocalScheduleSpec : IWire<LocalScheduleSpec>
{
    public string? Id { get; init; }
    public string Name { get; init; } = "";
    public string Prompt { get; init; } = "";
    public LocalScheduleRule Rule { get; init; } = new LocalScheduleRule.Daily(9, 0, ValueList<int>.Empty);
    public string Cwd { get; init; } = "";
    public LocalPermissionPreset Preset { get; init; } = LocalPermissionPreset.ReadOnly;
    public LocalEngine Engine { get; init; } = LocalEngine.Native;
    public string? Provider { get; init; }
    public string? Model { get; init; }
    /// <summary>Not offered in the form; kept so that editing or switching a task does not drop it.</summary>
    public LocalEffort? Effort { get; init; }
    public bool Enabled { get; init; } = true;
    /// <summary>Enum words this client did not know when it read the task (written back unchanged).</summary>
    public WireEnumNames? UnknownEnumNames { get; init; }

    public static LocalScheduleSpec Read(JsonElement e)
    {
        var names = new WireEnumNames.Builder();
        return new LocalScheduleSpec
        {
            Id = e.OptStr("id"), Name = e.Str("name"), Prompt = e.Str("prompt"), Rule = LocalScheduleRule.Read(e.Member("rule")), Cwd = e.Str("cwd"),
            Preset = e.Enum<LocalPermissionPreset>("preset", names), Engine = e.EnumOr("engine", LocalEngine.Native, names),
            Provider = e.OptStr("provider"), Model = e.OptStr("model"), Effort = e.OptEnum<LocalEffort>("effort", names),
            Enabled = e.BoolOr("enabled", true), UnknownEnumNames = names.Build(),
        };
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        WriteMembers(w);
        w.WriteEndObject();
    }

    internal void WriteMembers(Utf8JsonWriter w)
    {
        w.Opt("id", Id);
        w.WriteString("name", Name);
        w.WriteString("prompt", Prompt);
        w.WritePropertyName("rule");
        Rule.Write(w);
        w.WriteString("cwd", Cwd);
        w.Enum("preset", Preset, UnknownEnumNames);
        w.Enum("engine", Engine, UnknownEnumNames);
        w.Opt("provider", Provider);
        w.Opt("model", Model);
        w.OptEnum("effort", Effort, UnknownEnumNames);
        w.WriteBoolean("enabled", Enabled);
    }
}

/// <summary>A saved task: its spec (with the id), when it runs next and its runs, newest last.</summary>
public sealed record LocalSchedule(LocalScheduleSpec Spec, long CreatedAt, long? NextRunAt, ValueList<LocalScheduleRun> Runs) : IWire<LocalSchedule>
{
    public string Id => Spec.Id ?? "";
    public LocalScheduleRun? LastRun => Runs.Count > 0 ? Runs[^1] : null;
    public bool IsRunning => Runs.Any(r => r.Status == LocalScheduleRunStatus.Running);

    public static LocalSchedule Read(JsonElement e)
    {
        _ = e.Str("id");
        return new(LocalScheduleSpec.Read(e), e.LongOr("created_at", 0), e.OptLong("next_run_at"), e.ListOr("runs", LocalScheduleRun.Read));
    }

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        Spec.WriteMembers(w);
        w.WriteNumber("created_at", CreatedAt);
        if (NextRunAt is { } next) w.WriteNumber("next_run_at", next);
        w.List("runs", Runs);
        w.WriteEndObject();
    }
}

public sealed record LocalSchedulesList(ValueList<LocalSchedule> Schedules) : IWire<LocalSchedulesList>
{
    public static LocalSchedulesList Read(JsonElement e) => new(e.List("schedules", LocalSchedule.Read));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.List("schedules", Schedules); w.WriteEndObject(); }
}

public sealed record LocalScheduleRef(string Id) : IWire<LocalScheduleRef>
{
    public static LocalScheduleRef Read(JsonElement e) => new(e.Str("id"));
    public void Write(Utf8JsonWriter w) { w.WriteStartObject(); w.WriteString("id", Id); w.WriteEndObject(); }
}
