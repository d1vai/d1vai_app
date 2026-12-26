using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Controls;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Workbench;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Conversation;

/// <summary>What the conversation page asks of the window around it.</summary>
public sealed class ConversationHost
{
    /// <summary>The window's handle, for file pickers and Windows Hello.</summary>
    public Func<IntPtr> WindowHandle { get; init; } = () => IntPtr.Zero;
    /// <summary>Shows another session (a fork's origin, an idle notice's session).</summary>
    public Action<string>? ShowSession { get; init; }
    /// <summary>Shows a background task (a task note, a background result).</summary>
    public Action<string>? ShowTask { get; init; }
    /// <summary>Opens the side chat pane ("Ask in side chat").</summary>
    public Action? OpenSideChat { get; init; }
}

/// <summary>
/// The session's transcript (port of WorkbenchTranscriptView.swift): a virtualizing, recycling
/// list of rows in a smooth-scrolling viewer, pinned to the end while the reader is there, with
/// "Jump to latest" once they scroll up. Content starts under a top inset and is clipped by the
/// viewer, so nothing shows through under the title bar. Narrator hears each new answer.
/// </summary>
public sealed class ConversationTranscriptView : UserControl
{
    /// <summary>Width of the text column, as on the Mac (the composer's too).</summary>
    public const double ContentWidth = 760;
    /// <summary>The column with its side margins.</summary>
    public const double ColumnWidth = ContentWidth + 2 * TranscriptLayout.SidePadding;

    private readonly ConversationHost _host;
    private readonly RowElementFactory _factory;
    private readonly Grid _root = new();
    private readonly Border _content;
    private readonly TextBlock _empty;
    private readonly StackPanel _loadPanel;
    private readonly ProgressRing _loading;
    private readonly TextBlock _loadError;
    private readonly Button _retryLoad;
    private bool _spinnerDue;
    private readonly Button _jump;
    private readonly TextBlock _announcer;
    private readonly HashSet<string> _expanded = new(StringComparer.Ordinal);
    private bool _userScrolling;
    private bool _scrollQueued;
    private double _topInset = 16;

