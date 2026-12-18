using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Controls.Markdown;

/// <summary>
/// Renders chat Markdown natively: headings, paragraphs with emphasis, inline code and links,
/// ordered, unordered and task lists, quotes, tables, fenced code with highlighting and a copy
/// button, rules, and images as links. Selection runs across the whole answer (see
/// <see cref="MarkdownSelection"/>). Parsed blocks are cached by text, so a row recycled by a
/// virtualizing list does not parse again.
/// </summary>
public sealed class MarkdownView : D1VControl
{
    public static readonly DependencyProperty TextProperty = Register<MarkdownView, string>(nameof(Text), "");
    public static readonly DependencyProperty MarkdownStyleProperty = Register<MarkdownView, MarkdownStyle>(nameof(MarkdownStyle), MarkdownStyle.Workbench);

    private readonly MarkdownSelection _selection;

    public MarkdownView()
    {
        _selection = MarkdownSelection.Enable(this);
    }

    public string Text { get => (string)GetValue(TextProperty); set => SetValue(TextProperty, value); }
    public MarkdownStyle MarkdownStyle { get => (MarkdownStyle)GetValue(MarkdownStyleProperty); set => SetValue(MarkdownStyleProperty, value); }

    /// <summary>The selection across the answer's blocks (for a host's own Copy command).</summary>
    public MarkdownSelection Selection => _selection;

    protected override UIElement Build()
    {
        var style = MarkdownStyle ?? MarkdownStyle.Workbench;
        var renderer = new MarkdownRenderer(Palette, style) { TextMenu = _selection.Menu };
        var panel = new StackPanel { Spacing = style.BlockSpacing };
        var blocks = MarkdownCache.Blocks(Text ?? "");
        for (var i = 0; i < blocks.Count; i++) panel.Children.Add(renderer.Render(blocks[i], i == 0));
        return panel;
    }
}

/// <summary>
/// Markdown that streams in: call <see cref="Append"/> for each delta (hundreds a second are fine).
/// Blocks that settled (see <see cref="StreamingMarkdownDocument"/>) are rendered once and kept;
/// only the elements of the unsettled tail are replaced, from the first block that changed, and the
/// paragraph that is growing keeps its text block and is refilled in place.
/// </summary>
/// <remarks>
/// Renders are throttled to at most one per <see cref="RenderInterval"/>, however many deltas arrive:
/// every render of the tail makes new text elements, and the ones it replaces are native XAML objects
/// that live until their managed wrappers are collected. Rendering on every frame of a long answer
/// made tens of thousands of them per minute; the managed heap stayed small, so the collector seldom
/// ran and the process grew by hundreds of megabytes. The tail is parsed once per render, not per delta.
/// </remarks>
public sealed class StreamingMarkdownView : UserControl
{
    /// <summary>Shortest time between two renders of the tail while text streams.</summary>
    public static TimeSpan RenderInterval { get; set; } = TimeSpan.FromMilliseconds(80);

    private readonly StackPanel _root;
    private readonly StackPanel _settledPanel;
    private readonly StackPanel _tailPanel;
    private readonly MarkdownSelection _selection;
    private StreamingMarkdownDocument _document = new();
    private readonly List<MarkdownBlock> _renderedTail = new();
    private int _renderedSettled;
    private bool _scheduled;
    private long _lastRender;
    private DispatcherQueueTimer? _timer;
    private MarkdownStyle _style = MarkdownStyle.Workbench;
    private ElementTheme _theme;

    public StreamingMarkdownView()
    {
        IsTabStop = false;
        _settledPanel = new StackPanel();
        _tailPanel = new StackPanel();
        _root = new StackPanel();
        _root.Children.Add(_settledPanel);
        _root.Children.Add(_tailPanel);
        Content = _root;
        ApplySpacing();
        _selection = MarkdownSelection.Enable(this);
        _theme = ActualTheme;
        ActualThemeChanged += (_, _) =>
        {
            if (_theme == ActualTheme) return;
            _theme = ActualTheme;
            RebuildAll();
        };
        // Off screen: no timer keeps the view (or its dispatcher queue entry) alive; the next append catches up.
        Unloaded += (_, _) => StopTimer();
    }

    /// <summary>Elements created so far (for perf tests: a full rebuild per delta would grow this quadratically).</summary>
    public long ElementsCreated { get; private set; }

    /// <summary>Renders of the tail so far (perf checks: bounded by time, not by the number of deltas).</summary>
    public long Renders { get; private set; }

    public StreamingMarkdownDocument Document => _document;

    public MarkdownStyle MarkdownStyle
    {
        get => _style;
        set
        {
            _style = value;
            ApplySpacing();
            RebuildAll();
        }
    }

    /// <summary>The whole text; setting it starts over (use <see cref="Append"/> while streaming). Empty releases every element.</summary>
    public string Text
    {
        get => _document.Text;
        set
        {
            _document = new StreamingMarkdownDocument();
            _document.AppendDeferred(value ?? "");
            StopTimer();
            RebuildAll();
        }
    }

