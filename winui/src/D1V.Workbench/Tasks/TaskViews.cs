using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Tasks;

/// <summary>What a task row can ask its list to do.</summary>
internal interface ITaskRowHost
{
    void Select(string taskId);
    void Stop(string taskId);
    void Restart(string taskId);
    void SetPinned(string taskId, bool pinned);
    void OpenSession(string sessionId);
    void StopAll(string sessionId);
    void ToggleFinished(TaskGroupKey key);
    void ToggleEarlier();
    bool Compact { get; }
}

/// <summary>
/// One task: state dot, kind, title, session and agent tags, then ports, CPU and memory, runtime or
/// exit code in quiet aligned columns. Stop / Restart / Pin show on hover, keyboard focus and
/// selection (they stay in the tab order and the UI Automation tree), and in the right-click or
/// touch-hold menu. A pinned task keeps its filled pin.
/// </summary>
internal sealed partial class TaskRowView : UserControl
{
    private readonly ITaskRowHost _host;
    private readonly Grid _root;
    private readonly Grid _columns;
    private readonly Microsoft.UI.Xaml.Shapes.Ellipse _dot;
    private readonly FontIcon _kind;
    private readonly TextBlock _title;
    private readonly StackPanel _tags;
    private readonly TextBlock _ports;
    private readonly TextBlock _inlinePorts;
    private readonly TextBlock _resources;
    private readonly TextBlock _status;
    private readonly Button _stop;
    private readonly Button _restart;
    private readonly ToggleButton _pin;
    private readonly FontIcon _pinIcon;
    private TaskItemRow? _row;
    private TaskRowColumns _layout = TaskRowColumns.For(double.MaxValue);
    private bool _binding, _hover, _focusWithin;

    public TaskRowView(ITaskRowHost host, D1VPalette p)
    {
        _host = host;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        CornerRadius = new CornerRadius(4);
        _dot = Ui.Dot(p.Running, 8);
        _kind = Ui.Icon(Glyph.Terminal, 13, p.SecondaryText);
        _title = Ui.Text("", D1VTypography.RowTitle, p.Text);
        _title.TextTrimming = TextTrimming.CharacterEllipsis;
        _tags = Ui.Row(4);
        _ports = Quiet(p);
        _inlinePorts = Quiet(p);
        _inlinePorts.VerticalAlignment = VerticalAlignment.Center;
        _resources = Quiet(p);
        _status = Quiet(p);
        _stop = Ui.IconButton(TaskGlyph.Stop, ViewStrings.T("Tasks_Stop"), p, (_, _) => { if (_row is { } r) _host.Stop(r.Task.Id); }, 11);
        _restart = Ui.IconButton(Glyph.Refresh, ViewStrings.T("Tasks_Restart"), p, (_, _) => { if (_row is { } r) _host.Restart(r.Task.Id); }, 12);
        _pinIcon = Ui.Icon(Glyph.Pin, 13, p.SecondaryText);
        _pin = new ToggleButton
        {
            Content = _pinIcon, Padding = new Thickness(6), MinWidth = 28, MinHeight = 28,
            Background = p.Transparent, BorderThickness = new Thickness(0),
        };
        // No accent fill when checked: the filled pin in the text colour says it, in every theme.
        foreach (var (key, brush) in new[] { ("Checked", p.Transparent), ("CheckedPointerOver", p.Hover), ("CheckedPressed", p.Pressed) })
        {
            _pin.Resources["ToggleButtonBackground" + key] = brush;
            _pin.Resources["ToggleButtonBorderBrush" + key] = p.Transparent;
        }
        _pin.Click += (_, _) => { if (_row is { } r && !_binding) _host.SetPinned(r.Task.Id, _pin.IsChecked == true); };

        var text = Ui.Column(2, _title, Ui.Row(6, _tags, _inlinePorts));
        text.VerticalAlignment = VerticalAlignment.Center;
        // Two fixed slots: pin, then Stop or Restart (never both).
        var actions = new Grid { Width = 56, ColumnDefinitions = { new ColumnDefinition(), new ColumnDefinition() } };
        Grid.SetColumn(_stop, 1);
        Grid.SetColumn(_restart, 1);
        actions.Children.Add(_pin);
        actions.Children.Add(_stop);
        actions.Children.Add(_restart);
        UIElement[] trailing = host.Compact ? [_status, actions] : [_ports, _resources, _status, actions];
        _columns = Ui.Columns(host.Compact ? "12,18,*,Auto,Auto" : "12,18,*,112,116,92,Auto", 8, [_dot, _kind, text, .. trailing]);
        if (host.Compact) _status.MaxWidth = 180;
        _root = new Grid
        {
            MinHeight = 44, Padding = new Thickness(8, 4, 8, 4), CornerRadius = new CornerRadius(4), Background = p.Transparent,
            Children = { _columns },
        };
        Content = _root;

        PointerEntered += (_, _) => { _hover = true; Reveal(); };
        PointerExited += (_, _) => { _hover = false; Reveal(); };
        PointerCanceled += (_, _) => { _hover = false; Reveal(); };
        GotFocus += (_, _) => { _focusWithin = true; Reveal(); };
        LostFocus += (_, _) => DispatcherQueue.TryEnqueue(() => { _focusWithin = HasFocusWithin(); Reveal(); });
        Tapped += (_, e) => { if (!IsFromButton(e.OriginalSource)) Activate(); };
        KeyDown += (_, e) =>
        {
            if (e.OriginalSource != (object)this || e.Key is not (Windows.System.VirtualKey.Enter or Windows.System.VirtualKey.Space)) return;
            e.Handled = true;
            Activate();
        };
        Unloaded += (_, _) => TaskParts.CloseToolTips(_root.XamlRoot is null ? (UIElement)this : _root);
        if (!host.Compact) SizeChanged += (_, e) => FitColumns(TaskRowColumns.For(e.NewSize.Width));
        var menu = new MenuFlyout();
        menu.Opening += (_, _) => FillMenu(menu);
        ContextFlyout = menu;
    }