    public ConversationTranscriptView(ConversationViewModel model, ConversationHost? host = null)
    {
        Model = model;
        _host = host ?? new ConversationHost();
        _factory = new RowElementFactory(this);
        IsTabStop = false;

        Repeater = new ItemsRepeater
        {
            Layout = new StackLayout { Spacing = 16 },
            ItemTemplate = _factory,
            ItemsSource = model.Rows,
            TabFocusNavigation = KeyboardNavigationMode.Local,
            VerticalCacheLength = 4,
        };
        AutomationProperties.SetName(Repeater, ConversationStrings.Get("Conversation"));
        AutomationProperties.SetLandmarkType(Repeater, AutomationLandmarkType.Main);
        _content = new Border
        {
            Child = Repeater,
            MaxWidth = ColumnWidth,
            Padding = new Thickness(TranscriptLayout.SidePadding, _topInset, TranscriptLayout.SidePadding, 20),
            // Centred at an explicit width (see ApplyColumn): every row is measured with the space it is shown in.
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        Scroller = new ScrollViewer
        {
            Content = _content,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollMode = ScrollMode.Enabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            IsTabStop = false,
            // Off the title bar's edge: scrolled text never shows through under it.
            Margin = new Thickness(0, 1, 0, 0),
        };
        Model.Follow.RequiresUserInput = true;
        // The end moves whenever the measured height does, also after a settle pass has given up.
        // Without this a followed transcript could stop short of a message just sent, with no
        // "Jump to latest" to reach it.
        Scroller.RegisterPropertyChangedCallback(ScrollViewer.ScrollableHeightProperty, (_, _) =>
        {
            if (Model!.Follow.IsFollowing && !_userScrolling) ScrollToEnd();
        });
        Scroller.ViewChanged += (_, e) =>
        {
            UpdateFollow();
            if (!e.IsIntermediate) CaptureAnchor();
            LoadEarlierIfNearTop();
        };
        Scroller.SizeChanged += (_, e) =>
        {
            ApplyColumn();
            foreach (var approval in _factory.Realized.OfType<ApprovalRowElement>()) approval.ViewportChanged(Scroller.ViewportHeight);
            if (Math.Abs(e.NewSize.Width - e.PreviousSize.Width) > 0.5) OnWidthChanged();
            else if (Model.Follow.IsFollowing) ScrollToEnd();
        };
        // What the reader does: wheel, a press on the scroll bar, paging keys. handledEventsToo,
        // since the ScrollViewer handles them itself.
        Scroller.AddHandler(PointerWheelChangedEvent, new PointerEventHandler((_, _) => NoteUserInput()), true);
        Scroller.AddHandler(PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.OriginalSource is DependencyObject source && UI.Ancestor<ScrollBar>(source, Scroller) is not null) NoteUserInput(seconds: 30);
        }), true);
        Scroller.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            if (_userInputUntil > Environment.TickCount64 + 1000) NoteUserInput();
        }), true);
        Scroller.AddHandler(PointerCaptureLostEvent, new PointerEventHandler((_, _) =>
        {
            if (_userInputUntil > Environment.TickCount64 + 1000) NoteUserInput();
        }), true);
        Scroller.AddHandler(KeyDownEvent, new KeyEventHandler((_, e) =>
        {
            if (e.Key is Windows.System.VirtualKey.PageUp or Windows.System.VirtualKey.PageDown or Windows.System.VirtualKey.Home or Windows.System.VirtualKey.End or Windows.System.VirtualKey.Up or Windows.System.VirtualKey.Down or Windows.System.VirtualKey.Space)
                NoteUserInput();
        }), true);
        // Opening a step group, a tool call or a diff: its row stays where the reader is looking.
        Scroller.AddHandler(PointerReleasedEvent, new PointerEventHandler((_, e) => HoldForDisclosure(e.OriginalSource)), true);
        var toggled = new KeyEventHandler((_, e) =>
        {
            if (e.Key is Windows.System.VirtualKey.Enter or Windows.System.VirtualKey.Space) HoldForDisclosure(e.OriginalSource);
        });
        Scroller.AddHandler(KeyDownEvent, toggled, true);
        Scroller.AddHandler(KeyUpEvent, toggled, true);
        Scroller.DirectManipulationStarted += (_, _) => _userScrolling = true;
        Scroller.DirectManipulationCompleted += (_, _) =>
        {
            _userScrolling = false;
            UpdateFollow();
        };
        Repeater.SizeChanged += (_, _) =>
        {
            if (_hold is not null)
            {
                KeepHeldRow();
                return;
            }
            // Also for a session shorter than the view, which never scrolls.
            DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, LoadEarlierIfNearTop);
            if (Model.Follow.IsFollowing && !_userScrolling) ScrollToEnd();
        };

        _empty = new TextBlock
        {
            Text = ConversationStrings.Get("EmptyTranscript"),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(24, 76, 24, 0),
            TextWrapping = TextWrapping.Wrap,
            FontFamily = D1VTypography.Text,
            FontSize = D1VTypography.Body,
            IsHitTestVisible = false,
        };

        _jump = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, 14),
            CornerRadius = new CornerRadius(16),
            Padding = new Thickness(12, 5, 14, 6),
            Visibility = Visibility.Collapsed,
        };
        _jump.Click += (_, _) => JumpToLatest();
        AutomationProperties.SetName(_jump, ConversationStrings.Get("JumpToLatest"));
        ToolTipService.SetToolTip(_jump, ConversationStrings.Get("JumpToLatest"));

        // Narrator: new answers and approvals are announced through this live region.
        _announcer = new TextBlock { Opacity = 0, Width = 1, Height = 1, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        AutomationProperties.SetLiveSetting(_announcer, AutomationLiveSetting.Polite);

        _root.Children.Add(Scroller);
        _root.Children.Add(_empty);
        // The first read of a session: a spinner when it takes a moment, the reason and Retry when it failed.
        _loading = new ProgressRing { Width = 20, Height = 20, IsActive = true, Visibility = Visibility.Collapsed };
        _loadError = new TextBlock { TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, IsTextSelectionEnabled = true };
        _retryLoad = new Button { Content = D1V.Core.Localization.L.T("Retry"), HorizontalAlignment = HorizontalAlignment.Center };
        _retryLoad.Click += (_, _) => Model.RetryLoad();
        _loadPanel = new StackPanel
        {
            Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            MaxWidth = 420, Padding = new Thickness(16), Children = { _loading, _loadError, _retryLoad },
        };
        _root.Children.Add(_loadPanel);
        _root.Children.Add(_jump);
        _root.Children.Add(_announcer);
        Content = _root;

        Hover.Changed += () =>
        {
            foreach (var element in _factory.Realized) element.HoverChanged(Hover.EndSeq);
        };
        // Closed for good: the list's factory lets go of the rows and of this view (see RowElementFactory).
        Model.Disposed += _factory.Release;
        Model.ScrollToEndRequested += ScrollToEnd;
        Model.RowsPrepending += OnRowsPrepending;
        Model.RowsPrepended += OnRowsPrepended;
        Model.Follow.Changed += ApplyFollow;
        ApplyFollow();
        Model.AnswerArrived += text => Announce(ConversationStrings.Get("NewAnswer") + ": " + LocalTurnAnswer.Spoken(text), assertive: false);
        Model.ApprovalArrived += entry => Announce(ConversationStrings.Get("NeedsApproval") + ": " + entry.Approval.Summary, assertive: true);
        Model.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(ConversationViewModel.IsEmpty)) ApplyEmpty();
            else if (e.PropertyName == nameof(ConversationViewModel.LoadError)) ApplyLoading();
        };
        ActualThemeChanged += (_, _) => ApplyTheme();
        Loaded += (_, _) =>
        {
            // Back on screen: listen to the session again and catch up.
            Model.Attach();
            ApplyTheme();
            ApplyEmpty();
            ApplyColumn();
            ApplyLoading();
            // Not for a session that is there at once: the spinner waits a moment.
            if (Model.IsLoading) D1V.Controls.AsyncHandler.Run(async () => { await Task.Delay(120); _spinnerDue = true; ApplyLoading(); });
            // Opening a session shows its end, also when the reader had scrolled up the last time it was
            // shown; and its history, which may still be on its way from the daemon, lands at the end too.
            _anchor = null;
            Model.Follow.Reset();
            _openedAt = Environment.TickCount64;
            ScrollToEnd(hard: true);
        };
        Unloaded += (_, _) =>
        {
            // Leaving the session stops reading its answer.
            if (Model.Speaker is { Speaking: { } key } speaker && key.SessionId == Model.SessionId) speaker.Stop();
            // Off screen: nothing long-lived keeps the page alive (store, composer center, speaker).
            Model.Detach();
            // The page's elements go with it (a session switch): give their memory back once it is quiet.
            MemoryRelief.Request(DispatcherQueue);
        };
    }

    public ConversationViewModel Model { get; }
    public ScrollViewer Scroller { get; }
    public ItemsRepeater Repeater { get; }

    /// <summary>Elements the list has realized right now (a 5,000-row session realizes only what is near the viewport).</summary>
    public int RealizedCount => _factory.Realized.Count;
    public int CreatedCount => _factory.Created;

    /// <summary>Room above the first row, under the window's title bar and chips.</summary>
    public double TopInset
    {
        get => _topInset;
        set
        {
            _topInset = value;
            _content.Padding = new Thickness(TranscriptLayout.SidePadding, value, _content.Padding.Right, 20);
        }
    }

    /// <summary>Raised when an action wants the composer focused (after Cancel and edit, Rewind).</summary>
    public event Action? ComposerFocusRequested;

    /// <summary>
    /// Scrolls to the oldest request still waiting for an answer and puts the keyboard on its Allow
    /// button. False when none is waiting.
    /// </summary>
    public bool FocusPendingApproval()
    {
        for (var i = 0; i < Model.Rows.Count; i++)
        {
            if (Model.Rows[i].Row is not ApprovalRow row || CoreAdapters.Approval(row.Entry).Decision is not null) continue;
            if (Repeater.GetOrCreateElement(i) is not ApprovalRowElement element) return false;
            element.UpdateLayout();
            element.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false });
            // The card builds its buttons when it loads: a row realized just now has none yet.
            if (!element.FocusAllow()) DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () => element.FocusAllow());
            return true;
        }
        return false;
    }

    internal TurnHoverState Hover { get; } = new();
    internal string? EditingKey { get; private set; }

    internal string? SessionTitle(string id) => Model!.Store.Session(id)?.Title;

    // MARK: Scrolling

    private long _userInputUntil;

    /// <summary>Counts offset changes in the next moment (a wheel notch animates for ~250 ms) as the reader's.</summary>
    private void NoteUserInput(double seconds = 0.6) => _userInputUntil = Environment.TickCount64 + (long)(seconds * 1000);

    private void UpdateFollow() =>
        Model!.Follow.Update(new TranscriptFollow.Position(Scroller.VerticalOffset, Scroller.ScrollableHeight, Scroller.ExtentHeight),
            _userScrolling || Environment.TickCount64 < _userInputUntil);

    private void ApplyFollow()
    {
        var following = Model!.Follow.IsFollowing;
        _jump.Visibility = following ? Visibility.Collapsed : Visibility.Visible;
        // The scroller's own anchoring: at the end while following (growth keeps the end in view),
        // else the row at the top (a resize or rows measured above keep what the reader reads).
        Scroller.VerticalAnchorRatio = _hold is not null ? double.NaN : following ? 1.0 : 0.0;
    }

    private int _settlePasses;
    private bool _settleHard;

    /// <summary>
    /// Shows the end, once per frame however often it is asked (deltas, new rows, size changes),
    /// and checks again after layout: the list only estimates the heights of rows it has not
    /// measured, so the end it reports moves as rows are realized near it. One ChangeView left
    /// "Jump to latest" in the middle of a long answer.
    /// </summary>
    public void ScrollToEnd() => ScrollToEnd(hard: Environment.TickCount64 - _openedAt < OpenSettleMilliseconds && _userInputUntil < _openedAt);

    /// <summary>For this long after the page opens, rows arriving (the history, read from the daemon) scroll hard to the end.</summary>
    private const long OpenSettleMilliseconds = 5000;

    private long _openedAt = long.MinValue / 2;

    private void ScrollToEnd(bool hard)
    {
        _settlePasses = TranscriptLayout.SettlePasses;
        _settleHard |= hard;
        if (_scrollQueued) return;
        _scrollQueued = true;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, SettleAtEnd);
    }

    private void SettleAtEnd()
    {
        _scrollQueued = false;
        if (!Model!.Follow.IsFollowing || _userScrolling || _hold is not null)
        {
            _settlePasses = 0;
            _settleHard = false;
            return;
        }
        // Far from the end (a jump, a view put back on screen): realize the last row first so the
        // extent is measured rather than estimated, then scroll.
        if ((_settleHard || Scroller.ScrollableHeight - Scroller.VerticalOffset > Scroller.ViewportHeight) && Model.Rows.Count > 0)
        {
            Repeater.GetOrCreateElement(Model.Rows.Count - 1);
            Scroller.UpdateLayout();
        }
        _settleHard = false;
        Scroller.ChangeView(null, Scroller.ScrollableHeight, null, disableAnimation: true);
        if (--_settlePasses <= 0) return;
        _scrollQueued = true;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            _scrollQueued = false;
            if (Model.Follow.IsFollowing && TranscriptLayout.NeedsAnotherPass(Scroller.VerticalOffset, Scroller.ScrollableHeight))
            {
                _scrollQueued = true;
                SettleAtEnd();
            }
            else _settlePasses = 0;
        });
    }

    /// <summary>"Jump to latest": follow again and land at the true end.</summary>
    public void JumpToLatest()
    {
        Model.JumpToLatest();
        ScrollToEnd(hard: true);
    }

    // MARK: Opening a row

    private sealed record HeldRow(RowElement Row, double Top);

    private HeldRow? _hold;

    /// <summary>How long a row opened by the reader is kept in place (its content is built and measured in this time).</summary>
    private static readonly TimeSpan HoldTime = TimeSpan.FromMilliseconds(500);

    private void HoldForDisclosure(object source)
    {
        var marked = false;
        RowElement? row = null;
        for (var current = source as DependencyObject; current is not null && !ReferenceEquals(current, Scroller) && row is null; current = VisualTreeHelper.GetParent(current))
        {
            marked |= Disclosure.IsMarked(current);
            row = current as RowElement;
        }
        if (!marked || row?.XamlRoot is null) return;
        var held = _hold = new HeldRow(row, RowTop(row));
        // Neither the end nor the top row is the anchor while it grows.
        Scroller.VerticalAnchorRatio = double.NaN;
        D1V.Controls.AsyncHandler.Run(async () =>
        {
            await Task.Delay(HoldTime);
            if (!ReferenceEquals(_hold, held)) return;
            _hold = null;
            ApplyFollow();
        });
    }

    private double RowTop(FrameworkElement row) => row.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;

    private void KeepHeldRow()
    {
        if (_hold is not { Row.XamlRoot: not null } hold) return;
        var moved = RowTop(hold.Row) - hold.Top;
        if (Math.Abs(moved) > 0.5) Scroller.ChangeView(null, Math.Max(0, Scroller.VerticalOffset + moved), null, disableAnimation: true);
        // The content now reaches below the view: that is the reader's doing, so stop following it
        // (the next delta would otherwise scroll the opened row away).
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            NoteUserInput();
            UpdateFollow();
        });
    }

    // MARK: Earlier messages

    /// <summary>How close to the top the reader is when the page before is read.</summary>
    private const double EarlierThreshold = 600;

    /// <summary>A failed load waits for Retry.</summary>
    private void LoadEarlierIfNearTop()
    {
        if (!IsLoaded || !Model.HasEarlier || Scroller.ViewportHeight <= 0 || Scroller.VerticalOffset > EarlierThreshold) return;
        if (Model.Rows.Count == 0 || Model.Rows[0].Row is not EarlierRow { Error: null }) return;
        D1V.Controls.AsyncHandler.Run(Model.LoadEarlierAsync);
    }

    private List<(string Key, double Top)>? _held;

    /// <summary>Rows are about to be added above: note where the rows on screen are.</summary>
    private void OnRowsPrepending()
    {
        _held = null;
        if (!IsLoaded || Model.Follow.IsFollowing) return;
        var rows = new List<(string Key, double Top)>();
        foreach (var element in _factory.Realized)
        {
            if (element.Row is not { } row || row is EarlierRow || element.XamlRoot is null) continue;
            var top = element.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
            if (top + element.ActualHeight > 0 && top < Scroller.ViewportHeight) rows.Add((row.Key, top));
        }
        _held = rows.OrderBy(r => r.Top).ToList();
    }

    /// <summary>
    /// Puts the first of those rows that still exists back where it was (a group at the top may
    /// have merged with the earlier steps and changed its key).
    /// </summary>
    private void OnRowsPrepended()
    {
        if (_held is not { Count: > 0 } held) return;
        _held = null;
        _anchor = null;
        foreach (var (key, was) in held)
        {
            var index = -1;
            for (var i = 0; i < Model.Rows.Count && index < 0; i++)
                if (Model.Rows[i].Row.Key == key) index = i;
            if (index < 0) continue;
            if (Repeater.GetOrCreateElement(index) is not FrameworkElement element) return;
            Scroller.UpdateLayout();
            var top = element.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
            if (Math.Abs(top - was) > 0.5) Scroller.ChangeView(null, Math.Max(0, Scroller.VerticalOffset + top - was), null, disableAnimation: true);
            return;
        }
    }

    // MARK: Reading column and resize anchoring

    private TranscriptLayout.Anchor? _anchor;
    private bool _restoreQueued;

    /// <summary>Sizes the reading column to the viewport (never wider) and keeps its text clear of the scroll bar.</summary>
    private void ApplyColumn()
    {
        var (width, right) = TranscriptLayout.Column(Scroller.ViewportWidth > 0 ? Scroller.ViewportWidth : Scroller.ActualWidth, ColumnWidth);
        if (width <= 0) return;
        if (Math.Abs(_content.Width - width) > 0.5 || double.IsNaN(_content.Width)) _content.Width = width;
        var padding = new Thickness(TranscriptLayout.SidePadding, _topInset, right, 20);
        if (!_content.Padding.Equals(padding)) _content.Padding = padding;
    }

    /// <summary>The window got wider or narrower: pinned to the end stays there, else the row the reader was reading stays put.</summary>
    private void OnWidthChanged()
    {
        if (Model.Follow.IsFollowing)
        {
            _anchor = null;
            ScrollToEnd();
            return;
        }
        ScheduleRestore();
    }

    /// <summary>Remembers the row at the top of the viewport (after the reader scrolled).</summary>
    private void CaptureAnchor()
    {
        if (_restoreQueued || Model.Follow.IsFollowing) return;
        var width = Scroller.ViewportWidth;
        // The width changed since the anchor was taken: put it back first, then take a new one.
        if (_anchor is { } anchor && Math.Abs(anchor.ViewportWidth - width) > 0.5)
        {
            ScheduleRestore();
            return;
        }
        _anchor = FindAnchor();
    }

    private TranscriptLayout.Anchor? FindAnchor()
    {
        var rows = new List<TranscriptLayout.VisibleRow>();
        foreach (var element in _factory.Realized)
        {
            if (element.Row is not { } row || element.XamlRoot is null) continue;
            try
            {
                var top = element.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
                rows.Add(new TranscriptLayout.VisibleRow(row.Key, top, element.ActualHeight));
            }
            catch (Exception)
            {
                // Not in the tree any more (recycled this frame).
            }
        }
        if (TranscriptLayout.Pick(rows, Scroller.ViewportHeight, Scroller.ViewportWidth) is not { } anchor) return null;
        // A tall row (a long answer): also the block at the top edge inside it.
        if (anchor.Top < 0 && _factory.Realized.FirstOrDefault(e => e.Row?.Key == anchor.Key) is { } anchorRow && InnerAnchor(anchorRow) is { } inner)
            anchor = anchor with { Inner = inner };
        return anchor;
    }

    /// <summary>How deep the inner anchor is looked for (row → body → Markdown view → its blocks → a list's items).</summary>
    private const int InnerAnchorDepth = 12;

    /// <summary>The deepest block inside <paramref name="row"/> that the viewport's top edge crosses (or the first below it), with its path.</summary>
    private TranscriptLayout.InnerAnchor? InnerAnchor(FrameworkElement row)
    {
        try
        {
            DependencyObject current = row;
            var path = new List<int>();
            TranscriptLayout.VisibleBlock? found = null;
            for (var depth = 0; depth < InnerAnchorDepth; depth++)
            {
                var count = VisualTreeHelper.GetChildrenCount(current);
                if (count == 0) break;
                var blocks = new List<TranscriptLayout.VisibleBlock>(count);
                for (var i = 0; i < count; i++)
                {
                    if (VisualTreeHelper.GetChild(current, i) is not FrameworkElement { Visibility: Visibility.Visible } child || child.ActualHeight <= 0) continue;
                    var top = child.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
                    blocks.Add(new TranscriptLayout.VisibleBlock(i.ToString(System.Globalization.CultureInfo.InvariantCulture), top, child.ActualHeight));
                }
                if (TranscriptLayout.PickBlock(blocks, Scroller.ViewportHeight) is not { } block) break;
                var index = int.Parse(block.Path, System.Globalization.CultureInfo.InvariantCulture);
                path.Add(index);
                found = block;
                current = VisualTreeHelper.GetChild(current, index);
            }
            return found is { } f ? new TranscriptLayout.InnerAnchor(string.Join('/', path), f.Top) : null;
        }
        catch (Exception)
        {
            // Recycled or re-templated while walking: the row's own top is anchor enough.
            return null;
        }
    }

    /// <summary>The top of the block at <paramref name="path"/> inside <paramref name="row"/> now; null when the path no longer leads anywhere.</summary>
    private double? InnerTop(FrameworkElement row, string path)
    {
        try
        {
            DependencyObject current = row;
            foreach (var part in path.Split('/'))
            {
                var index = int.Parse(part, System.Globalization.CultureInfo.InvariantCulture);
                if (index >= VisualTreeHelper.GetChildrenCount(current)) return null;
                current = VisualTreeHelper.GetChild(current, index);
            }
            return current is FrameworkElement { ActualHeight: > 0 } element
                ? element.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y
                : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private void ScheduleRestore()
    {
        if (_restoreQueued) return;
        _restoreQueued = true;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            _restoreQueued = false;
            if (Model.Follow.IsFollowing) { ScrollToEnd(); return; }
            if (_anchor is { } anchor && _factory.Realized.FirstOrDefault(e => e.Row?.Key == anchor.Key) is { XamlRoot: not null } element)
            {
                Scroller.UpdateLayout();
                var top = element.TransformToVisual(Scroller).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
                var innerTop = anchor.Inner is { } inner ? InnerTop(element, inner.Path) : null;
                if (TranscriptLayout.Restore(anchor, top, element.ActualHeight, innerTop, Scroller.VerticalOffset, Scroller.ScrollableHeight) is { } offset)
                    Scroller.ChangeView(null, offset, null, disableAnimation: true);
            }
            _anchor = FindAnchor();
        });
    }

    /// <summary>Rows that could not be shown since the view was made (diagnostics, tests).</summary>
    public int RowFailures { get; private set; }

    /// <summary>A row element failed to apply its row: reported once per row key, the row shows a plain line.</summary>
    internal void NoteRowFailure(ConversationRow row, Exception error)
    {
        RowFailures++;
        D1V.Controls.AsyncHandler.Report(error, "Row " + row.GetType().Name + " " + row.Key);
    }

    /// <summary>A live answer finished streaming (its element was recycled): give back what it used once it is quiet.</summary>
    internal void NoteStreamEnded() => MemoryRelief.Request(DispatcherQueue);

    // MARK: Appearance

    private void ApplyTheme()
    {
        var p = D1VPalette.For(ActualTheme);
        _empty.Foreground = p.TertiaryText;
        _loadError.Foreground = p.SecondaryText;
        _jump.Content = UI.Row(6, UI.Icon("", 12, p.Text), UI.Text(ConversationStrings.Get("JumpToLatest"), D1VTypography.Caption, p.Text));
        _jump.Background = p.Surface;
        _jump.BorderBrush = p.Divider;
        _jump.BorderThickness = new Thickness(1);
        Background = p.Page;
    }

    private void ApplyLoading()
    {
        var error = Model!.LoadError;
        var loading = Model.IsLoading;
        _loadPanel.Visibility = loading ? Visibility.Visible : Visibility.Collapsed;
        _loading.Visibility = loading && error is null && _spinnerDue ? Visibility.Visible : Visibility.Collapsed;
        _loadError.Text = error ?? "";
        _loadError.Visibility = _retryLoad.Visibility = error is null ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ApplyEmpty() => _empty.Visibility = Model!.IsEmpty ? Visibility.Visible : Visibility.Collapsed;

    private void Announce(string text, bool assertive)
    {
        _announcer.Text = text.Length > 400 ? text[..400] + "…" : text;
        AutomationProperties.SetLiveSetting(_announcer, assertive ? AutomationLiveSetting.Assertive : AutomationLiveSetting.Polite);
        (FrameworkElementAutomationPeer.FromElement(_announcer) ?? FrameworkElementAutomationPeer.CreatePeerForElement(_announcer))
            ?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    // MARK: Row state that outlives recycling

    internal bool IsExpanded(string key) => _expanded.Contains(key);

    internal void SetExpanded(string key, bool expanded)
    {
        if (expanded) _expanded.Add(key); else _expanded.Remove(key);
    }

    /// <summary>Opens the in-place editor of the user message with <paramref name="key"/>.</summary>
    internal void BeginEdit(string key)
    {
        var previous = EditingKey;
        EditingKey = key;
        ActionTooltip.Hide();
        foreach (var element in _factory.Realized.OfType<UserRowElement>())
            if (element.Row?.Key == key || element.Row?.Key == previous) element.SetEditing(element.Row?.Key == key);
    }

    internal void EndEdit(string key)
    {
        if (EditingKey != key) return;
        EditingKey = null;
        foreach (var element in _factory.Realized.OfType<UserRowElement>())
            if (element.Row?.Key == key) element.SetEditing(false);
    }

    /// <summary>Closes the in-place editor, if one is open.</summary>
    public void CancelEdit()
    {
        if (EditingKey is { } key) EndEdit(key);
    }

    /// <summary>Opens the editor of the user message at transcript seq <paramref name="seq"/> (screenshots, tests).</summary>
    public bool BeginEdit(long seq)
    {
        var row = Model!.Rows.Select(s => s.Row).OfType<UserMessageRow>().FirstOrDefault(r => r.Item.Seq == seq);
        if (row is null) return false;
        BeginEdit(row.Key);
        return true;
    }

    // MARK: Actions

    internal async void Fork(long throughSeq, bool fromAnswer)
    {
        try { await Model!.ForkAsync(throughSeq, fromAnswer); }
        catch (Exception error) { ReportFailure(error); }
    }

    /// <summary>An action handler failed (handlers are async void): the composer shows why.</summary>
    internal void ReportFailure(Exception error) => ShowError(D1V.Core.Store.LocalAgentStore.Message(error));

    private void ShowError(string message) => Model.Center.State(Model.SessionId, Model.Store).Error = message;

    internal async void ConfirmRewind(UserMessageRow row)
    {
        try { await ConfirmRewindAsync(row); }
        catch (Exception error) { ReportFailure(error); }
    }

    private async Task ConfirmRewindAsync(UserMessageRow row)
    {
        if (XamlRoot is null) return;
        // Opens at once and fills in the files when the daemon has checked them.
        var check = Model!.CheckRewindFilesAsync(row);
        var dialog = new RewindDialog(RewindPurpose.Rewind, Model.Session?.Cwd, Model.RestoresFiles, check) { XamlRoot = XamlRoot, RequestedTheme = ActualTheme };
        if (await D1V.Controls.UI.ShowDialogAsync(dialog) != ContentDialogResult.Primary) return;
        if (await Model!.RewindAsync(row, dialog.Scope)) FocusComposer();
    }

    /// <summary>
    /// What an edited message takes back when saved: asked only when the agent changed files. Null when
    /// the person cancelled.
    /// </summary>
    internal async Task<LocalRewindScope?> ChooseEditScopeAsync(UserMessageRow row)
    {
        if (!Model!.RestoresFiles) return LocalRewindScope.Conversation;
        var files = await Model.CheckRewindFilesAsync(row);
        if (files is RewindFiles.Unsupported || files is RewindFiles.Known { Report.TouchesNothing: true }) return LocalRewindScope.Conversation;
        if (XamlRoot is null) return null;
        var dialog = new RewindDialog(RewindPurpose.Edit, Model.Session?.Cwd, true, Task.FromResult(files)) { XamlRoot = XamlRoot, RequestedTheme = ActualTheme };
        return await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary ? dialog.Scope : null;
    }

    internal void ShowSession(string id)
    {
        if (_host.ShowSession is { } show) show(id);
        else Model!.Store.SelectedSessionId = id;
    }

    internal void ShowTask(string id)
    {
        if (_host.ShowTask is { } show) show(id);
        else Model!.Store.SelectedTaskId = id;
    }

    internal void OpenSideChat() => _host.OpenSideChat?.Invoke();

    internal void FocusComposer()
    {
        ComposerFocusRequested?.Invoke();
        // A composer created on its own (IWorkbenchHost.CreateComposer) listens to its state.
        Model.Center.State(Model.SessionId, Model.Store).RequestFocus();
    }

    // MARK: Keyboard

    internal bool MoveFocus(RowElement from, int delta)
    {
        var index = Repeater.GetElementIndex(from);
        if (index < 0) return false;
        return FocusIndex(index + delta);
    }

    internal bool FocusEdge(bool first) => FocusIndex(first ? 0 : Model!.Rows.Count - 1);

    private bool FocusIndex(int index)
    {
        if (index < 0 || index >= Model!.Rows.Count) return false;
        if (Repeater.GetOrCreateElement(index) is not Control element) return false;
        element.UpdateLayout();
        element.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = true, VerticalAlignmentRatio = 0.3 });
        return element.Focus(FocusState.Keyboard);
    }

    // MARK: Context menus

    internal bool ShowContextMenu(RowElement element, ContextRequestedEventArgs e)
    {
        var source = e.OriginalSource as DependencyObject;
        // Selected text keeps its own Copy menu.
        if (source is TextBlock { SelectedText.Length: > 0 } or RichTextBlock { SelectedText.Length: > 0 }) return false;
        var menu = new MenuFlyout();
        if (UI.Ancestor<CodeBlockView>(source) is { } code)
        {
            menu.Items.Add(Item(ConversationStrings.Get("CopyCode"), Glyph.Copy, () => UI.CopyText(code.Code ?? "")));
            menu.Items.Add(Item(ConversationStrings.Get("SaveCodeAs"), Glyph.Download, () => SaveCode(code.Code ?? "", code.CodeLanguage)));
        }
        else
        {
            if (element.CopyText is { Length: > 0 } copy) menu.Items.Add(Item(TurnActions.CopyTitle(false), Glyph.Copy, () => UI.CopyText(copy)));
            var row = element.Row;
            if (row is UserMessageRow user)
            {
                var a = user.Actions;
                if (a.ShowsFork) menu.Items.Add(Item(TurnActions.ForkTitle, ForkSymbol.MenuIcon(), () => { if (a.ForkEndSeq is { } end) Fork(end, false); }, a.ForkEnabled));
                if (a.ShowsRewind) menu.Items.Add(Item(ConversationStrings.Get("RewindEllipsis"), Glyph.Undo, () => ConfirmRewind(user), a.RewindEnabled));
                if (a.ShowsEdit) menu.Items.Add(Item(UserMessageActionsModel.EditTitle, Glyph.Edit, () => BeginEdit(user.Key), a.EditEnabled));
            }
            else if (((row as TurnEndRow)?.Item.Seq ?? row?.AnswerEndSeq) is { } endSeq && !(row?.IsIndented ?? false))
            {
                var end = Model!.Rows.Select(s => s.Row).OfType<TurnEndRow>().FirstOrDefault(r => r.Item.Seq == endSeq);
                if (row is not TurnEndRow && Model.AnswerText(endSeq) is { Length: > 0 } answer)
                    menu.Items.Add(Item(ConversationStrings.Get("CopyAnswer"), Glyph.Copy, () => UI.CopyText(answer)));
                if (end?.Actions is { } actions)
                {
                    if (actions.ShowsFork) menu.Items.Add(Item(TurnActions.ForkTitle, ForkSymbol.MenuIcon(), () => Fork(endSeq, true), actions.ForkEnabled));
                    if (actions.ShowsReadAloud)
                        menu.Items.Add(Item(actions.IsSpeaking ? L.T("Stop reading") : L.T("Read aloud"), actions.IsSpeaking ? Glyph.StopSpeaking : Glyph.Speaker,
                            () => Model.ToggleReadAloud(endSeq)));
                }
            }
        }
        if (menu.Items.Count == 0) return false;
        foreach (var item in menu.Items.OfType<MenuFlyoutItem>()) item.RequestedTheme = ActualTheme;
        if (e.TryGetPosition(element, out var point)) menu.ShowAt(element, new FlyoutShowOptions { Position = point });
        else menu.ShowAt(element);
        return true;
    }

    private static MenuFlyoutItem Item(string text, string glyph, Action action, bool enabled = true) =>
        Item(text, new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons }, action, enabled);

    private static MenuFlyoutItem Item(string text, IconElement icon, Action action, bool enabled = true)
    {
        var item = new MenuFlyoutItem { Text = text, Icon = icon, IsEnabled = enabled };
        item.Click += (_, _) => action();
        return item;
    }

    private async void SaveCode(string code, string? language)
    {
        try
        {
            var picker = new Windows.Storage.Pickers.FileSavePicker { SuggestedFileName = "snippet" };
            var extension = CodeExtension(language);
            picker.FileTypeChoices.Add(language is { Length: > 0 } ? language : ConversationStrings.Get("TextFileType"), [extension]);
            WinRT.Interop.InitializeWithWindow.Initialize(picker, _host.WindowHandle());
            var file = await picker.PickSaveFileAsync();
            if (file is null) return;
            await File.WriteAllTextAsync(file.Path, code);
        }
        catch (Exception error)
        {
            D1V.Controls.AsyncHandler.Report(error);
            ShowError(ConversationStrings.Format("SaveFailed", error.Message));
        }
    }

    /// <summary>The file extension for a fenced code block's language.</summary>
    public static string CodeExtension(string? language) => (language ?? "").ToLowerInvariant() switch
    {
        "csharp" or "cs" or "c#" => ".cs",
        "typescript" or "ts" => ".ts",
        "javascript" or "js" => ".js",
        "python" or "py" => ".py",
        "rust" or "rs" => ".rs",
        "swift" => ".swift",
        "json" => ".json",
        "bash" or "sh" or "shell" or "zsh" => ".sh",
        "powershell" or "ps1" or "pwsh" => ".ps1",
        "html" => ".html",
        "css" => ".css",
        "markdown" or "md" => ".md",
        "yaml" or "yml" => ".yml",
        "svelte" => ".svelte",
        "" => ".txt",
        var other when other.All(char.IsLetterOrDigit) && other.Length <= 6 => "." + other,
        _ => ".txt",
    };
}

