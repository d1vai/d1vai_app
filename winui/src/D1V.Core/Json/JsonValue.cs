using System.Globalization;
using System.Text.Json;

namespace D1V.Core.Json;

public enum JsonType { Null, Bool, Number, String, Array, Object }

/// <summary>
/// Arbitrary JSON (tool arguments, result details, provider parameters), with the same accessors
/// as the Swift app's <c>JSONValue</c>. Immutable, with structural equality.
/// </summary>
public sealed class JsonValue : IEquatable<JsonValue>
{
    public static readonly JsonValue Null = new(JsonType.Null, null);
    public static readonly JsonValue True = new(JsonType.Bool, true);
    public static readonly JsonValue False = new(JsonType.Bool, false);

    public JsonType Kind { get; }
    private readonly object? _value;

    private JsonValue(JsonType kind, object? value)
    {
        Kind = kind;
        _value = value;
    }

    public static JsonValue String(string value) => new(JsonType.String, value);
    public static JsonValue Number(double value) => new(JsonType.Number, value);
    public static JsonValue Bool(bool value) => value ? True : False;
    public static JsonValue Array(IEnumerable<JsonValue> items) => new(JsonType.Array, items.ToArray());
    public static JsonValue Array(params JsonValue[] items) => new(JsonType.Array, items.ToArray());

    public static JsonValue Object(IEnumerable<KeyValuePair<string, JsonValue>> members)
    {
        var dict = new Dictionary<string, JsonValue>(StringComparer.Ordinal);
        foreach (var (key, value) in members) dict[key] = value;
        return new(JsonType.Object, dict);
    }

    /// <summary>An object from key/value pairs: <c>JsonValue.Object(("path", "a.rs"), ("line", 3))</c>.</summary>
    public static JsonValue Object(params (string Key, JsonValue Value)[] members) =>
        Object(members.Select(m => new KeyValuePair<string, JsonValue>(m.Key, m.Value)));

    public static implicit operator JsonValue(string value) => String(value);
    public static implicit operator JsonValue(int value) => Number(value);
    public static implicit operator JsonValue(long value) => Number(value);
    public static implicit operator JsonValue(double value) => Number(value);
    public static implicit operator JsonValue(bool value) => Bool(value);

    public bool IsNull => Kind == JsonType.Null;

    public JsonValue? this[string key] =>
        Kind == JsonType.Object && ((Dictionary<string, JsonValue>)_value!).TryGetValue(key, out var v) ? v : null;

    public IReadOnlyDictionary<string, JsonValue>? ObjectValue =>
        Kind == JsonType.Object ? (Dictionary<string, JsonValue>)_value! : null;

    public IReadOnlyList<JsonValue>? ArrayValue => Kind == JsonType.Array ? (JsonValue[])_value! : null;

    public double? DoubleValue => Kind == JsonType.Number ? (double)_value! : null;

    /// <summary>Strings as they are; integral numbers without decimals; booleans as true/false.</summary>
    public string? StringValue => Kind switch
    {
        JsonType.String => (string)_value!,
        JsonType.Number => FormatNumber((double)_value!),
        JsonType.Bool => (bool)_value! ? "true" : "false",
        _ => null,
    };

    public long? IntValue => Kind switch
    {
        JsonType.Number => (long)(double)_value!,
        JsonType.String => long.TryParse((string)_value!, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n) ? n : null,
        _ => null,
    };

    public bool? BoolValue => Kind == JsonType.Bool ? (bool)_value! : null;

    private static string FormatNumber(double v) =>
        Math.Round(v) == v && Math.Abs(v) < 9.2e18 ? ((long)v).ToString(CultureInfo.InvariantCulture) : v.ToString("R", CultureInfo.InvariantCulture);

    public bool Equals(JsonValue? other)
    {
        if (other is null || other.Kind != Kind) return false;
        switch (Kind)
        {
            case JsonType.Null: return true;
            case JsonType.Bool: return (bool)_value! == (bool)other._value!;
            case JsonType.Number: return (double)_value! == (double)other._value!;
            case JsonType.String: return (string)_value! == (string)other._value!;
            case JsonType.Array:
                var a = (JsonValue[])_value!;
                var b = (JsonValue[])other._value!;
                return a.Length == b.Length && a.Zip(b).All(p => p.First.Equals(p.Second));
            default:
                var x = (Dictionary<string, JsonValue>)_value!;
                var y = (Dictionary<string, JsonValue>)other._value!;
                return x.Count == y.Count && x.All(kv => y.TryGetValue(kv.Key, out var o) && kv.Value.Equals(o));
        }
    }

    public override bool Equals(object? obj) => obj is JsonValue other && Equals(other);

    public override int GetHashCode() => Kind switch
    {
        JsonType.Null => 0,
        JsonType.Array => HashCode.Combine(Kind, ((JsonValue[])_value!).Length),
        JsonType.Object => HashCode.Combine(Kind, ((Dictionary<string, JsonValue>)_value!).Count),
        _ => HashCode.Combine(Kind, _value),
    };

    public static bool operator ==(JsonValue? a, JsonValue? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(JsonValue? a, JsonValue? b) => !(a == b);

    public static JsonValue From(JsonElement element) => element.ValueKind switch
    {
        System.Text.Json.JsonValueKind.String => String(element.GetString()!),
        System.Text.Json.JsonValueKind.Number => Number(element.GetDouble()),
        System.Text.Json.JsonValueKind.True => True,
        System.Text.Json.JsonValueKind.False => False,
        System.Text.Json.JsonValueKind.Array => Array(element.EnumerateArray().Select(From)),
        System.Text.Json.JsonValueKind.Object => Object(element.EnumerateObject().Select(p => new KeyValuePair<string, JsonValue>(p.Name, From(p.Value)))),
        _ => Null,
    };

    public void WriteTo(Utf8JsonWriter writer)
    {
        switch (Kind)
        {
            case JsonType.Null: writer.WriteNullValue(); break;
            case JsonType.Bool: writer.WriteBooleanValue((bool)_value!); break;
            case JsonType.Number:
                var d = (double)_value!;
                if (Math.Round(d) == d && Math.Abs(d) < 9.2e18) writer.WriteNumberValue((long)d);
                else writer.WriteNumberValue(d);
                break;
            case JsonType.String: writer.WriteStringValue((string)_value!); break;
            case JsonType.Array:
                writer.WriteStartArray();
                foreach (var item in (JsonValue[])_value!) item.WriteTo(writer);
                writer.WriteEndArray();
                break;
            default:
                writer.WriteStartObject();
                foreach (var (key, value) in ((Dictionary<string, JsonValue>)_value!).OrderBy(kv => kv.Key, StringComparer.Ordinal))
                {
                    writer.WritePropertyName(key);
                    value.WriteTo(writer);
                }
                writer.WriteEndObject();
                break;
        }
    }

    public string ToJson() => Wire.Write(WriteTo);
    public static JsonValue Parse(string json)
    {
        using var doc = JsonDocument.Parse(json);
        return From(doc.RootElement);
    }

    public override string ToString() => ToJson();
}
