using System.Globalization;
using System.Reflection;
using System.Text.Json;

namespace D1V.Core.Localization;

/// <summary>
/// UI strings. A key is the English text with <c>{0}</c>-style placeholders (the Swift app's
/// <c>String(localized:)</c> keys with <c>%@</c>/<c>%lld</c> rewritten); tables are embedded
/// JSON files, <c>Resources/Strings.&lt;language&gt;.json</c>, one per language. A key missing
/// from the table is shown in English. The keys double as <c>.resw</c> names once escaped.
/// </summary>
public static class L
{
    public const string English = "en";
    public const string SimplifiedChinese = "zh-Hans";

    private static readonly object Gate = new();
    private static readonly Dictionary<string, IReadOnlyDictionary<string, string>> Tables = [];
    private static string _language = English;

    private static readonly AsyncLocal<string?> Scoped = new();

    /// <summary>The language of every string; "en" or "zh-Hans". Set at start-up.</summary>
    public static string Language
    {
        get => Scoped.Value ?? _language;
        set => _language = Normalize(value);
    }

    /// <summary>Uses <paramref name="language"/> in this async flow until disposed (tests, previews).</summary>
    public static IDisposable Use(string language)
    {
        var previous = Scoped.Value;
        Scoped.Value = Normalize(language);
        return new Restore(() => Scoped.Value = previous);
    }

    private sealed class Restore(Action action) : IDisposable
    {
        public void Dispose() => action();
    }

    /// <summary>Picks the table for a culture: any Chinese culture except Traditional reads zh-Hans.</summary>
    public static string Normalize(string language)
    {
        var lower = language.ToLowerInvariant();
        if (lower.StartsWith("zh", StringComparison.Ordinal) && !lower.Contains("hant") && !lower.EndsWith("-tw") && !lower.EndsWith("-hk")) return SimplifiedChinese;
        return English;
    }

    public static void UseCurrentUICulture() => Language = CultureInfo.CurrentUICulture.Name;

    public static bool IsChinese => Language == SimplifiedChinese;

    /// <summary>The string for <paramref name="key"/> in the current language, with arguments filled in.</summary>
    public static string T(string key, params object?[] args)
    {
        var format = Table(Language).TryGetValue(key, out var translated) ? translated : key;
        if (args.Length == 0) return format;
        var strings = args.Select(Format).ToArray();
        return string.Format(CultureInfo.InvariantCulture, format, strings);
    }

    /// <summary>Whether the table of <paramref name="language"/> has <paramref name="key"/>.</summary>
    public static bool Has(string language, string key) => Table(Normalize(language)).ContainsKey(key);

    public static IReadOnlyDictionary<string, string> Table(string language)
    {
        lock (Gate)
        {
            if (Tables.TryGetValue(language, out var table)) return table;
            table = Load(language);
            Tables[language] = table;
            return table;
        }
    }

    private static IReadOnlyDictionary<string, string> Load(string language)
    {
        var name = $"D1V.Core.Resources.Strings.{language}.json";
        using var stream = typeof(L).GetTypeInfo().Assembly.GetManifestResourceStream(name);
        var table = new Dictionary<string, string>(StringComparer.Ordinal);
        if (stream is null) return table;
        using var document = JsonDocument.Parse(stream);
        foreach (var property in document.RootElement.EnumerateObject())
            if (property.Value.ValueKind == JsonValueKind.String) table[property.Name] = property.Value.GetString()!;
        return table;
    }

    private static string Format(object? value) => value switch
    {
        null => "",
        string s => s,
        IFormattable f => f.ToString(null, CultureInfo.InvariantCulture),
        _ => value.ToString() ?? "",
    };

    /// <summary>
    /// A list as a sentence: "A and B", "A, B, and C" in English (like Foundation's
    /// <c>ListFormatter</c>), "A和B", "A、B和C" in Chinese.
    /// </summary>
    public static string JoinList(IReadOnlyList<string> parts)
    {
        if (parts.Count == 0) return "";
        if (parts.Count == 1) return parts[0];
        if (IsChinese)
            return string.Join("、", parts.Take(parts.Count - 1)) + "和" + parts[^1];
        if (parts.Count == 2) return parts[0] + " and " + parts[1];
        return string.Join(", ", parts.Take(parts.Count - 1)) + ", and " + parts[^1];
    }

    /// <summary>The text with its first character in upper case (no change for Chinese).</summary>
    public static string CapitalizeFirst(string text) =>
        text.Length == 0 ? text : char.ToUpper(text[0], CultureInfo.CurrentCulture) + text[1..];

    /// <summary>An integer with digit grouping ("13,074").</summary>
    public static string Grouped(long value) => value.ToString("#,0", CultureInfo.InvariantCulture);
}