/// <summary>Creates and recycles row elements, one pool per row kind.</summary>
/// <remarks>
/// The ItemsRepeater holds this factory (a plain C# object behind a COM wrapper) with a strong
/// reference the collector cannot see through, and the factory reaches the view (its owner, the
/// pooled and realized rows) and so the repeater again: a cycle across the native boundary that is
/// never collected. Every page shown and left (a session switch) stayed in memory with all its
/// rows, about 5 MB and several USER objects each. <see cref="Release"/>, called when the page is
/// closed for good, cuts the factory's side of the cycle; rows also stop listening to their slots,
/// which the repeater's items source keeps.
/// </remarks>
internal sealed class RowElementFactory(ConversationTranscriptView owner) : IElementFactory
{
    private readonly Dictionary<Type, Stack<RowElement>> _pools = new();
    private ConversationTranscriptView? _owner = owner;

    public HashSet<RowElement> Realized { get; } = [];
    public int Created { get; private set; }

    /// <summary>True once <see cref="Release"/> ran.</summary>
    public bool IsReleased => _owner is null;

    /// <summary>Lets go of the view and of every row (the page is closed for good).</summary>
    public void Release()
    {
        foreach (var element in Realized.ToList())
        {
            try { element.Unbind(); }
            catch (Exception) { }
        }
        Realized.Clear();
        _pools.Clear();
        _owner = null;
    }

