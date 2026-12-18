using System.Text;

namespace D1V.Platform.Terminal.Vt;

/// <summary>What a <see cref="VtParser"/> reports. Implemented by <see cref="TerminalScreen"/>.</summary>
public interface IVtHandler
{
    /// <summary>A printable code point (already UTF-8 decoded).</summary>
    void Print(int codePoint);

    /// <summary>A C0 control (BEL, BS, HT, LF, VT, FF, CR, SO, SI …).</summary>
    void Execute(int control);

    /// <summary>A complete CSI sequence. <paramref name="privateMarker"/> is '?', '&gt;', '&lt;', '=' or 0.</summary>
    void CsiDispatch(VtParams parameters, char privateMarker, string intermediates, char final);

    /// <summary>A complete ESC sequence that is not CSI/OSC/DCS (ESC 7, ESC M, ESC ( B …).</summary>
    void EscDispatch(string intermediates, char final);

    /// <summary>An OSC string (without the terminator), e.g. "0;title".</summary>
    void OscDispatch(string data);
}

/// <summary>CSI parameters: up to 32 numbers, -1 where a parameter was left empty. Sub-parameters (':') are flattened.</summary>
public sealed class VtParams
{
    public const int Max = 32;
    private readonly int[] _values = new int[Max];
    private readonly bool[] _colon = new bool[Max];

    public int Count { get; private set; }

    public int this[int index] => index < Count ? _values[index] : -1;

    /// <summary>The parameter at <paramref name="index"/>, or <paramref name="fallback"/> when missing or 0 (VT "default" rule).</summary>
    public int Get(int index, int fallback) => index < Count && _values[index] > 0 ? _values[index] : fallback;

    /// <summary>The parameter at <paramref name="index"/> or <paramref name="fallback"/> when missing (0 kept).</summary>
    public int GetOrDefault(int index, int fallback) => index < Count && _values[index] >= 0 ? _values[index] : fallback;

    /// <summary>True when the parameter at <paramref name="index"/> was introduced by ':' (a sub-parameter).</summary>
    public bool IsSubParameter(int index) => index < Count && _colon[index];

    internal void Reset() { Count = 0; }

    internal void Begin()
    {
        if (Count == 0) { _values[0] = -1; _colon[0] = false; Count = 1; }
    }

    internal void Digit(int digit)
    {
        Begin();
        ref var v = ref _values[Count - 1];
        v = v < 0 ? digit : Math.Min(v * 10 + digit, 65535);
    }

    internal void Next(bool colon)
    {
        Begin();
        if (Count >= Max) return;
        _values[Count] = -1;
        _colon[Count] = colon;
        Count++;
    }

    public override string ToString() => string.Join(';', Enumerable.Range(0, Count).Select(i => _values[i] < 0 ? "" : _values[i].ToString()));

    /// <summary>Builds parameters for tests.</summary>
    public static VtParams Of(params int[] values)
    {
        var p = new VtParams { Count = Math.Min(values.Length, Max) };
        for (var i = 0; i < p.Count; i++) p._values[i] = values[i];
        return p;
    }
}

/// <summary>
/// A DEC/ANSI escape-sequence parser (after Paul Williams' state machine) over a UTF-8 byte
/// stream. Keeps state across <see cref="Feed"/> calls, so a sequence or a multi-byte character
/// split between two reads is handled.
/// </summary>
public sealed class VtParser
{
    private enum State { Ground, Escape, EscapeIntermediate, CsiEntry, CsiParam, CsiIntermediate, CsiIgnore, Osc, OscEscape, IgnoreString, IgnoreStringEscape }

    private const int MaxOscLength = 64 * 1024;

    private readonly IVtHandler _handler;
    private readonly Decoder _decoder = new UTF8Encoding(false, false).GetDecoder();
    private readonly VtParams _params = new();
    private readonly StringBuilder _intermediates = new();
    private readonly StringBuilder _osc = new();
    private char[] _chars = new char[4096];
    private State _state = State.Ground;
    private char _private;
    private char _highSurrogate;

    public VtParser(IVtHandler handler) => _handler = handler;

    public void Feed(ReadOnlySpan<byte> bytes)
    {
        if (bytes.IsEmpty) return;
        var needed = _decoder.GetCharCount(bytes, flush: false);
        if (needed > _chars.Length) _chars = new char[Math.Max(needed, _chars.Length * 2)];
        var count = _decoder.GetChars(bytes, _chars, flush: false);
        Feed(_chars.AsSpan(0, count));
    }

    public void Feed(string text) => Feed(text.AsSpan());

    public void Feed(ReadOnlySpan<char> chars)
    {
        foreach (var ch in chars)
        {
            if (char.IsHighSurrogate(ch)) { _highSurrogate = ch; continue; }
            int cp;
            if (char.IsLowSurrogate(ch) && _highSurrogate != 0) { cp = char.ConvertToUtf32(_highSurrogate, ch); _highSurrogate = '\0'; }
            else { _highSurrogate = '\0'; cp = ch; }
            Step(cp);
        }
    }