    private static TextBlock Quiet(D1VPalette p)
    {
        var text = Ui.Text("", D1VTypography.Caption, p.SecondaryText);
        text.HorizontalAlignment = HorizontalAlignment.Right;
        text.TextTrimming = TextTrimming.CharacterEllipsis;
        // Digits of one width, so a ticking value does not move.
        Microsoft.UI.Xaml.Documents.Typography.SetNumeralAlignment(text, FontNumeralAlignment.Tabular);
        return text;
    }

    internal static Brush StateBrush(LocalTaskState state, D1VPalette p) => LocalAgentStyle.Tone(state) switch
    {
        LocalStatusTone.Running => p.Running,
        LocalStatusTone.Waiting => p.Waiting,
        LocalStatusTone.Failure => p.Failure,
        LocalStatusTone.Success => p.Success,
        _ => p.Idle,
    };

    public void Activate()
    {
        if (_row is { } r) _host.Select(r.Task.Id);
    }

    private static bool IsFromButton(object source)
    {
        for (var node = source as DependencyObject; node is not null and not TaskRowView; node = VisualTreeHelper.GetParent(node))
            if (node is ButtonBase) return true;
        return false;
    }

    private bool HasFocusWithin()
    {
        if (XamlRoot is null) return false;
        for (var node = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject; node is not null; node = VisualTreeHelper.GetParent(node))
            if (ReferenceEquals(node, this)) return true;
        return false;
    }

    private void Reveal()
    {
        var selected = _row?.IsSelected == true;
        var show = _hover || _focusWithin || selected;
        foreach (var (button, on) in new (ButtonBase, bool)[] { (_pin, show || _row?.IsPinned == true), (_stop, show), (_restart, show) })
        {
            button.Opacity = on ? 1 : 0;
            button.IsHitTestVisible = on;
        }
        var p = Ui.PaletteOf(this);
        _root.Background = selected ? p.Selected : _hover ? p.Hover : p.Transparent;
    }

    private void FillMenu(MenuFlyout menu)
    {
        menu.Items.Clear();
        if (_row is not { } row) return;
        var id = row.Task.Id;
        if (row.IsActive) menu.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_Stop"), TaskGlyph.Stop, () => _host.Stop(id)));
        if (row.CanRestart) menu.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_Restart"), Glyph.Refresh, () => _host.Restart(id)));
        var pinned = row.IsPinned;
        var pin = new ToggleMenuFlyoutItem { Text = ViewStrings.T("Tasks_Pin"), IsChecked = pinned };
        pin.Click += (_, _) => _host.SetPinned(id, !pinned);
        menu.Items.Add(pin);
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_OpenSession"), Glyph.Chat, () => _host.OpenSession(row.Task.Origin.SessionId)));
    }