    public UIElement GetElement(ElementFactoryGetArgs args)
    {
        // A released page is off screen for good; the list may still lay out once.
        if (_owner is not { } owner) return new Border();
        var slot = (RowSlot)args.Data;
        var type = slot.Row.GetType();
        var element = _pools.TryGetValue(type, out var pool) && pool.Count > 0 ? pool.Pop() : Create(slot.Row, owner);
        element.Bind(slot);
        Realized.Add(element);
        element.HoverChanged(owner.Hover.EndSeq);
        return element;
    }

    public void RecycleElement(ElementFactoryRecycleArgs args)
    {
        if (args.Element is not RowElement element) return;
        var type = element.Row?.GetType();
        element.Unbind();
        Realized.Remove(element);
        if (type is null || _owner is null) return;
        if (!_pools.TryGetValue(type, out var pool)) _pools[type] = pool = new Stack<RowElement>();
        pool.Push(element);
    }

    private RowElement Create(ConversationRow row, ConversationTranscriptView owner)
    {
        Created++;
        return row switch
        {
            UserMessageRow => new UserRowElement(owner),
            AssistantRow => new AssistantRowElement(owner),
            ProposedPlanRow => new ProposedPlanRowElement(owner),
            ToolRow => new ToolRowElement(owner),
            StepGroupRow => new StepGroupRowElement(owner),
            PlanRow => new PlanRowElement(owner),
            ApprovalRow => new ApprovalRowElement(owner),
            TurnEndRow => new TurnEndRowElement(owner),
            BackgroundResultRow => new BackgroundResultRowElement(owner),
            LiveTextRow => new LiveTextRowElement(owner),
            InterruptedRow => new InterruptedRowElement(owner),
            LiveReasoningRow => new LiveReasoningRowElement(owner),
            LiveStatusRow => new LiveStatusRowElement(owner),
            EditGroupRow => new EditGroupRowElement(owner),
            BrowserConnectRow => new BrowserConnectRowElement(owner),
            EarlierRow => new EarlierRowElement(owner),
            PendingRow => new PendingRowElement(owner),
            FilesRestoredRow => new FilesRestoredRowElement(owner),
            _ => new MarkerRowElement(owner),
        };
    }
}