    private void Step(int c)
    {
        // Anywhere: CAN and SUB abort a sequence; ESC starts a new one (except inside strings, handled below).
        if (_state is not (State.Osc or State.OscEscape or State.IgnoreString or State.IgnoreStringEscape))
        {
            if (c is 0x18 or 0x1A) { _state = State.Ground; return; }
            if (c == 0x1B) { EnterEscape(); return; }
            if (c == 0x9B) { EnterCsi(); return; }
            if (c == 0x9D) { _osc.Clear(); _state = State.Osc; return; }
            if (c is 0x90 or 0x98 or 0x9E or 0x9F) { _state = State.IgnoreString; return; }
        }

        switch (_state)
        {
            case State.Ground:
                if (c < 0x20) _handler.Execute(c);
                else if (c == 0x7F || (c >= 0x80 && c < 0xA0)) { }
                else _handler.Print(c);
                break;

            case State.Escape:
                if (c < 0x20) { _handler.Execute(c); break; }
                switch (c)
                {
                    case '[': EnterCsi(); break;
                    case ']': _osc.Clear(); _state = State.Osc; break;
                    case 'P': case 'X': case '^': case '_': _state = State.IgnoreString; break;
                    default:
                        if (c is >= 0x20 and <= 0x2F) { _intermediates.Append((char)c); _state = State.EscapeIntermediate; }
                        else if (c is >= 0x30 and <= 0x7E) { _handler.EscDispatch("", (char)c); _state = State.Ground; }
                        else _state = State.Ground;
                        break;
                }
                break;

            case State.EscapeIntermediate:
                if (c < 0x20) _handler.Execute(c);
                else if (c is >= 0x20 and <= 0x2F) _intermediates.Append((char)c);
                else if (c is >= 0x30 and <= 0x7E) { _handler.EscDispatch(_intermediates.ToString(), (char)c); _state = State.Ground; }
                else _state = State.Ground;
                break;

            case State.CsiEntry:
            case State.CsiParam:
                if (c < 0x20) { _handler.Execute(c); break; }
                if (c is >= '0' and <= '9') { _params.Digit(c - '0'); _state = State.CsiParam; }
                else if (c == ';') { _params.Next(false); _state = State.CsiParam; }
                else if (c == ':') { _params.Next(true); _state = State.CsiParam; }
                else if (c is >= '<' and <= '?')
                {
                    if (_state == State.CsiEntry) { _private = (char)c; _state = State.CsiParam; }
                    else _state = State.CsiIgnore;
                }
                else if (c is >= 0x20 and <= 0x2F) { _intermediates.Append((char)c); _state = State.CsiIntermediate; }
                else if (c is >= 0x40 and <= 0x7E) DispatchCsi((char)c);
                else _state = State.CsiIgnore;
                break;

            case State.CsiIntermediate:
                if (c < 0x20) _handler.Execute(c);
                else if (c is >= 0x20 and <= 0x2F) _intermediates.Append((char)c);
                else if (c is >= 0x40 and <= 0x7E) DispatchCsi((char)c);
                else _state = State.CsiIgnore;
                break;

            case State.CsiIgnore:
                if (c < 0x20) _handler.Execute(c);
                else if (c is >= 0x40 and <= 0x7E) _state = State.Ground;
                break;

            case State.Osc:
                if (c == 0x07 || c == 0x9C) { DispatchOsc(); }
                else if (c == 0x1B) _state = State.OscEscape;
                else if (c is 0x18 or 0x1A) _state = State.Ground;
                else if (c >= 0x20 && _osc.Length < MaxOscLength) _osc.Append(char.ConvertFromUtf32(c));
                break;

            case State.OscEscape:
                if (c == '\\') DispatchOsc();
                else { DispatchOsc(); EnterEscape(); Step(c); }
                break;

            case State.IgnoreString:
                if (c == 0x1B) _state = State.IgnoreStringEscape;
                else if (c is 0x9C or 0x18 or 0x1A) _state = State.Ground;
                break;

            case State.IgnoreStringEscape:
                _state = c == '\\' ? State.Ground : State.IgnoreString;
                break;
        }
    }

    private void EnterEscape()
    {
        _intermediates.Clear();
        _state = State.Escape;
    }

    private void EnterCsi()
    {
        _params.Reset();
        _intermediates.Clear();
        _private = '\0';
        _state = State.CsiEntry;
    }

    private void DispatchCsi(char final)
    {
        _state = State.Ground;
        _handler.CsiDispatch(_params, _private, _intermediates.ToString(), final);
    }

    private void DispatchOsc()
    {
        _state = State.Ground;
        _handler.OscDispatch(_osc.ToString());
        _osc.Clear();
    }
}
