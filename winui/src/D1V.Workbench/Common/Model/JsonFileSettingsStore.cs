using System.Text.Json;
using D1V.Core.Workbench;

namespace D1V.Workbench.Common;

/// <summary>
/// Core's <see cref="ISettingsStore"/> kept in one small JSON file (string values by key): the
/// sidebar's collapse state, the side panel's tabs, the remembered model and permission choices,
/// recent folders and the local-only choice. Writes are debounced so a burst of changes (dragging
/// tabs, toggling groups) touches the disk once. Never holds secrets: provider keys stay in the
/// daemon's own file.
/// </summary>
public sealed class JsonFileSettingsStore : ISettingsStore, IDisposable
{
    private readonly string _path;
    private readonly object _gate = new();
    private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);
    private readonly TimeSpan _delay;
    private Timer? _timer;
    private bool _dirty;

    public JsonFileSettingsStore(string path, TimeSpan? writeDelay = null)
    {
        _path = path;
        _delay = writeDelay ?? TimeSpan.FromMilliseconds(400);
        try
        {
            if (File.Exists(path))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(path));
                if (doc.RootElement.ValueKind == JsonValueKind.Object)
                    foreach (var property in doc.RootElement.EnumerateObject())
                        if (property.Value.ValueKind == JsonValueKind.String) _values[property.Name] = property.Value.GetString()!;
            }
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
            // An unreadable file is an empty one; it is rewritten on the next change.
        }
    }

    /// <summary>The usual location: %LOCALAPPDATA%\D1V\workbench-settings.json.</summary>
    public static string DefaultPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "D1V", "workbench-settings.json");

    public string? Get(string key)
    {
        lock (_gate) return _values.TryGetValue(key, out var value) ? value : null;
    }

    public void Set(string key, string? value)
    {
        lock (_gate)
        {
            if (value is null)
            {
                if (!_values.Remove(key)) return;
            }
            else
            {
                if (_values.TryGetValue(key, out var old) && old == value) return;
                _values[key] = value;
            }
            _dirty = true;
            _timer ??= new Timer(_ => Flush(), null, Timeout.Infinite, Timeout.Infinite);
            _timer.Change(_delay, Timeout.InfiniteTimeSpan);
        }
    }

    /// <summary>Writes pending changes now (also on dispose).</summary>
    public void Flush()
    {
        string json;
        lock (_gate)
        {
            if (!_dirty) return;
            _dirty = false;
            using var stream = new MemoryStream();
            using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Indented = true }))
            {
                writer.WriteStartObject();
                foreach (var (key, value) in _values.OrderBy(p => p.Key, StringComparer.Ordinal)) writer.WriteString(key, value);
                writer.WriteEndObject();
            }
            json = System.Text.Encoding.UTF8.GetString(stream.ToArray());
        }
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(_path))!);
            var temp = _path + ".tmp";
            File.WriteAllText(temp, json);
            File.Move(temp, _path, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            lock (_gate) _dirty = true;
        }
    }

    public void Dispose()
    {
        _timer?.Dispose();
        Flush();
    }
}
