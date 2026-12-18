using System.Buffers;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Json;

/// <summary>Thrown when a JSON value does not have the shape a wire type needs.</summary>
public sealed class WireFormatException(string message) : Exception(message);

/// <summary>
/// A type with a hand-written wire form. Readers are tolerant the way the Swift decoders are:
/// unknown members are ignored, <c>#[serde(default)]</c> members may be missing, and JSON
/// <c>null</c> reads as absent. Writers follow the Rust serde attributes member by member
/// (what is skipped when empty or absent). No reflection: safe for trimming and native AOT.
/// </summary>
public interface IWire<TSelf> where TSelf : IWire<TSelf>
{
    static abstract TSelf Read(JsonElement element);
    void Write(Utf8JsonWriter writer);
}

public static class Wire
{
    /// <summary>One line, no escaping of non-ASCII or "/" (like the Swift encoder's <c>.withoutEscapingSlashes</c>).</summary>
    public static readonly JsonWriterOptions WriterOptions = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Indented = false,
    };

    public static readonly JsonDocumentOptions DocumentOptions = new() { MaxDepth = 256 };

    public static string Write(Action<Utf8JsonWriter> write)
    {
        var buffer = new ArrayBufferWriter<byte>(256);
        using (var writer = new Utf8JsonWriter(buffer, WriterOptions)) write(writer);
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    public static string Encode<T>(T value) where T : IWire<T> => Write(value.Write);

    public static T Decode<T>(string json) where T : IWire<T>
    {
        using var doc = Parse(json);
        return T.Read(doc.RootElement);
    }

    public static T Decode<T>(ReadOnlySpan<byte> utf8) where T : IWire<T>
    {
        using var doc = JsonDocument.Parse(utf8.ToArray(), DocumentOptions);
        return T.Read(doc.RootElement);
    }

    public static JsonDocument Parse(string json)
    {
        try { return JsonDocument.Parse(json, DocumentOptions); }
        catch (JsonException e) { throw new WireFormatException("not JSON: " + e.Message); }
    }

    public static ValueList<T> DecodeList<T>(string json) where T : IWire<T>
    {
        using var doc = Parse(json);
        return ReadList(doc.RootElement, T.Read);
    }

    public static string EncodeList<T>(IEnumerable<T> items) where T : IWire<T> =>
        Write(w => { w.WriteStartArray(); foreach (var i in items) i.Write(w); w.WriteEndArray(); });

    public static ValueList<T> ReadList<T>(JsonElement element, Func<JsonElement, T> read)
    {
        if (element.ValueKind != JsonValueKind.Array) throw new WireFormatException("expected an array");
        var list = new List<T>(element.GetArrayLength());
        foreach (var item in element.EnumerateArray()) list.Add(read(item));
        return list;
    }

    // MARK: Reading members

    /// <summary>The member, or false when it is missing or null.</summary>
    public static bool Has(this JsonElement e, string name, out JsonElement value)
    {
        if (e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out value) && value.ValueKind != JsonValueKind.Null) return true;
        value = default;
        return false;
    }

    public static JsonElement Member(this JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object) throw new WireFormatException($"expected an object with \"{name}\"");
        if (!e.Has(name, out var v)) throw new WireFormatException($"missing \"{name}\"");
        return v;
    }

    public static string Str(this JsonElement e, string name)
    {
        var v = e.Member(name);
        return v.ValueKind == JsonValueKind.String ? v.GetString()! : throw new WireFormatException($"\"{name}\" is not a string");
    }

    public static string? OptStr(this JsonElement e, string name) =>
        e.Has(name, out var v) ? (v.ValueKind == JsonValueKind.String ? v.GetString() : throw new WireFormatException($"\"{name}\" is not a string")) : null;

    public static string StrOr(this JsonElement e, string name, string fallback) => e.OptStr(name) ?? fallback;

    public static long Long(this JsonElement e, string name) => AsLong(e.Member(name), name);

    public static long? OptLong(this JsonElement e, string name) => e.Has(name, out var v) ? AsLong(v, name) : null;

    public static long LongOr(this JsonElement e, string name, long fallback) => e.OptLong(name) ?? fallback;

    public static double Double(this JsonElement e, string name) =>
        e.Member(name) is { ValueKind: JsonValueKind.Number } v ? v.GetDouble() : throw new WireFormatException($"\"{name}\" is not a number");

    public static double DoubleOr(this JsonElement e, string name, double fallback) =>
        e.Has(name, out var v) ? (v.ValueKind == JsonValueKind.Number ? v.GetDouble() : throw new WireFormatException($"\"{name}\" is not a number")) : fallback;

    public static bool Bool(this JsonElement e, string name) => AsBool(e.Member(name), name);

    public static bool? OptBool(this JsonElement e, string name) => e.Has(name, out var v) ? AsBool(v, name) : null;

    public static bool BoolOr(this JsonElement e, string name, bool fallback) => e.OptBool(name) ?? fallback;

    public static ValueList<T> List<T>(this JsonElement e, string name, Func<JsonElement, T> read) => ReadList(e.Member(name), read);

    public static ValueList<T> ListOr<T>(this JsonElement e, string name, Func<JsonElement, T> read) =>
        e.Has(name, out var v) ? ReadList(v, read) : ValueList<T>.Empty;

    public static ValueList<string> Strings(this JsonElement e, string name) => e.List(name, ReadString);
    public static ValueList<string> StringsOr(this JsonElement e, string name) => e.ListOr(name, ReadString);

    public static JsonValue? OptJson(this JsonElement e, string name) => e.Has(name, out var v) ? JsonValue.From(v) : null;

    public static T Obj<T>(this JsonElement e, string name) where T : IWire<T> => T.Read(e.Member(name));
    public static T? OptObj<T>(this JsonElement e, string name) where T : class, IWire<T> => e.Has(name, out var v) ? T.Read(v) : null;

    public static string ReadString(JsonElement v) =>
        v.ValueKind == JsonValueKind.String ? v.GetString()! : throw new WireFormatException("expected a string");

    public static long AsLong(JsonElement v, string name)
    {
        if (v.ValueKind != JsonValueKind.Number) throw new WireFormatException($"\"{name}\" is not a number");
        if (v.TryGetInt64(out var n)) return n;
        if (v.TryGetUInt64(out var u)) return unchecked((long)u);
        var d = v.GetDouble();
        if (Math.Round(d) == d) return (long)d;
        throw new WireFormatException($"\"{name}\" is not an integer");
    }

    private static bool AsBool(JsonElement v, string name) => v.ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        _ => throw new WireFormatException($"\"{name}\" is not a boolean"),
    };

    // MARK: Writing members

    public static void Opt(this Utf8JsonWriter w, string name, string? value)
    {
        if (value is not null) w.WriteString(name, value);
    }

    public static void Opt(this Utf8JsonWriter w, string name, long? value)
    {
        if (value is { } v) w.WriteNumber(name, v);
    }

    public static void Opt(this Utf8JsonWriter w, string name, bool? value)
    {
        if (value is { } v) w.WriteBoolean(name, v);
    }

    public static void Opt(this Utf8JsonWriter w, string name, JsonValue? value)
    {
        if (value is null) return;
        w.WritePropertyName(name);
        value.WriteTo(w);
    }

    public static void Json(this Utf8JsonWriter w, string name, JsonValue value)
    {
        w.WritePropertyName(name);
        value.WriteTo(w);
    }

    public static void Obj<T>(this Utf8JsonWriter w, string name, T value) where T : IWire<T>
    {
        w.WritePropertyName(name);
        value.Write(w);
    }

    public static void OptObj<T>(this Utf8JsonWriter w, string name, T? value) where T : class, IWire<T>
    {
        if (value is null) return;
        w.WritePropertyName(name);
        value.Write(w);
    }

    public static void List<T>(this Utf8JsonWriter w, string name, IEnumerable<T> items) where T : IWire<T>
    {
        w.WritePropertyName(name);
        w.WriteStartArray();
        foreach (var item in items) item.Write(w);
        w.WriteEndArray();
    }

    /// <summary>Skipped when empty (<c>skip_serializing_if = "Vec::is_empty"</c>).</summary>
    public static void NonEmptyList<T>(this Utf8JsonWriter w, string name, IReadOnlyCollection<T> items) where T : IWire<T>
    {
        if (items.Count > 0) w.List(name, items);
    }

    public static void Strings(this Utf8JsonWriter w, string name, IEnumerable<string> items)
    {
        w.WritePropertyName(name);
        w.WriteStartArray();
        foreach (var item in items) w.WriteStringValue(item);
        w.WriteEndArray();
    }

    public static void Enum<T>(this Utf8JsonWriter w, string name, T value) where T : struct, System.Enum =>
        w.WriteString(name, EnumMap<T>.Instance.Name(value));

    public static void OptEnum<T>(this Utf8JsonWriter w, string name, T? value) where T : struct, System.Enum
    {
        if (value is { } v) w.Enum(name, v);
    }

    public static T Enum<T>(this JsonElement e, string name) where T : struct, System.Enum =>
        EnumMap<T>.Instance.Parse(e.Str(name));

    public static T EnumOr<T>(this JsonElement e, string name, T fallback) where T : struct, System.Enum =>
        e.OptStr(name) is { } s ? EnumMap<T>.Instance.Parse(s) : fallback;

    public static T? OptEnum<T>(this JsonElement e, string name) where T : struct, System.Enum =>
        e.OptStr(name) is { } s ? EnumMap<T>.Instance.Parse(s) : null;

    public static string WireName<T>(this T value) where T : struct, System.Enum => EnumMap<T>.Instance.Name(value);

    // MARK: Enums that keep a name this client does not know

    /// <summary>Like <see cref="Enum{T}(JsonElement, string)"/>; a name this client does not know is kept in <paramref name="names"/>.</summary>
    public static T Enum<T>(this JsonElement e, string name, WireEnumNames.Builder names) where T : struct, System.Enum =>
        names.Note(name, e.Str(name), EnumMap<T>.Instance);

    public static T EnumOr<T>(this JsonElement e, string name, T fallback, WireEnumNames.Builder names) where T : struct, System.Enum =>
        e.OptStr(name) is { } s ? names.Note(name, s, EnumMap<T>.Instance) : fallback;

    public static T? OptEnum<T>(this JsonElement e, string name, WireEnumNames.Builder names) where T : struct, System.Enum =>
        e.OptStr(name) is { } s ? names.Note(name, s, EnumMap<T>.Instance) : null;

    /// <summary>
    /// Writes an enum member. When the value is the enum's <c>Unknown</c> member and <paramref name="names"/>
    /// kept the daemon's word for <paramref name="name"/>, that word goes back, never "unknown".
    /// </summary>
    public static void Enum<T>(this Utf8JsonWriter w, string name, T value, WireEnumNames? names) where T : struct, System.Enum =>
        w.WriteString(name, EnumMap<T>.Instance.IsUnknown(value) && names?[name] is { } raw ? raw : EnumMap<T>.Instance.Name(value));

    public static void OptEnum<T>(this Utf8JsonWriter w, string name, T? value, WireEnumNames? names) where T : struct, System.Enum
    {
        if (value is { } v) w.Enum(name, v, names);
    }
}