    /// <summary>Fits the columns to the row's width. A finished task has no ports or load to show, so its outcome takes their room.</summary>
    private void FitColumns(TaskRowColumns layout)
    {
        _layout = layout;
        if (_host.Compact) return;
        var ended = _row?.Task.State.IsTerminal() == true;
        _columns.ColumnDefinitions[3].Width = new GridLength(layout.Ports);
        _columns.ColumnDefinitions[4].Width = new GridLength(layout.Resources);
        _columns.ColumnDefinitions[5].Width = new GridLength(layout.Status);
        var span = ended && layout.Ports > 0;
        Grid.SetColumn(_status, span ? 3 : 5);
        Grid.SetColumnSpan(_status, span ? 3 : 1);
        _ports.Visibility = layout.Ports > 0 && !ended ? Visibility.Visible : Visibility.Collapsed;
        _resources.Visibility = layout.Resources > 0 && !ended ? Visibility.Visible : Visibility.Collapsed;
        _inlinePorts.Visibility = layout.PortsInline && _inlinePorts.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Bind(TaskItemRow row, DateTimeOffset now)
    {
        _binding = true;
        // A recycled element must not keep the hover or focus of the task it showed before.
        if (_row is not null && _row.Key != row.Key)
        {
            _hover = _focusWithin = false;
            TaskParts.CloseToolTips(this);
        }
        _row = row;
        var p = Ui.PaletteOf(this);
        var task = row.Task;
        _dot.Fill = StateBrush(task.State, p);
        ToolTipService.SetToolTip(_dot, TaskBoardModel.StateTitle(task.State));
        _kind.Glyph = Ui.KindGlyph(TaskBoardModel.KindSymbol(task.Kind));
        ToolTipService.SetToolTip(_kind, TaskBoardModel.KindTitle(task.Kind));
        _title.Text = task.Title;
        // A tooltip that only repeats the title is noise.
        ToolTipService.SetToolTip(_title, task.Command is { } command && command != task.Title ? command : null);
        _tags.Children.Clear();
        if (row.ShowsSessionTag)
        {
            var tag = new HyperlinkButton
            {
                Content = Ui.Row(4, row.SessionEmoji is null ? Ui.Dot(p.SessionColor(row.SessionColor), 6) : new TextBlock { Text = row.SessionEmoji, FontFamily = Ui.Emoji, FontSize = 10 },
                    Ui.Text(row.SessionTitle, D1VTypography.Chip, p.SecondaryText)),
                Padding = new Thickness(4, 0, 4, 0), MinHeight = 0,
            };
            Ui.Help(tag, ViewStrings.T("Tasks_OpenSession"));
            tag.Click += (_, _) => _host.OpenSession(task.Origin.SessionId);
            _tags.Children.Add(tag);
        }
        _tags.Children.Add(Ui.Chip(row.AgentLabel, p.SecondaryText, p.Fill));
        _ports.Text = _inlinePorts.Text = row.PortsText;
        ToolTipService.SetToolTip(_ports, row.PortsText.Length > 0 ? row.PortsText : null);
        _inlinePorts.Visibility = (_host.Compact || _layout.PortsInline) && row.PortsText.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _resources.Text = row.ResourcesText ?? "";
        _status.Text = TaskExitStatus.StatusText(task, now);
        _status.Foreground = task.State is LocalTaskState.Failed or LocalTaskState.Lost ? p.Failure : p.SecondaryText;
        ToolTipService.SetToolTip(_status, task.State.IsTerminal() ? _status.Text : null);
        _stop.Visibility = row.IsActive ? Visibility.Visible : Visibility.Collapsed;
        _restart.Visibility = row.CanRestart ? Visibility.Visible : Visibility.Collapsed;
        _pin.IsChecked = row.IsPinned;
        _pinIcon.Glyph = row.IsPinned ? TaskGlyph.Pinned : Glyph.Pin;
        _pinIcon.Foreground = row.IsPinned ? p.Text : p.SecondaryText;
        var pinHelp = ViewStrings.T(row.IsPinned ? "Tasks_PinnedHelp" : "Tasks_Pin");
        Ui.Help(_pin, pinHelp);
        _pin.Visibility = _host.Compact && !row.IsActive && !row.IsPinned ? Visibility.Collapsed : Visibility.Visible;
        FitColumns(_layout);
        Reveal();
        AutomationProperties.SetName(this, task.Title);
        AutomationProperties.SetItemStatus(this, TaskBoardModel.StateTitle(task.State) + ", " + _status.Text);
        _binding = false;
    }

    /// <summary>Re-reads the runtime of a running task (once a second).</summary>
    public void Tick(DateTimeOffset now)
    {
        if (_row is { } row && TaskBoardModel.StatusTicks(row.Task)) _status.Text = TaskExitStatus.StatusText(row.Task, now);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed partial class Peer(TaskRowView owner) : FrameworkElementAutomationPeer(owner), IInvokeProvider
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.ListItem;

        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.Invoke ? this : base.GetPatternCore(patternInterface);

        public void Invoke() => owner.Activate();
    }
}

/// <summary>Elements of the non-task rows of a task list.</summary>
internal static class TaskRowElements
{
    public static string Kind(object row) => row switch
    {
        TaskItemRow => "task",
        TaskGroupRow => "group",
        TaskFinishedToggleRow => "finished",
        TaskEarlierRow => "earlier",
        _ => "empty",
    };

