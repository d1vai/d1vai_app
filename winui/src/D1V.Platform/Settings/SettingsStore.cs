using System.Text.Json;

namespace D1V.Platform.Settings;

public interface IAppSettingsStore
{
    AppSettings Current { get; }

    /// <summary>Changes the settings and schedules a save. <paramref name="change"/> runs under a lock.</summary>
    void Update(Action<AppSettings> change);

    /// <summary>Raised after <see cref="Update"/> (on the caller's thread).</summary>
    event Action<AppSettings>? Changed;

    /// <summary>Writes pending changes now (app exit).</summary>
    void Flush();
}

/// <summary>
/// Settings in a JSON file (default <c>%LOCALAPPDATA%\D1V\settings.json</c>; the same path packaged or not).
/// Saves are debounced and atomic (write a temp file, then replace), so a crash never leaves half a file.
/// A file that cannot be read is moved aside as <c>settings.json.bad</c> and defaults are used.
/// </summary>
public sealed class JsonAppSettingsStore : IAppSettingsStore, IDisposable
{
    private readonly string _path;
    private readonly TimeSpan _debounce;
    private readonly object _lock = new();
    private Timer? _timer;
    private bool _dirty;

    public JsonAppSettingsStore(string path, TimeSpan? debounce = null)
    {
        _path = path;
        _debounce = debounce ?? TimeSpan.FromMilliseconds(400);
        Current = Load(path);
    }

    public static string DefaultPath(Func<string, string?>? environment = null)
    {
        environment ??= Environment.GetEnvironmentVariable;
        var root = environment("D1V_APP_DATA") is { Length: > 0 } custom ? custom : AppPaths.AppDataRoot(environment);
        return Path.Combine(root, "settings.json");
    }

    public AppSettings Current { get; private set; }

    public event Action<AppSettings>? Changed;

    public void Update(Action<AppSettings> change)
    {
        lock (_lock)
        {
            change(Current);
            _dirty = true;
            _timer ??= new Timer(_ => Flush());
            _timer.Change(_debounce, Timeout.InfiniteTimeSpan);
        }
        Changed?.Invoke(Current);
    }

    public void Flush()
    {
        string json;
        lock (_lock)
        {
            if (!_dirty) return;
            json = JsonSerializer.Serialize(Current, SettingsJson.Options);
            _dirty = false;
        }
        AtomicFile.WriteAllText(_path, json);
    }

    public static AppSettings Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return new AppSettings();
            return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(path), SettingsJson.Options) ?? new AppSettings();
        }
        catch (Exception e) when (e is JsonException or NotSupportedException)
        {
            try { File.Move(path, path + ".bad", overwrite: true); } catch (IOException) { }
            return new AppSettings();
        }
        catch (IOException)
        {
            return new AppSettings();
        }
    }

    public void Dispose()
    {
        _timer?.Dispose();
        Flush();
    }
}

/// <summary>Settings kept in memory only (tests, demo screenshots).</summary>
public sealed class InMemoryAppSettingsStore(AppSettings? initial = null) : IAppSettingsStore
{
    public AppSettings Current { get; } = initial ?? new AppSettings();
    public event Action<AppSettings>? Changed;
    public int UpdateCount { get; private set; }

    public void Update(Action<AppSettings> change)
    {
        change(Current);
        UpdateCount++;
        Changed?.Invoke(Current);
    }

    public void Flush() { }
}

public static class AtomicFile
{
    public static void WriteAllText(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + ".tmp";
        File.WriteAllText(temp, text);
        File.Move(temp, path, overwrite: true);
    }
}

/// <summary>Where the app keeps its own files (not the daemon's).</summary>
public static class AppPaths
{
    /// <summary><c>%LOCALAPPDATA%\D1V</c>, or <c>%D1V_APP_DATA%</c> when set (tests, side-by-side dev copies).</summary>
    public static string AppDataRoot(Func<string, string?>? environment = null)
    {
        environment ??= Environment.GetEnvironmentVariable;
        if (environment("D1V_APP_DATA") is { Length: > 0 } custom) return custom;
        var local = environment("LOCALAPPDATA") is { Length: > 0 } l ? l : Path.Combine(environment("USERPROFILE") ?? "", "AppData", "Local");
        return Path.Combine(local, "D1V");
    }
}