/// <summary>
/// The wire words of enum members a record was read with that this client does not know (they read as the
/// enum's <c>Unknown</c>), by member name. Writing the record back sends those words unchanged, so a value a
/// newer daemon introduced round-trips instead of becoming "unknown". Compared by value.
/// </summary>
public sealed class WireEnumNames : IEquatable<WireEnumNames>
{
    private readonly SortedDictionary<string, string> _names;

    private WireEnumNames(SortedDictionary<string, string> names) => _names = names;

    /// <summary>The word read for <paramref name="member"/>, when this client did not know it.</summary>
    public string? this[string member] => _names.GetValueOrDefault(member);

    public IReadOnlyDictionary<string, string> All => _names;

    /// <summary>One record's names while it is read; <see cref="Build"/> gives null when every word was known.</summary>
    public sealed class Builder
    {
        private SortedDictionary<string, string>? _names;

        internal T Note<T>(string member, string word, EnumMap<T> map) where T : struct, Enum
        {
            if (map.Knows(word)) return map.Parse(word);
            (_names ??= new(StringComparer.Ordinal))[member] = word;
            return map.Parse(word);
        }

        public WireEnumNames? Build() => _names is null ? null : new WireEnumNames(_names);
    }

    public bool Equals(WireEnumNames? other) =>
        other is not null && _names.Count == other._names.Count && _names.All(p => other._names.TryGetValue(p.Key, out var v) && v == p.Value);

