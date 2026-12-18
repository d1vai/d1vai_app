using System.Collections.ObjectModel;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Common;

/// <summary>
/// A virtualizing list of plain row records (ItemsRepeater over a stack layout): only the rows on
/// screen have elements, and elements are recycled by row kind. <see cref="Update"/> takes the new
/// rows and changes only what differs: rows at the same position with the same key are replaced
/// in place when their value changed (one element rebound); any other change resets the list.
/// </summary>
public sealed partial class VirtualList : UserControl
{
    private readonly ObservableCollection<object> _items = [];
    private readonly ItemsRepeater _repeater;
    private readonly RowFactory _factory;

    /// <param name="kind">The recycling kind of a row (one element type per kind).</param>
    /// <param name="create">Makes an element for a kind.</param>
    /// <param name="bind">Shows a row in an element of its kind.</param>
    /// <param name="key">A row's identity.</param>
    public VirtualList(Func<object, string> kind, Func<string, FrameworkElement> create, Action<FrameworkElement, object> bind, Func<object, string> key,
        double spacing = 0)
    {
        Key = key;
        _factory = new RowFactory(kind, create, bind);
        _repeater = new ItemsRepeater
        {
            ItemsSource = _items,
            ItemTemplate = _factory,
            Layout = new StackLayout { Spacing = spacing },
            VerticalCacheLength = 2,
        };
        ScrollViewer = new ScrollViewer
        {
            Content = _repeater,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
        };
        Content = ScrollViewer;
        IsTabStop = false;
    }

    public ScrollViewer ScrollViewer { get; }

    public Func<object, string> Key { get; }

    public IReadOnlyList<object> Items => _items;

    public ItemsRepeater Repeater => _repeater;

    /// <summary>Elements made so far (perf: stays near the number of rows on screen).</summary>
    public int CreatedElements => _factory.Created;

    public int Binds => _factory.Binds;

    public void Update(IReadOnlyList<object> rows)
    {
        var sameShape = rows.Count == _items.Count;
        if (sameShape)
            for (var i = 0; i < rows.Count; i++)
                if (Key(rows[i]) != Key(_items[i])) { sameShape = false; break; }
        if (sameShape)
        {
            for (var i = 0; i < rows.Count; i++)
                if (!Equals(rows[i], _items[i])) _items[i] = rows[i];
            return;
        }
        // Appending at the end or removing from the end keeps the rows above.
        var common = 0;
        while (common < rows.Count && common < _items.Count && Key(rows[common]) == Key(_items[common])) common++;
        if (common == rows.Count || common == _items.Count)
        {
            for (var i = 0; i < common; i++) if (!Equals(rows[i], _items[i])) _items[i] = rows[i];
            while (_items.Count > rows.Count) _items.RemoveAt(_items.Count - 1);
            for (var i = _items.Count; i < rows.Count; i++) _items.Add(rows[i]);
            return;
        }
        // Rebuild: a new collection is one reset instead of a change per row.
        _items.Clear();
        foreach (var row in rows) _items.Add(row);
    }

    /// <summary>Scrolls a row into view.</summary>
    public void BringIntoView(int index)
    {
        if (index < 0 || index >= _items.Count) return;
        if (_repeater.GetOrCreateElement(index) is { } element)
        {
            element.UpdateLayout();
            element.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0.5, AnimationDesired = false });
        }
    }

    /// <summary>The element showing a row, when it is realized.</summary>
    public UIElement? ElementAt(int index) => index >= 0 && index < _items.Count ? _repeater.TryGetElement(index) : null;

    private sealed partial class RowFactory(Func<object, string> kind, Func<string, FrameworkElement> create, Action<FrameworkElement, object> bind)
        : IElementFactory
    {
        // Free elements by row kind (WinAppSDK has no public RecyclePool).
        private readonly Dictionary<string, Stack<FrameworkElement>> _pool = new(StringComparer.Ordinal);
        private readonly Dictionary<UIElement, string> _kinds = [];

        public int Created { get; private set; }
        public int Binds { get; private set; }

        public UIElement GetElement(ElementFactoryGetArgs args)
        {
            var row = args.Data;
            var key = kind(row);
            if (!_pool.TryGetValue(key, out var free) || !free.TryPop(out var element))
            {
                element = create(key);
                _kinds[element] = key;
                Created++;
            }
            bind(element, row);
            Binds++;
            return element;
        }

        public void RecycleElement(ElementFactoryRecycleArgs args)
        {
            if (args.Element is not FrameworkElement element || !_kinds.TryGetValue(element, out var key)) return;
            if (!_pool.TryGetValue(key, out var free)) _pool[key] = free = new Stack<FrameworkElement>();
            free.Push(element);
        }
    }
}
