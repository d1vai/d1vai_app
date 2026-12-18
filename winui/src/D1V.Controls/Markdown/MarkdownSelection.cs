using System.Text;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using Windows.System;

namespace D1V.Controls.Markdown;

/// <summary>
/// Joins the selection of the separate text blocks of an answer (paragraphs, list items, code,
/// table cells) into one: a drag that starts in one block and moves on selects the rest of that
/// block, every block in between and the start of the block under the pointer; Ctrl+C and the
/// context menu copy the whole selection in reading order, with list markers, quote marks and code
/// fences put back; Ctrl+A selects the whole answer.
/// <para>
/// Limits: keyboard selection (Shift+arrows) stays inside one block; the drag does not autoscroll
/// a surrounding ScrollViewer; selection does not continue into another message.
/// </para>
/// </summary>
public sealed class MarkdownSelection
{
    public static readonly DependencyProperty CopyPrefixProperty =
        DependencyProperty.RegisterAttached("CopyPrefix", typeof(string), typeof(MarkdownSelection), new PropertyMetadata(""));
    public static readonly DependencyProperty CopySuffixProperty =
        DependencyProperty.RegisterAttached("CopySuffix", typeof(string), typeof(MarkdownSelection), new PropertyMetadata(""));

    /// <summary>Text put before a block when it is copied from its start ("- ", "1. ", "> ", "```ts\n").</summary>
    public static string GetCopyPrefix(DependencyObject element) => (string)element.GetValue(CopyPrefixProperty);
    public static void SetCopyPrefix(DependencyObject element, string value) => element.SetValue(CopyPrefixProperty, value);
    /// <summary>Text put after a block when it is copied to its end ("\n```").</summary>
    public static string GetCopySuffix(DependencyObject element) => (string)element.GetValue(CopySuffixProperty);
    public static void SetCopySuffix(DependencyObject element, string value) => element.SetValue(CopySuffixProperty, value);

    private readonly FrameworkElement _root;
    private List<RichTextBlock> _segments = new();
    private RichTextBlock? _anchor;
    private TextPointer? _anchorPointer;
    private bool _dragging;

    public MenuFlyout Menu { get; }

