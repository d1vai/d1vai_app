using System.Text.Json;

namespace D1V.Platform.Update;

/// <summary>One installer in the feed.</summary>
public sealed record UpdateInstaller(string Architecture, Uri Url, string Sha256, long Size)
{
    /// <summary>Where else the same file can be fetched (the feed's <c>github</c> next to a mainland mirror).</summary>
    public Uri? Fallback { get; init; }
}

/// <summary>What is new in the offered version, by language.</summary>
public sealed record UpdateNotes(IReadOnlyList<string> English, IReadOnlyList<string> Chinese)
{
    public static UpdateNotes None { get; } = new([], []);
    public IReadOnlyList<string> For(bool chinese) => chinese && Chinese.Count > 0 ? Chinese : English;
}

/// <summary>
/// The update feed: a small JSON file the owner hosts (scripts\release.ps1 writes it next to the
/// installers as <c>update-manifest.json</c>). Schema 1:
/// <code>
/// {
///   "schema": 1,
///   "product": "d1v-windows",
///   "version": "1.2.3",
///   "released": "2026-12-18T10:00:00Z",
///   "notesUrl": "https://…/releases/tag/windows-v1.2.3",
///   "minimumVersion": null,
///   "installers": [ { "arch": "x64", "url": "https://…/D1V-Setup-x64.exe", "sha256": "…", "size": 123 } ]
/// }
/// </code>
/// Parsed with JsonDocument (no reflection). Anything unexpected makes the whole feed invalid: an
/// update is never offered from a half-understood file.
/// </summary>
public sealed record UpdateManifest(SemanticVersion Version, DateTimeOffset? Released, Uri? NotesUrl, SemanticVersion? MinimumVersion,
    IReadOnlyList<UpdateInstaller> Installers, bool ForceUpdate = false)
{
    public const string Product = "d1v-windows";
    public UpdateNotes Notes { get; init; } = UpdateNotes.None;
    public const long MaxInstallerBytes = 1L << 30;

    public static UpdateManifest Parse(string json, bool allowInsecureUrls = false)
    {
        using var document = JsonDocument.Parse(json, new JsonDocumentOptions { AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow, MaxDepth = 8 });
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw new FormatException("The update feed is not a JSON object");
        if (!root.TryGetProperty("schema", out var schema) || schema.ValueKind != JsonValueKind.Number || schema.GetInt32() != 1)
            throw new FormatException("Unsupported update feed schema");
        if (String(root, "product") != Product) throw new FormatException("The update feed is for another product");
        var version = SemanticVersion.TryParse(String(root, "version")) ?? throw new FormatException("The update feed has no valid version");
        DateTimeOffset? released = String(root, "released") is { } r && DateTimeOffset.TryParse(r, System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.AssumeUniversal, out var when) ? when : null;
        Uri? notes = String(root, "notesUrl") is { } n ? CheckedUrl(n, allowInsecureUrls) : null;
        var minimum = String(root, "minimumVersion") is { } m ? SemanticVersion.TryParse(m) ?? throw new FormatException("Invalid minimumVersion") : null;

        if (!root.TryGetProperty("installers", out var list) || list.ValueKind != JsonValueKind.Array) throw new FormatException("The update feed lists no installers");
        var installers = new List<UpdateInstaller>();
        foreach (var item in list.EnumerateArray())
        {
            var arch = String(item, "arch")?.ToLowerInvariant();
            if (arch is not ("x64" or "arm64")) throw new FormatException($"Unknown installer architecture '{arch}'");
            var url = CheckedUrl(String(item, "url") ?? throw new FormatException("An installer has no url"), allowInsecureUrls);
            var sha = String(item, "sha256")?.ToLowerInvariant() ?? "";
            if (sha.Length != 64 || !sha.All(Uri.IsHexDigit)) throw new FormatException("An installer has no valid sha256");
            if (!item.TryGetProperty("size", out var sizeElement) || !sizeElement.TryGetInt64(out var size) || size <= 0 || size > MaxInstallerBytes)
                throw new FormatException("An installer has no valid size");
            var fallback = String(item, "github") is { } g ? CheckedUrl(g, allowInsecureUrls) : null;
            installers.Add(new UpdateInstaller(arch, url, sha, size) { Fallback = fallback });
        }
        if (installers.Count == 0) throw new FormatException("The update feed lists no installers");
        return new UpdateManifest(version, released, notes, minimum, installers,
            root.TryGetProperty("forceUpdate", out var force) && force.ValueKind == JsonValueKind.True)
        { Notes = ParseNotes(root) };
    }

    /// <summary>Plain text, at most 12 lines of 300 characters per language. Notes never make a feed invalid.</summary>
    private static UpdateNotes ParseNotes(JsonElement root)
    {
        if (!root.TryGetProperty("notes", out var notes) || notes.ValueKind != JsonValueKind.Object) return UpdateNotes.None;
        IReadOnlyList<string> Lines(string language) =>
            notes.TryGetProperty(language, out var lines) && lines.ValueKind == JsonValueKind.Array
                ? lines.EnumerateArray().Where(l => l.ValueKind == JsonValueKind.String).Select(l => l.GetString()!.Trim())
                    .Where(l => l.Length > 0).Select(l => l.Length > 300 ? l[..300] : l).Take(12).ToList()
                : [];
        return new UpdateNotes(Lines("en"), Lines("zh-Hans"));
    }

    /// <summary>The installer for this machine: the OS's own architecture first (an x64 build on ARM64 moves to the native build), then the process's.</summary>
    public UpdateInstaller? InstallerFor(string osArchitecture, string processArchitecture) =>
        Installers.FirstOrDefault(i => i.Architecture == osArchitecture.ToLowerInvariant())
        ?? Installers.FirstOrDefault(i => i.Architecture == processArchitecture.ToLowerInvariant());

    private static string? String(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static Uri CheckedUrl(string text, bool allowInsecure)
    {
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri)) throw new FormatException($"Invalid URL in the update feed");
        if (uri.Scheme == Uri.UriSchemeHttps) return uri;
        if (allowInsecure && uri.Scheme == Uri.UriSchemeHttp) return uri;
        throw new FormatException("The update feed may only point at https URLs");
    }
}
