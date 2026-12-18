using System.Collections.Concurrent;
using System.Globalization;

namespace D1V.Core.Workbench;

/// <summary>
/// The app's small persisted preferences (UserDefaults in the Swift app): strings by key. The
/// WinUI layer backs it with <c>ApplicationData.LocalSettings</c> or a JSON file; tests use
/// <see cref="InMemorySettingsStore"/>. Implementations must be safe to call from any thread.
/// </summary>
public interface ISettingsStore
{
    /// <summary>The stored string, or null when nothing is stored under <paramref name="key"/>.</summary>
    string? Get(string key);

    /// <summary>Stores <paramref name="value"/>; null removes the key.</summary>
    void Set(string key, string? value);
}

/// <summary>An <see cref="ISettingsStore"/> that lives in memory, for tests and previews.</summary>
public sealed class InMemorySettingsStore : ISettingsStore
{
    private readonly ConcurrentDictionary<string, string> _values = new(StringComparer.Ordinal);

    public string? Get(string key) => _values.TryGetValue(key, out var value) ? value : null;

    public void Set(string key, string? value)
    {
        if (value is null) _values.TryRemove(key, out _);
        else _values[key] = value;
    }

    /// <summary>Every stored key and value (tests check that no secret is ever stored).</summary>
    public IReadOnlyDictionary<string, string> Snapshot() => new Dictionary<string, string>(_values, StringComparer.Ordinal);
}

/// <summary>Typed helpers over <see cref="ISettingsStore"/>, matching UserDefaults' bool reading.</summary>
public static class SettingsStoreExtensions
{
    /// <summary>True only for a stored "true" (or "1"/"yes"); anything else, or nothing, is false (as <c>UserDefaults.bool(forKey:)</c>).</summary>
    public static bool GetBool(this ISettingsStore store, string key) =>
        store.Get(key)?.Trim().ToLowerInvariant() is "true" or "1" or "yes";

    public static void SetBool(this ISettingsStore store, string key, bool value) =>
        store.Set(key, value ? "true" : "false");

    public static int? GetInt(this ISettingsStore store, string key) =>
        int.TryParse(store.Get(key), NumberStyles.Integer, CultureInfo.InvariantCulture, out var value) ? value : null;
}