    public static FrameworkElement Create(string kind, ITaskRowHost host, FrameworkElement owner) => kind switch
    {
        "task" => new TaskRowView(host, Ui.PaletteOf(owner)),
        _ => new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false },
    };

    public static void Bind(FrameworkElement element, object row, ITaskRowHost host, D1VPalette p)
    {
        switch (element, row)
        {
            case (TaskRowView view, TaskItemRow task): view.Bind(task, DateTimeOffset.Now); break;
            case (ContentControl control, TaskGroupRow group): control.Content = GroupHeader(group, host, p); break;
            case (ContentControl control, TaskFinishedToggleRow finished): control.Content = FinishedToggle(finished, host, p); break;
            case (ContentControl control, TaskEarlierRow earlier): control.Content = EarlierToggle(earlier, host); break;
            case (ContentControl control, TaskEmptyRow empty): control.Content = Ui.EmptyState(Glyph.Tasks, empty.Text, null, p); break;
        }
    }

    private static FrameworkElement GroupHeader(TaskGroupRow group, ITaskRowHost host, D1VPalette p)
    {
        UIElement title;
        if (group.SessionId is { } sessionId)
        {
            var link = new HyperlinkButton
            {
                Content = Ui.Row(6, group.Emoji is null ? Ui.Dot(p.SessionColor(group.Color ?? 11), 8) : new TextBlock { Text = group.Emoji, FontFamily = Ui.Emoji, FontSize = 13 },
                    Ui.Text(group.Title, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold)),
                Padding = new Thickness(0),
            };
            Ui.Help(link, ViewStrings.T("Tasks_OpenSession"));
            link.Click += (_, _) => host.OpenSession(sessionId);
            title = link;
        }
        else
        {
            title = Ui.Row(6, group.GroupKey.TaskKind is { } kind ? Ui.Icon(Ui.KindGlyph(TaskBoardModel.KindSymbol(kind)), 13, p.SecondaryText) : null,
                Ui.Text(group.Title, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold));
        }
        var running = Ui.Text(ViewStrings.TF("Tasks_RunningCount", group.ActiveCount), D1VTypography.Caption, p.SecondaryText);
        Button? stopAll = null;
        if (group.OffersStopAll && group.SessionId is { } sid)
            stopAll = TaskParts.QuietButton(TaskGlyph.Stop, ViewStrings.T("Tasks_StopAll"), p, (_, _) => host.StopAll(sid));
        running.VerticalAlignment = VerticalAlignment.Center;
        var row = Ui.Columns("Auto,Auto,*,Auto", 8, title, running, null, stopAll);
        // The same 16 from either edge as the toolbar above and the rows' contents below.
        row.Margin = new Thickness(8, 8, 8, 0);
        row.MinHeight = 32;
        return row;
    }

