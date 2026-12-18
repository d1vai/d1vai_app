using System.Globalization;
using System.Reflection;
using System.Xml.Linq;
using D1V.Core.Localization;

namespace D1V.Workbench.Common;

/// <summary>
/// Strings of the sidebar, New Session page, side panel panes, Background Tasks page, workbench
/// settings and the entry screens (those D1V.Core's tables lack). Keys and translations live in
/// <c>Strings/&lt;language&gt;/Views.resw</c>; the files are also embedded in the assembly and read
/// here, so lookups work packaged, unpackaged and in tests without MRT. The language follows
/// <see cref="L.Language"/> (set once at start-up from <c>--lang</c> or Windows). A missing key
/// reads as the key itself, which the tests catch.
/// </summary>
public static class ViewStrings
{
    private static readonly object Gate = new();
    private static readonly Dictionary<string, IReadOnlyDictionary<string, string>> Tables = new(StringComparer.Ordinal);

    /// <summary>Overrides the source of a language's table (tests load the files from disk).</summary>
    public static Func<string, Stream?>? Source { get; set; }

    public static string T(string key)
    {
        var language = L.Language == L.SimplifiedChinese ? "zh-Hans" : "en-US";
        if (Table(language).TryGetValue(key, out var value) && value.Length > 0) return value;
        if (language != "en-US" && Table("en-US").TryGetValue(key, out var english)) return english;
        return key;
    }

    public static string TF(string key, params object?[] args) => string.Format(CultureInfo.CurrentCulture, T(key), args);

    /// <summary>Every key and English text (tests compare the languages).</summary>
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

    /// <summary>Forgets loaded tables (tests that swap <see cref="Source"/>).</summary>
    public static void Reset()
    {
        lock (Gate) Tables.Clear();
    }

    private static IReadOnlyDictionary<string, string> Load(string language)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            using var stream = Source?.Invoke(language)
                ?? typeof(ViewStrings).Assembly.GetManifestResourceStream($"D1V.Workbench.Strings.{language}.Views.resw");
            if (stream is null) return result;
            var doc = XDocument.Load(stream);
            foreach (var data in doc.Root?.Elements("data") ?? [])
            {
                if (data.Attribute("name")?.Value is not { } name) continue;
                result[name] = data.Element("value")?.Value ?? "";
            }
        }
        catch (Exception e) when (e is IOException or System.Xml.XmlException)
        {
        }
        return result;
    }
}
