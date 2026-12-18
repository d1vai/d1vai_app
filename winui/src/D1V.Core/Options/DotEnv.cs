using D1V.Core.Json;

namespace D1V.Core.Options;

/// <summary>Reads <c>.env</c> text (port of DotEnv in ProjectResourceModels.swift).</summary>
public static class DotEnv
{
    /// <summary>One assignment. Its value may be a secret: ToString never shows it.</summary>
    public sealed record Entry(string Key, string Value)
    {
        public override string ToString() => $"{Key}=<redacted>";
    }

    private static readonly char[] LineBreaks = ['\n', '\r', '\v', '\f', '\u0085', '\u2028', '\u2029'];

    /// <summary>ASCII letters, digits, <c>_</c> and <c>-</c>; must not start with a digit.</summary>
    public static bool IsValidKey(string key)
    {
        if (key.Length == 0 || char.IsAsciiDigit(key[0])) return false;
        foreach (var c in key)
            if (!(char.IsAsciiLetterOrDigit(c) || c == '_' || c == '-')) return false;
        return true;
    }

    /// <summary>
    /// Skips blank lines and comments, accepts an <c>export </c> prefix, and strips matching quotes.
    /// Keys are upper-cased. A later assignment of the same key wins (in the first one's place).
    /// </summary>
    public static ValueList<Entry> Parse(string text)
    {
        var entries = new List<Entry>();
        var index = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var rawLine in text.Split(LineBreaks, StringSplitOptions.RemoveEmptyEntries))
        {
            var line = rawLine.Trim(' ', '\t');
            if (line.Length == 0 || line.StartsWith('#')) continue;
            if (line.StartsWith("export ", StringComparison.Ordinal)) line = line["export ".Length..].Trim(' ', '\t');
            var equals = line.IndexOf('=');
            if (equals < 0) continue;
            var key = line[..equals].Trim(' ', '\t').ToUpperInvariant();
            if (!IsValidKey(key)) continue;
            var value = line[(equals + 1)..].Trim(' ', '\t');
            if (value.Length >= 2 && (value[0] == '"' || value[0] == '\'') && value[^1] == value[0])
                value = value[1..^1];
            else if (value.IndexOf(" #", StringComparison.Ordinal) is var comment and >= 0)
                value = value[..comment].Trim(' ', '\t');
            if (index.TryGetValue(key, out var existing)) entries[existing] = entries[existing] with { Value = value };
            else
            {
                index[key] = entries.Count;
                entries.Add(new Entry(key, value));
            }
        }
        return entries;
    }
}