    private static FrameworkElement FinishedToggle(TaskFinishedToggleRow row, ITaskRowHost host, D1VPalette p)
    {
        var finished = ViewStrings.TF("Tasks_FinishedCount", row.Count);
        var failed = row.FailedCount > 0 ? ViewStrings.TF("Tasks_FailedCount", row.FailedCount) : null;
        // Only the failures are red.
        var label = Ui.Text("", D1VTypography.Caption, p.SecondaryText);
        label.Inlines.Add(new Run { Text = finished });
        if (failed is not null)
        {
            label.Inlines.Add(new Run { Text = " · " });
            label.Inlines.Add(new Run { Text = failed, Foreground = p.Failure });
        }
        var button = new Button
        {
            Content = Ui.Row(6, Ui.Icon(row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight, D1VTypography.Chevron, p.SecondaryText), label),
            Background = p.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(8, 4, 8, 4),
            Margin = new Thickness(8, 0, 0, 0),
        };
        AutomationProperties.SetName(button, failed is null ? finished : finished + " · " + failed);
        button.Click += (_, _) => host.ToggleFinished(row.GroupKey);
        return button;
    }

    private static FrameworkElement EarlierToggle(TaskEarlierRow row, ITaskRowHost host)
    {
        var button = new HyperlinkButton
        {
            Content = ViewStrings.TF(row.IsShowing ? "Tasks_HideEarlier" : "Tasks_ShowEarlier", row.Count),
            Margin = new Thickness(8), Padding = new Thickness(8, 4, 8, 4),
        };
        Ui.Help(button, ViewStrings.T("Tasks_EarlierHelp"));
        button.Click += (_, _) => host.ToggleEarlier();
        return button;
    }
}

