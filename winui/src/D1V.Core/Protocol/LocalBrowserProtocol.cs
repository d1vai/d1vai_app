using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

// `chrome.status` and `chrome.connect` (ChromeStatus and ChromeConnectParams of d1v-proto): the
// browsers the daemon can drive through the D1V extension.

public sealed record LocalBrowser(string Id, string Name, bool Installed, bool Registered) : IWire<LocalBrowser>
{
    public static LocalBrowser Read(JsonElement e) => new(e.Str("id"), e.Str("name"), e.BoolOr("installed", false), e.BoolOr("registered", false));

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("id", Id);
        w.WriteString("name", Name);
        w.WriteBoolean("installed", Installed);
        w.WriteBoolean("registered", Registered);
        w.WriteEndObject();
    }
}

/// <param name="Connected">Names of the browsers whose extension is connected now; a second profile reads "Google Chrome 2".</param>
/// <param name="ExtensionPath">The unpacked extension, for when there is no store listing.</param>
public sealed record LocalBrowserStatus(ValueList<LocalBrowser> Browsers, ValueList<string> Connected, string? StoreUrl = null, string? ExtensionPath = null)
    : IWire<LocalBrowserStatus>
{
    public bool IsConnected(LocalBrowser browser) => Connected.Any(name => name == browser.Name ||
        (name.StartsWith(browser.Name + " ", StringComparison.Ordinal) && int.TryParse(name.AsSpan(browser.Name.Length + 1), out _)));

    public static LocalBrowserStatus Read(JsonElement e)
    {
        var browsers = new List<LocalBrowser>();
        if (e.TryGetProperty("browsers", out var list) && list.ValueKind == JsonValueKind.Array)
            foreach (var item in list.EnumerateArray()) browsers.Add(LocalBrowser.Read(item));
        var connected = new List<string>();
        if (e.TryGetProperty("connected", out var names) && names.ValueKind == JsonValueKind.Array)
            foreach (var item in names.EnumerateArray())
                if (item.ValueKind == JsonValueKind.String) connected.Add(item.GetString()!);
        return new(browsers.ToValueList(), connected.ToValueList(), Text(e, "store_url"), Text(e, "extension_path"));
    }

    private static string? Text(JsonElement e, string name) =>
        e.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteStartArray("browsers");
        foreach (var browser in Browsers) browser.Write(w);
        w.WriteEndArray();
        w.WriteStartArray("connected");
        foreach (var name in Connected) w.WriteStringValue(name);
        w.WriteEndArray();
        w.WriteString("store_url", StoreUrl);
        w.WriteString("extension_path", ExtensionPath);
        w.WriteEndObject();
    }
}

/// <summary>A browser id; null means every installed browser.</summary>
public sealed record LocalBrowserConnectParams(string? Browser) : IWire<LocalBrowserConnectParams>
{
    public static LocalBrowserConnectParams Read(JsonElement e) =>
        new(e.TryGetProperty("browser", out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("browser", Browser);
        w.WriteEndObject();
    }
}