    public override bool Equals(object? obj) => Equals(obj as WireEnumNames);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        foreach (var (key, value) in _names) { hash.Add(key); hash.Add(value); }
        return hash.ToHashCode();
    }

    public override string ToString() => string.Join(", ", _names.Select(p => $"{p.Key}={p.Value}"));
}

/// <summary>
/// The snake_case names of a wire enum. A name this client does not know reads as the enum's
/// <c>Unknown</c> member (the Swift decoders' <c>.unknown</c>), so a newer daemon never breaks decoding.
/// </summary>
public sealed class EnumMap<T> where T : struct, Enum
{
    private readonly Dictionary<string, T> _byName = new(StringComparer.Ordinal);
    private readonly Dictionary<T, string> _byValue = new();
    private readonly T _unknown;

    public static EnumMap<T> Instance =>
        (EnumMap<T>)(WireEnums.Maps.TryGetValue(typeof(T), out var map) ? map : throw new InvalidOperationException($"{typeof(T).Name} has no wire names"));

    public EnumMap(T unknown, params (T Value, string Name)[] names)
    {
        _unknown = unknown;
        foreach (var (value, name) in names)
        {
            _byName[name] = value;
            _byValue[value] = name;
        }
        _byValue.TryAdd(unknown, "unknown");
    }

    public T Parse(string name) => _byName.TryGetValue(name, out var v) ? v : _unknown;
    public bool Knows(string name) => _byName.ContainsKey(name);
    public bool IsUnknown(T value) => EqualityComparer<T>.Default.Equals(value, _unknown);
    public string Name(T value) => _byValue.TryGetValue(value, out var n) ? n : "unknown";
    public IEnumerable<string> Names => _byName.Keys;
}