    private MarkdownSelection(FrameworkElement root)
    {
        _root = root;
        root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(OnPressed), true);
        root.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(OnMoved), true);
        root.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(OnReleased), true);
        root.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler(OnReleased), true);
        root.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler(OnKeyDown), true);

        Menu = new MenuFlyout();
        var copy = new MenuFlyoutItem { Text = Strings.Get("Copy"), Icon = new SymbolIcon(Symbol.Copy) };
        copy.KeyboardAcceleratorTextOverride = "Ctrl+C";
        copy.Click += (_, _) => CopySelection();
        var all = new MenuFlyoutItem { Text = Strings.Get("SelectAll"), Icon = new SymbolIcon(Symbol.SelectAll) };
        all.KeyboardAcceleratorTextOverride = "Ctrl+A";
        all.Click += (_, _) => SelectAll();
        Menu.Items.Add(copy);
        Menu.Items.Add(all);
        Menu.Opening += (_, _) => copy.IsEnabled = Segments().Any(s => s.SelectedText.Length > 0);
    }

    /// <summary>Joins the selections of the text blocks under <paramref name="root"/>.</summary>
    public static MarkdownSelection Enable(FrameworkElement root) => new(root);

    private List<RichTextBlock> Segments() => UI.Descendants<RichTextBlock>(_root).Where(r => r.IsTextSelectionEnabled).ToList();

    private void OnPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(_root);
        if (e.Pointer.PointerDeviceType == PointerDeviceType.Mouse && !point.Properties.IsLeftButtonPressed) return;
        _segments = Segments();
        var source = UI.Ancestor<RichTextBlock>(e.OriginalSource as DependencyObject, _root);
        foreach (var segment in _segments)
            if (segment != source) Clear(segment);
        _anchor = source;
        _dragging = false;
        if (source is null) return;
        _anchorPointer = PositionAt(source, e.GetCurrentPoint(source).Position);
        _dragging = e.Pointer.PointerDeviceType != PointerDeviceType.Touch;
    }

    private void OnMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_dragging || _anchor is null || _anchorPointer is null) return;
        var point = e.GetCurrentPoint(_root).Position;
        var anchorIndex = _segments.IndexOf(_anchor);
        var current = SegmentAt(point);
        if (anchorIndex < 0 || current < 0) return;
        for (var i = 0; i < _segments.Count; i++)
        {
            var segment = _segments[i];
            var low = Math.Min(anchorIndex, current);
            var high = Math.Max(anchorIndex, current);
            if (i < low || i > high)
            {
                if (i != anchorIndex) Clear(segment);
                continue;
            }
            if (current == anchorIndex) return; // the block handles its own drag
            try
            {
                if (i == anchorIndex)
                {
                    if (current > anchorIndex) segment.Select(_anchorPointer, segment.ContentEnd);
                    else segment.Select(segment.ContentStart, _anchorPointer);
                }
                else if (i == current)
                {
                    var position = PositionAt(segment, _root.TransformToVisual(segment).TransformPoint(point));
                    if (current > anchorIndex) segment.Select(segment.ContentStart, position);
                    else segment.Select(position, segment.ContentEnd);
                }
                else
                {
                    segment.SelectAll();
                }
            }
            catch
            {
                // A block replaced by streaming while dragging; the next move picks up the new one.
            }
        }
    }

    private void OnReleased(object sender, PointerRoutedEventArgs e) => _dragging = false;

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (!ctrl) return;
        if (e.Key == VirtualKey.C || e.Key == VirtualKey.Insert)
        {
            if (CopySelection()) e.Handled = true;
        }
        else if (e.Key == VirtualKey.A && UI.Ancestor<RichTextBlock>(e.OriginalSource as DependencyObject, _root) is not null)
        {
            SelectAll();
            e.Handled = true;
        }
    }

    /// <summary>Selects the text of every block.</summary>
    public void SelectAll()
    {
        foreach (var segment in Segments()) segment.SelectAll();
    }

    /// <summary>The selected text of all blocks in reading order, or empty.</summary>
    public string SelectedText()
    {
        var builder = new StringBuilder();
        var previousList = false;
        foreach (var segment in Segments())
        {
            var text = segment.SelectedText;
            if (string.IsNullOrEmpty(text)) continue;
            var prefix = GetCopyPrefix(segment);
            var isList = prefix.TrimStart().StartsWith("- ", StringComparison.Ordinal) || (prefix.TrimStart().Length > 0 && char.IsAsciiDigit(prefix.TrimStart()[0]));
            if (builder.Length > 0) builder.Append(isList && previousList ? "\n" : "\n\n");
            var fromStart = segment.SelectionStart is { } start && start.Offset <= segment.ContentStart.Offset + 1;
            var toEnd = segment.SelectionEnd is { } end && end.Offset >= segment.ContentEnd.Offset - 1;
            if (fromStart) builder.Append(prefix);
            builder.Append(text.Replace("\r\n", "\n").Replace('\r', '\n').Replace('\u2028', '\n'));
            if (toEnd) builder.Append(GetCopySuffix(segment));
            previousList = isList;
        }
        return builder.ToString();
    }

    /// <summary>Copies the joined selection; false when nothing spanning blocks is selected (the block copied itself).</summary>
    public bool CopySelection()
    {
        var selected = Segments().Count(s => s.SelectedText.Length > 0);
        if (selected == 0) return false;
        UI.CopyText(SelectedText());
        return true;
    }

    private int SegmentAt(Point point)
    {
        // The block under the point; between blocks, the last block that starts above it.
        var best = -1;
        for (var i = 0; i < _segments.Count; i++)
        {
            var segment = _segments[i];
            if (segment.XamlRoot is null) continue;
            Rect bounds;
            try { bounds = segment.TransformToVisual(_root).TransformBounds(new Rect(0, 0, segment.ActualWidth, segment.ActualHeight)); }
            catch { continue; }
            if (bounds.Contains(point)) return i;
            if (bounds.Top <= point.Y && (bounds.Bottom <= point.Y || bounds.Left <= point.X)) best = i;
        }
        return best;
    }

    private static TextPointer PositionAt(RichTextBlock block, Point point)
    {
        var x = Math.Clamp(point.X, 0, Math.Max(0, block.ActualWidth - 1));
        var y = Math.Clamp(point.Y, 0, Math.Max(0, block.ActualHeight - 1));
        if (point.Y > block.ActualHeight) return block.ContentEnd;
        if (point.Y < 0) return block.ContentStart;
        return block.GetPositionFromPoint(new Point(x, y));
    }

    private static void Clear(RichTextBlock block)
    {
        try
        {
            if (block.SelectedText.Length > 0) block.Select(block.ContentStart, block.ContentStart);
        }
        catch { }
    }
}