    /// <summary>Adds a delta; the view updates on a later dispatcher turn (or on <see cref="Flush"/>).</summary>
    public void Append(string delta)
    {
        if (string.IsNullOrEmpty(delta)) return;
        _document.AppendDeferred(delta);
        if (_scheduled) return;
        _scheduled = true;
        var queue = DispatcherQueue ?? DispatcherQueue.GetForCurrentThread();
        if (queue is null) { Flush(); return; }
        var wait = _lastRender + (long)RenderInterval.TotalMilliseconds - Environment.TickCount64;
        if (wait <= 0)
        {
            if (!queue.TryEnqueue(DispatcherQueuePriority.Normal, Flush)) Flush();
            return;
        }
        _timer ??= CreateTimer(queue);
        _timer.Interval = TimeSpan.FromMilliseconds(wait);
        _timer.Start();
    }

    private DispatcherQueueTimer CreateTimer(DispatcherQueue queue)
    {
        var timer = queue.CreateTimer();
        timer.IsRepeating = false;
        timer.Tick += OnTimer;
        return timer;
    }

    private void OnTimer(DispatcherQueueTimer sender, object args)
    {
        sender.Stop();
        if (_scheduled) Flush();
    }

    private void StopTimer() => _timer?.Stop();

    /// <summary>Brings the elements up to date with the document now.</summary>
    public void Flush()
    {
        _scheduled = false;
        _lastRender = Environment.TickCount64;
        Renders++;
        var renderer = Renderer();
        var settled = _document.SettledBlocks;
        // Blocks that settled: move their elements over from the tail when they were rendered there.
        while (_renderedSettled < settled.Count)
        {
            var block = settled[_renderedSettled];
            if (_renderedTail.Count > 0 && _renderedTail[0].Equals(block) && _tailPanel.Children.Count > 0)
            {
                var element = _tailPanel.Children[0];
                _tailPanel.Children.RemoveAt(0);
                _renderedTail.RemoveAt(0);
                _settledPanel.Children.Add(element);
            }
            else
            {
                _settledPanel.Children.Add(Create(renderer, block, _renderedSettled == 0));
            }
            _renderedSettled++;
        }
        // The tail: keep the elements of the leading blocks that did not change.
        var tail = _document.TailBlocks;
        var keep = 0;
        while (keep < tail.Count && keep < _renderedTail.Count && keep < _tailPanel.Children.Count && tail[keep].Equals(_renderedTail[keep])) keep++;
        // The first changed block is usually the paragraph being written: refill it in place.
        if (keep < tail.Count && keep < _renderedTail.Count && keep < _tailPanel.Children.Count && renderer.TryUpdate(_tailPanel.Children[keep], tail[keep]))
        {
            _renderedTail[keep] = tail[keep];
            keep++;
        }
        while (_tailPanel.Children.Count > keep) _tailPanel.Children.RemoveAt(_tailPanel.Children.Count - 1);
        _renderedTail.RemoveRange(keep, _renderedTail.Count - keep);
        for (var i = keep; i < tail.Count; i++)
        {
            _tailPanel.Children.Add(Create(renderer, tail[i], _renderedSettled == 0 && i == 0));
            _renderedTail.Add(tail[i]);
        }
        _tailPanel.Visibility = _tailPanel.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private UIElement Create(MarkdownRenderer renderer, MarkdownBlock block, bool first)
    {
        ElementsCreated++;
        return renderer.Render(block, first);
    }

    private MarkdownRenderer Renderer() => new(D1VPalette.For(ActualTheme), _style) { TextMenu = _selection.Menu };

    private void RebuildAll()
    {
        _settledPanel.Children.Clear();
        _tailPanel.Children.Clear();
        _renderedTail.Clear();
        _renderedSettled = 0;
        Flush();
    }

    private void ApplySpacing()
    {
        _root.Spacing = _style.BlockSpacing;
        _settledPanel.Spacing = _style.BlockSpacing;
        _tailPanel.Spacing = _style.BlockSpacing;
    }
}

/// <summary>Parsed blocks by text, bounded, so recycled rows do not parse again.</summary>
internal static class MarkdownCache
{
    private static readonly Dictionary<string, IReadOnlyList<MarkdownBlock>> Cache = new();
    private static readonly LinkedList<string> Order = new();
    private static long _size;
    private const long Budget = 4_000_000;

    public static IReadOnlyList<MarkdownBlock> Blocks(string text)
    {
        lock (Cache)
        {
            if (Cache.TryGetValue(text, out var hit)) return hit;
        }
        var blocks = MarkdownDocument.Parse(text);
        lock (Cache)
        {
            if (!Cache.ContainsKey(text))
            {
                Cache[text] = blocks;
                Order.AddLast(text);
                _size += text.Length;
                while (_size > Budget && Order.First is { } oldest)
                {
                    Order.RemoveFirst();
                    Cache.Remove(oldest.Value);
                    _size -= oldest.Value.Length;
                }
            }
        }
        return blocks;
    }
}
