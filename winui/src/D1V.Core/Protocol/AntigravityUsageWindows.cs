using System.Text.Json;

namespace D1V.Core.Protocol;

public static class AntigravityUsageWindows
{
    public static LocalAgentUsage.Window[] Parse(string output)
    {
        try
        {
            using var doc = JsonDocument.Parse(output);
            var root = doc.RootElement;
            if (!Property(root, "status", out var status) || status.ValueKind != JsonValueKind.String
                || status.GetString() != "SUCCESS" || !Property(root, "command", out var command)
                || !Property(command, "data", out var data) || !Property(data, "groups", out var groups)
                || groups.ValueKind != JsonValueKind.Array) return [];

            var values = new Dictionary<string, double>();
            foreach (var group in groups.EnumerateArray())
            {
                if (!Property(group, "buckets", out var buckets) || buckets.ValueKind != JsonValueKind.Array) continue;
                foreach (var bucket in buckets.EnumerateArray())
                {
                    if (Property(bucket, "disabled", out var disabled) && disabled.ValueKind == JsonValueKind.True) continue;
                    if (!Property(bucket, "window", out var window) || window.ValueKind != JsonValueKind.String
                        || !Property(bucket, "remaining_fraction", out var remaining)
                        || remaining.ValueKind != JsonValueKind.Number || !remaining.TryGetDouble(out var fraction)
                        || !double.IsFinite(fraction) || fraction is < 0 or > 1) continue;
                    var label = window.GetString() switch { "5h" => "5h", "weekly" or "7d" => "7d", _ => null };
                    // One channel entry per period. Show its busiest pool so saturation remains visible.
                    if (label is not null)
                        values[label] = Math.Max(values.GetValueOrDefault(label), (1 - fraction) * 100);
                }
            }
            return values.Select(pair => new LocalAgentUsage.Window(pair.Key, pair.Value)).ToArray();
        }
        catch (JsonException) { return []; }
    }

    private static bool Property(JsonElement node, string name, out JsonElement value)
    {
        value = default;
        return node.ValueKind == JsonValueKind.Object && node.TryGetProperty(name, out value);
    }
}