/// <summary>
/// The Background Tasks page (BackgroundTasksView.swift): every task of every local session with
/// filters (session, kind, state, ports, search), grouping, finished tasks folded, the 24-hour
/// window, and a detail pane with the output tail of the selected task.
/// </summary>
public sealed partial class BackgroundTasksPage : UserControl, ITaskRowHost
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly TaskBoardPageModel _model;
    private readonly VirtualList _list;
    private readonly FrameCoalescer _refresh;
    private readonly DispatcherTimer _clock;
    private readonly Grid _detailHost;
    private readonly Grid _toolbar;
    private readonly Border _divider;
    private readonly DropDownButton _sessionFilter, _kindFilter, _stateFilter;
    private readonly ToggleButton _portsFilter;
    private readonly ComboBox _grouping;
    private TaskDetailView? _detail;

    public BackgroundTasksPage(WorkbenchServices services, IWorkbenchNavigator navigator)
    {
        _services = services;
        _navigator = navigator;
        _model = new TaskBoardPageModel(services.Store);
        _list = new VirtualList(TaskRowElements.Kind, k => TaskRowElements.Create(k, this, this),
            (e, r) => TaskRowElements.Bind(e, r, this, Ui.PaletteOf(this)), r => ((TaskListRow)r).Key, spacing: 2);
        _refresh = new FrameCoalescer(Apply);
        _model.Invalidated += _refresh.Request;

        _sessionFilter = new DropDownButton();
        _kindFilter = new DropDownButton();
        _stateFilter = new DropDownButton();
        _portsFilter = new ToggleButton { Content = Ui.Row(6, new FontIcon { Glyph = "", FontFamily = D1VTypography.Icons, FontSize = 12 }, new TextBlock { Text = ViewStrings.T("Tasks_HasPorts") }) };
        // The content is an icon and a text in a row, which gives the toggle no name of its own; the
        // name is the visible label, so speech and voice control match what is on screen.
        AutomationProperties.SetName(_portsFilter, ViewStrings.T("Tasks_HasPorts"));
        _portsFilter.Click += (_, _) => _model.Filter = _model.Filter with { HasPorts = _portsFilter.IsChecked == true };
        var search = new TextBox { PlaceholderText = ViewStrings.T("Common_Search"), Width = 180 };
        AutomationProperties.SetName(search, ViewStrings.T("Tasks_Search"));
        search.TextChanged += (_, _) => _model.Filter = _model.Filter with { Search = search.Text };
        _grouping = new ComboBox { ItemsSource = new[] { ViewStrings.T("Tasks_BySession"), ViewStrings.T("Tasks_ByKind"), ViewStrings.T("Tasks_NoGroups") }, SelectedIndex = 0 };
        AutomationProperties.SetName(_grouping, ViewStrings.T("Tasks_GroupTasks"));
        _grouping.SelectionChanged += (_, _) => _model.Grouping = _grouping.SelectedIndex switch { 1 => TaskGrouping.Kind, 2 => TaskGrouping.None, _ => TaskGrouping.Session };
        BuildFilterMenus();

        var filters = new FlowPanel { LastAtEnd = true };
        foreach (var filter in new FrameworkElement[] { _sessionFilter, _kindFilter, _stateFilter, _portsFilter, Ui.Row(8, search, _grouping) })
            filters.Children.Add(filter);
        _toolbar = TaskParts.Toolbar(filters);
        _divider = new Border { Height = 1, Background = Ui.Palette.Divider };

        // No heading of its own: the window title and the selector already say where this is.
        // A row's padding (8) puts its state dot on the toolbar's edge.
        _list.Margin = new Thickness(8, 4, 8, 8);
        _detailHost = new Grid { Visibility = Visibility.Collapsed };
        var body = Ui.Columns("*,Auto", 0, _list, _detailHost);
        var board = Ui.Rows("Auto,Auto,*", _toolbar, _divider, body);
        board.SizeChanged += (_, e) => PlaceDetail(e.NewSize.Width);
        Content = WithSchedules(board);

        _clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _clock.Tick += (_, _) => Tick();
        services.Store.PropertyChanged += OnStoreChanged;
        Loaded += (_, _) => { _clock.Start(); Apply(); };
        Unloaded += (_, _) => { _clock.Stop(); _refresh.Cancel(); services.Store.PropertyChanged -= OnStoreChanged; _detail?.Stop(); };
    }

    /// <summary>"Tasks" and "Scheduled" above the page.</summary>
    private Grid WithSchedules(FrameworkElement board)
    {
        // An item pads its text by 12, so 4 puts the words on the page's 16.
        var sections = new SelectorBar { HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(4, 4, 16, 0) };
        AutomationProperties.SetName(sections, ViewStrings.T("Sidebar_BackgroundTasks"));
        // Focus that was only handed over (the page opening, a mouse choice) draws no frame; Tab and arrows still do.
        sections.GotFocus += (_, e) =>
        {
            if (e.OriginalSource is SelectorBarItem { FocusState: FocusState.Programmatic } item) item.Focus(FocusState.Pointer);
        };
        var tasks = new SelectorBarItem { Text = Core.Localization.L.T("Tasks"), IsSelected = true };
        var scheduled = new SelectorBarItem { Text = Core.Localization.L.T("Scheduled") };
        sections.Items.Add(tasks);
        sections.Items.Add(scheduled);
        SchedulesView? schedules = null;
        var host = new Grid { Children = { board } };
        sections.SelectionChanged += (_, _) =>
        {
            var show = sections.SelectedItem == scheduled;
            TaskParts.CloseToolTips(sections);
            if (show && schedules is null) host.Children.Add(schedules = new SchedulesView(_services, _navigator));
            board.Visibility = show ? Visibility.Collapsed : Visibility.Visible;
            if (schedules is not null) schedules.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        };
        return Ui.Rows("Auto,*", sections, host);
    }

    public TaskBoardPageModel Model => _model;
    public VirtualList List => _list;
    public FrameCoalescer Coalescer => _refresh;
    public bool Compact => false;

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Sessions)) BuildFilterMenus();
    }

    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void Apply()
    {
        _model.Refresh();
        _list.Update(_model.Rows.Cast<object>().ToList());
        UpdateDetail();
    }

    private void Tick()
    {
        var now = DateTimeOffset.Now;
        _detail?.Tick(now);
        for (var i = 0; i < _list.Items.Count; i++)
            if (_list.ElementAt(i) is TaskRowView view) view.Tick(now);
    }

    private void UpdateDetail()
    {
        var task = _model.SelectedTask;
        if (task is null)
        {
            var closed = _detail?.TaskId;
            _detail?.Stop();
            _detail = null;
            _detailHost.Children.Clear();
            PlaceDetail(ActualWidth);
            if (closed is not null) DispatcherQueue.TryEnqueue(() => FocusRow(closed));
            return;
        }
        if (_detail?.TaskId != task.Id)
        {
            _detail?.Stop();
            _detail = new TaskDetailView(_services, this, task.Id);
            _detailHost.Children.Clear();
            _detailHost.Children.Add(_detail);
            PlaceDetail(ActualWidth);
        }
        _detail.Bind(task);
    }

    /// <summary>Beside the list under the toolbar, or in a narrow window over the whole board.</summary>
    private void PlaceDetail(double width)
    {
        var open = _detail is not null;
        var place = TaskDetailPlacement.For(width);
        var full = open && place.FullPage;
        if (full && _list.Visibility == Visibility.Visible) TaskParts.CloseToolTips(this);
        _toolbar.Visibility = _divider.Visibility = _list.Visibility = full ? Visibility.Collapsed : Visibility.Visible;
        _detailHost.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetColumn(_detailHost, full ? 0 : 1);
        Grid.SetColumnSpan(_detailHost, full ? 2 : 1);
        _detailHost.Width = full ? double.NaN : place.Width;
        _detailHost.Margin = full ? new Thickness(16, 8, 16, 16) : new Thickness(0, 8, 16, 16);
        _detail?.SetFullPage(full);
    }

    private void FocusRow(string taskId)
    {
        for (var i = 0; i < _list.Items.Count; i++)
            if (_list.Items[i] is TaskItemRow row && row.Task.Id == taskId && _list.ElementAt(i) is TaskRowView view)
                view.Focus(FocusState.Programmatic);
    }

    private void BuildFilterMenus()
    {
        var filter = _model.Filter;
        var sessions = new MenuFlyout();
        sessions.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_AllSessions"), null, () => SetFilter(_model.Filter with { SessionId = null })));
        sessions.Items.Add(new MenuFlyoutSeparator());
        foreach (var session in _services.Store.Sessions)
        {
            var id = session.Id;
            sessions.Items.Add(Ui.MenuItem((session.Emoji is { } e ? e + " " : "") + session.Title, null, () => SetFilter(_model.Filter with { SessionId = id })));
        }
        _sessionFilter.Flyout = sessions;
        _sessionFilter.Content = new TextBlock
        {
            Text = filter.SessionId is { } sid ? TaskBoardModel.SessionTitle(sid, _services.Store.Session(sid)) : ViewStrings.T("Tasks_AllSessions"),
            MaxWidth = 200, TextTrimming = TextTrimming.CharacterEllipsis,
        };

        var kinds = new MenuFlyout();
        kinds.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_AllKinds"), null, () => SetFilter(_model.Filter with { Kind = null })));
        kinds.Items.Add(new MenuFlyoutSeparator());
        foreach (var kind in TaskBoardModel.AllKinds)
        {
            var k = kind;
            kinds.Items.Add(Ui.MenuItem(TaskBoardModel.KindTitle(k), Ui.KindGlyph(TaskBoardModel.KindSymbol(k)), () => SetFilter(_model.Filter with { Kind = k })));
        }
        _kindFilter.Flyout = kinds;
        _kindFilter.Content = filter.Kind is { } fk ? TaskBoardModel.KindTitle(fk) : ViewStrings.T("Tasks_AllKinds");

        var states = new MenuFlyout();
        states.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_AllStates"), null, () => SetFilter(_model.Filter with { State = TaskStateFilter.All })));
        states.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_Active"), null, () => SetFilter(_model.Filter with { State = TaskStateFilter.Active })));
        states.Items.Add(Ui.MenuItem(ViewStrings.T("Tasks_Finished"), null, () => SetFilter(_model.Filter with { State = TaskStateFilter.Finished })));
        states.Items.Add(new MenuFlyoutSeparator());
        foreach (var state in new[] { LocalTaskState.Running, LocalTaskState.Waiting, LocalTaskState.Queued, LocalTaskState.Succeeded, LocalTaskState.Failed, LocalTaskState.Stopped, LocalTaskState.Lost })
        {
            var s = state;
            states.Items.Add(Ui.MenuItem(TaskBoardModel.StateTitle(s), null, () => SetFilter(_model.Filter with { State = TaskStateFilter.Only(s) })));
        }
        _stateFilter.Flyout = states;
        _stateFilter.Content = filter.State.Kind switch
        {
            TaskStateFilterKind.Active => ViewStrings.T("Tasks_Active"),
            TaskStateFilterKind.Finished => ViewStrings.T("Tasks_Finished"),
            TaskStateFilterKind.State when filter.State.State is { } st => TaskBoardModel.StateTitle(st),
            _ => ViewStrings.T("Tasks_AllStates"),
        };
    }

    private void SetFilter(TaskFilter filter)
    {
        _model.Filter = filter;
        BuildFilterMenus();
    }

    // ITaskRowHost
    public void Select(string taskId) => _model.SelectedTaskId = taskId;
    public void Stop(string taskId) => _model.Stop(taskId);
    public void Restart(string taskId) => _model.Restart(taskId);
    public void SetPinned(string taskId, bool pinned) => _model.SetPinned(taskId, pinned);
    public void OpenSession(string sessionId) => _navigator.ShowSession(sessionId);
    public void StopAll(string sessionId) => _model.StopAll(sessionId);
    public void ToggleFinished(TaskGroupKey key) => _model.ToggleFinished(key);
    public void ToggleEarlier() => _model.ShowsEarlier = !_model.ShowsEarlier;
    internal void CloseDetail() => _model.SelectedTaskId = null;
}

