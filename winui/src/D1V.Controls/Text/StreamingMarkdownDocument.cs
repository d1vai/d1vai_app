namespace D1V.Controls.Text;

/// <summary>What one <see cref="StreamingMarkdownDocument.Append"/> changed.</summary>
/// <param name="NewSettledBlocks">Blocks that became settled with this append, in order (usually empty).</param>
/// <param name="Tail">The blocks of the unsettled tail, parsed again.</param>
public readonly record struct StreamingUpdate(IReadOnlyList<MarkdownBlock> NewSettledBlocks, IReadOnlyList<MarkdownBlock> Tail);

/// <summary>
/// Markdown that arrives in deltas. The text is split by <see cref="LiveMarkdownSplitter"/> into a
/// settled head, whose blocks never change again, and an unsettled tail that is parsed again on
/// every append. Settled text is parsed once, chunk by chunk as the cut moves forward, so the work
/// per delta is bounded by the tail length (about <see cref="LiveMarkdownSplitter.MinimumTail"/>
/// plus the last block), not by the length of the answer.
/// </summary>
public sealed class StreamingMarkdownDocument
{
    private char[] _buffer = new char[1024];
    private int _length;
    private readonly LiveMarkdownSplitter _splitter;
    private readonly List<MarkdownBlock> _settled = new();
    private IReadOnlyList<MarkdownBlock> _tail = Array.Empty<MarkdownBlock>();
    private bool _tailStale;
    private IReadOnlyList<MarkdownBlock> _lastSettled = Array.Empty<MarkdownBlock>();

    public StreamingMarkdownDocument(int minimumTail = 2_048)
    {
        _splitter = new LiveMarkdownSplitter { MinimumTail = minimumTail };
    }

    /// <summary>UTF-16 length of the settled head.</summary>
    public int SettledLength { get; private set; }

    public int Length => _length;
    public IReadOnlyList<MarkdownBlock> SettledBlocks => _settled;

    /// <summary>The blocks of the unsettled tail, parsed when read after appends (not once per append).</summary>
    public IReadOnlyList<MarkdownBlock> TailBlocks
    {
        get
        {
            if (_tailStale)
            {
                _tailStale = false;
                var tailText = new string(_buffer, SettledLength, _length - SettledLength);
                ParsedCharacters += tailText.Length;
                TailParses++;
                _tail = MarkdownDocument.Parse(tailText);
            }
            return _tail;
        }
    }

    /// <summary>How often the tail was parsed (tests: a view that coalesces renders parses it once per render, not per delta).</summary>
    public int TailParses { get; private set; }

    /// <summary>Characters handed to the block parser so far (for tests and perf numbers).</summary>
    public long ParsedCharacters { get; private set; }

    public string Text => new(_buffer, 0, _length);

    public ReadOnlySpan<char> Span => _buffer.AsSpan(0, _length);

    public StreamingUpdate Append(string delta)
    {
        AppendDeferred(delta);
        var settled = _lastSettled;
        _lastSettled = Array.Empty<MarkdownBlock>();
        return new StreamingUpdate(settled, TailBlocks);
    }

    /// <summary>
    /// Adds a delta without parsing the tail: settled chunks are parsed as the cut moves, the tail
    /// only when <see cref="TailBlocks"/> is read. A view that renders a few times a second calls
    /// this for every delta and reads the blocks when it renders.
    /// </summary>
    public void AppendDeferred(string delta)
    {
        if (string.IsNullOrEmpty(delta)) return;
        EnsureCapacity(_length + delta.Length);
        delta.CopyTo(0, _buffer, _length, delta.Length);
        _length += delta.Length;
        _tailStale = true;
        if (_splitter.Advance(Span, SettledLength) is { } cut && cut > SettledLength)
        {
            var chunk = new string(_buffer, SettledLength, cut - SettledLength);
            ParsedCharacters += chunk.Length;
            var blocks = MarkdownDocument.Parse(chunk);
            _settled.AddRange(blocks);
            _lastSettled = _lastSettled.Count == 0 ? blocks : _lastSettled.Concat(blocks).ToList();
            SettledLength = cut;
        }
    }

    /// <summary>Replaces the whole text (a reset or a non-append edit).</summary>
    public void SetText(string text)
    {
        _length = 0;
        SettledLength = 0;
        _settled.Clear();
        _tail = Array.Empty<MarkdownBlock>();
        _tailStale = false;
        _lastSettled = Array.Empty<MarkdownBlock>();
        _splitter.Reset();
        Append(text);
    }

    /// <summary>All blocks, as a single parse of the whole text would give them.</summary>
    public IReadOnlyList<MarkdownBlock> AllBlocks => _settled.Concat(TailBlocks).ToList();

    private void EnsureCapacity(int needed)
    {
        if (needed <= _buffer.Length) return;
        var size = _buffer.Length;
        while (size < needed) size *= 2;
        Array.Resize(ref _buffer, size);
    }
}
