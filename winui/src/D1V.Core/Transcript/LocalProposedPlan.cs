using System.Text;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Transcript;

/// <summary>
/// The plan in an agent's reply while its session plans (LocalProposedPlan.swift): the lines between
/// <c>&lt;proposed_plan&gt;</c> and <c>&lt;/proposed_plan&gt;</c>, each tag on a line of its own.
/// </summary>
/// <param name="Before">What the reply says before the plan; empty when nothing.</param>
/// <param name="After">What the reply says after the plan; empty when nothing.</param>
public sealed record LocalProposedPlan(string Before, string Plan, string After)
{
    public const string Open = "<proposed_plan>";
    public const string Close = "</proposed_plan>";

    private static bool IsTag(string line, string tag) => line.AsSpan().Trim().SequenceEqual(tag);

    /// <summary>Null for a reply without a complete plan.</summary>
    public static LocalProposedPlan? Parse(string text)
    {
        if (!text.Contains(Close, StringComparison.Ordinal)) return null;
        var lines = text.Split('\n');
        var last = Array.FindLastIndex(lines, line => IsTag(line, Close));
        if (last < 0) return null;
        var first = Array.FindIndex(lines, 0, last, line => IsTag(line, Open));
        if (first < 0) return null;
        string Joined(int from, int to) => string.Join('\n', lines, from, to - from).Trim();
        var plan = Joined(first + 1, last);
        return plan.Length == 0 ? null : new LocalProposedPlan(Joined(0, first), plan, Joined(last + 1, lines.Length));
    }

    /// <summary>The text without the tag lines, also while the plan is still being written.</summary>
    public static string Plain(string text) =>
        !text.Contains("proposed_plan>", StringComparison.Ordinal) ? text
            : string.Join('\n', text.Split('\n').Where(line => !IsTag(line, Open) && !IsTag(line, Close)));
}

/// <summary>
/// <see cref="LocalProposedPlan.Plain"/> for text that arrives in pieces: a line that may still turn
/// out to be a tag is held back until it is told apart, everything else passes at once.
/// </summary>
public sealed class LocalPlanTagFilter
{
    private readonly StringBuilder _held = new();
    private bool _passing;

    public string Feed(string chunk)
    {
        var output = new StringBuilder(chunk.Length);
        foreach (var c in chunk)
        {
            if (_passing)
            {
                output.Append(c);
                _passing = c != '\n';
            }
            else if (c == '\n')
            {
                var line = _held.ToString().Trim();
                if (line != LocalProposedPlan.Open && line != LocalProposedPlan.Close) output.Append(_held).Append(c);
                _held.Clear();
            }
            else
            {
                _held.Append(c);
                if (MayBeTag()) continue;
                output.Append(_held);
                _held.Clear();
                _passing = true;
            }
        }
        return output.ToString();
    }

    private bool MayBeTag()
    {
        var line = _held.ToString().Trim();
        return LocalProposedPlan.Open.StartsWith(line, StringComparison.Ordinal) || LocalProposedPlan.Close.StartsWith(line, StringComparison.Ordinal);
    }
}

/// <summary>The daemon is older than planning.</summary>
public sealed class LocalPlanningUnsupportedException()
    : Exception(L.T("The local agent on this PC is too old to plan. Update D1V to use it."));

public static class LocalPlanning
{
    /// <summary>The permission mode an approved plan is carried out with.</summary>
    public static LocalPermissionPreset PresetAfterPlan(this LocalSessionInfo session) =>
        session.Preset == LocalPermissionPreset.ReadOnly ? LocalPermissionPreset.Ask : session.Preset;

    /// <summary>The plan this row proposes.</summary>
    public static LocalProposedPlan? ProposedPlan(this LocalTranscriptItem item) =>
        !item.IsFromSubagent && item.Kind is LocalTranscriptKind.Assistant(_, var text) ? LocalProposedPlan.Parse(text) : null;

    /// <summary>The seq of the row with the plan that waits for the user's answer: nothing was said to the agent since.</summary>
    public static long? OpenPlanSeq(this IReadOnlyList<LocalTranscriptItem> items)
    {
        for (var i = items.Count - 1; i >= 0; i--)
        {
            var item = items[i];
            if (item.IsFromSubagent) continue;
            if (item.Kind is LocalTranscriptKind.Message(var source, _) && source.Kind != LocalMessageSourceKind.System) return null;
            if (item.ProposedPlan() is not null) return item.Seq;
        }
        return null;
    }
}