/// <summary>
/// The side panel's Tasks pane: only this session's tasks. Running ones with Stop (Stop All when
/// more than one), finished ones folded under "Finished N" with how many failed.
/// </summary>
public sealed partial class SessionTasksPane : UserControl, ITaskRowHost
{
    private readonly SessionTasksModel _model;
    private readonly IWorkbenchNavigator _navigator;
    private readonly VirtualList _list;
    private readonly FrameCoalescer _refresh;
    private readonly TextBlock _header;
    private readonly Button _stopAll;
    private readonly DispatcherTimer _clock;

    public SessionTasksPane(WorkbenchServices services, IWorkbenchNavigator navigator, string sessionId)
    {
        _navigator = navigator;
        _model = new SessionTasksModel(services.Store, sessionId);
        _list = new VirtualList(TaskRowElements.Kind, k => TaskRowElements.Create(k, this, this),
            (e, r) => TaskRowElements.Bind(e, r, this, Ui.PaletteOf(this)), r => ((TaskListRow)r).Key, spacing: 2);
        _refresh = new FrameCoalescer(Apply);
        _model.Invalidated += _refresh.Request;
        var p = Ui.Palette;
        _header = Ui.Text("", D1VTypography.SectionLabel, p.SecondaryText, D1VTypography.SemiBold);
        _stopAll = TaskParts.QuietButton(TaskGlyph.Stop, ViewStrings.T("Tasks_StopAll"), p, (_, _) => _model.StopAll());
        _header.VerticalAlignment = VerticalAlignment.Center;
        var header = Ui.Columns("*,Auto", 6, _header, _stopAll);
        header.Padding = new Thickness(16, 8, 16, 0);
        header.MinHeight = 40;
        _list.Margin = new Thickness(8, 0, 8, 8);
        Content = Ui.Rows("Auto,*", header, _list);
        _clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _clock.Tick += (_, _) =>
        {
            var now = DateTimeOffset.Now;
            for (var i = 0; i < _list.Items.Count; i++) if (_list.ElementAt(i) is TaskRowView view) view.Tick(now);
        };
        Loaded += (_, _) => { _clock.Start(); Apply(); };
        Unloaded += (_, _) => { _clock.Stop(); _refresh.Cancel(); };
    }

    public SessionTasksModel Model => _model;
    public bool Compact => true;

    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void Apply()
    {
        _model.Refresh();
        _list.Update(_model.Rows.Cast<object>().ToList());
        var summary = _model.Summary;
        _header.Text = summary.Running.IsEmpty ? "" : summary.RunningHeader;
        _stopAll.Visibility = summary.OffersStopAll ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>A click on a task of the session opens it on the Background Tasks page (macOS WorkbenchSessionTasks.open).</summary>
    public void Select(string taskId) => _navigator.ShowBackgroundTask(taskId);
    public void Stop(string taskId) => _model.Stop(taskId);
    public void Restart(string taskId) => _model.Restart(taskId);
    public void SetPinned(string taskId, bool pinned) => _model.SetPinned(taskId, pinned);
    public void OpenSession(string sessionId) => _navigator.ShowSession(sessionId);
    public void StopAll(string sessionId) => _model.StopAll();
    public void ToggleFinished(TaskGroupKey key) => _model.ToggleFinished();
    public void ToggleEarlier() { }
}
