using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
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

/// <summary>One task: state dot, kind, title, session and agent tags, ports, CPU and memory, runtime or exit code, and Stop / Restart / Pin.</summary>
internal sealed partial class TaskRowView : Grid
{
    private readonly ITaskRowHost _host;
    private readonly Microsoft.UI.Xaml.Shapes.Ellipse _dot;
    private readonly FontIcon _kind;
    private readonly TextBlock _title;
    private readonly StackPanel _tags;
    private readonly TextBlock _ports;
    private readonly TextBlock _resources;
    private readonly TextBlock _status;
    private readonly Button _stop;
    private readonly Button _restart;
    private readonly ToggleButton _pin;
    private TaskItemRow? _row;
    private bool _binding;

    public TaskRowView(ITaskRowHost host, D1VPalette p)
    {
        _host = host;
        MinHeight = host.Compact ? 44 : 40;
        CornerRadius = new CornerRadius(6);
        Padding = new Thickness(8, 4, 6, 4);
        Background = p.Transparent;
        _dot = Ui.Dot(p.Running, 8);
        _kind = Ui.Icon(Glyph.Terminal, 13, p.SecondaryText);
        _title = Ui.Text("", D1VTypography.RowTitle, p.Text);
        _tags = Ui.Row(4);
        _ports = Ui.Text("", D1VTypography.Caption, p.Link, mono: true);
        _resources = Ui.Text("", D1VTypography.Caption, p.SecondaryText);
        _status = Ui.Text("", D1VTypography.Caption, p.SecondaryText, mono: true);
        _stop = Ui.IconButton(Glyph.Stop, ViewStrings.T("Tasks_Stop"), p, (_, _) => { if (_row is { } r) _host.Stop(r.Task.Id); }, 12);
        _restart = Ui.IconButton(Glyph.Refresh, ViewStrings.T("Tasks_Restart"), p, (_, _) => { if (_row is { } r) _host.Restart(r.Task.Id); }, 12);
        _pin = new ToggleButton
        {
            Content = Ui.Icon(Glyph.Pin, 12, p.SecondaryText), Padding = new Thickness(6), MinWidth = 28, MinHeight = 28,
            Background = p.Transparent, BorderThickness = new Thickness(0),
        };
        Ui.Help(_pin, ViewStrings.T("Tasks_Pin"));
        _pin.Click += (_, _) => { if (_row is { } r && !_binding) _host.SetPinned(r.Task.Id, _pin.IsChecked == true); };

        var text = Ui.Column(2, _title, Ui.Row(6, _tags, host.Compact ? _ports : null));
        var actions = Ui.Row(0, _pin, _restart, _stop);
        UIElement[] trailing = host.Compact ? [_status, actions] : [_ports, _resources, _status, actions];
        var columns = Ui.Columns(host.Compact ? "12,18,*,Auto,Auto" : "12,18,*,Auto,Auto,Auto,Auto", 8,
            [_dot, _kind, text, .. trailing]);
        Children.Add(columns);
        PointerEntered += (_, _) => { if (_row?.IsSelected != true) Background = Ui.PaletteOf(this).Hover; };
        PointerExited += (_, _) => { if (_row?.IsSelected != true) Background = Ui.PaletteOf(this).Transparent; };
        Tapped += (_, _) => { if (_row is { } r) _host.Select(r.Task.Id); };
    }

    public void Bind(TaskItemRow row, DateTimeOffset now)
    {
        _binding = true;
        _row = row;
        var p = Ui.PaletteOf(this);
        var task = row.Task;
        _dot.Fill = LocalAgentStyle.Tone(task.State) switch
        {
            LocalStatusTone.Running => p.Running,
            LocalStatusTone.Waiting => p.Waiting,
            LocalStatusTone.Failure => p.Failure,
            LocalStatusTone.Success => p.Success,
            _ => p.Idle,
        };
        ToolTipService.SetToolTip(_dot, TaskBoardModel.StateTitle(task.State));
        _kind.Glyph = Ui.KindGlyph(TaskBoardModel.KindSymbol(task.Kind));
        ToolTipService.SetToolTip(_kind, TaskBoardModel.KindTitle(task.Kind));
        _title.Text = task.Title;
        ToolTipService.SetToolTip(_title, task.Command ?? task.Title);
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
        if (row.IsPinned) _tags.Children.Add(Ui.Help(Ui.Icon(Glyph.Pin, 10, p.TertiaryText), ViewStrings.T("Tasks_PinnedHelp")));
        _ports.Text = row.PortsText;
        _resources.Text = row.ResourcesText ?? "";
        _status.Text = TaskExitStatus.StatusText(task, now);
        _stop.Visibility = row.IsActive ? Visibility.Visible : Visibility.Collapsed;
        _restart.Visibility = row.CanRestart ? Visibility.Visible : Visibility.Collapsed;
        _pin.IsChecked = row.IsPinned;
        _pin.Visibility = _host.Compact && !row.IsActive ? Visibility.Collapsed : Visibility.Visible;
        Background = row.IsSelected ? p.Selected : p.Transparent;
        AutomationProperties.SetName(this, task.Title);
        AutomationProperties.SetItemStatus(this, TaskBoardModel.StateTitle(task.State) + ", " + _status.Text);
        _binding = false;
    }

    /// <summary>Re-reads the runtime of a running task (once a second).</summary>
    public void Tick(DateTimeOffset now)
    {
        if (_row is { } row && TaskBoardModel.StatusTicks(row.Task)) _status.Text = TaskExitStatus.StatusText(row.Task, now);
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
                Padding = new Thickness(2, 0, 2, 0),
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
            stopAll = Ui.Button(ViewStrings.T("Tasks_StopAll"), (_, _) => host.StopAll(sid), glyph: Glyph.Stop);
        var row = Ui.Columns("Auto,Auto,*,Auto", 8, title, running, null, stopAll);
        row.Margin = new Thickness(4, 10, 4, 2);
        return row;
    }

    private static FrameworkElement FinishedToggle(TaskFinishedToggleRow row, ITaskRowHost host, D1VPalette p)
    {
        var text = ViewStrings.TF("Tasks_FinishedCount", row.Count) + (row.FailedCount > 0 ? " · " + ViewStrings.TF("Tasks_FailedCount", row.FailedCount) : "");
        var button = new Button
        {
            Content = Ui.Row(6, Ui.Icon(row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight, D1VTypography.Chevron, p.SecondaryText),
                Ui.Text(text, D1VTypography.Caption, row.FailedCount > 0 ? p.Failure : p.SecondaryText)),
            Background = p.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(8, 4, 8, 4),
        };
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => host.ToggleFinished(row.GroupKey);
        return button;
    }

    private static FrameworkElement EarlierToggle(TaskEarlierRow row, ITaskRowHost host)
    {
        var button = new HyperlinkButton
        {
            Content = ViewStrings.TF(row.IsShowing ? "Tasks_HideEarlier" : "Tasks_ShowEarlier", row.Count),
            Margin = new Thickness(4, 8, 4, 8),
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
        var search = new TextBox { PlaceholderText = ViewStrings.T("Common_Search"), MinWidth = 160 };
        AutomationProperties.SetName(search, ViewStrings.T("Tasks_Search"));
        search.TextChanged += (_, _) => _model.Filter = _model.Filter with { Search = search.Text };
        _grouping = new ComboBox { ItemsSource = new[] { ViewStrings.T("Tasks_BySession"), ViewStrings.T("Tasks_ByKind"), ViewStrings.T("Tasks_NoGroups") }, SelectedIndex = 0 };
        AutomationProperties.SetName(_grouping, ViewStrings.T("Tasks_GroupTasks"));
        _grouping.SelectionChanged += (_, _) => _model.Grouping = _grouping.SelectedIndex switch { 1 => TaskGrouping.Kind, 2 => TaskGrouping.None, _ => TaskGrouping.Session };
        BuildFilterMenus();

        var filterRow = new Grid { ColumnSpacing = 6, Padding = new Thickness(16, 12, 16, 10) };
        var left = Ui.Row(6, _sessionFilter, _kindFilter, _stateFilter, _portsFilter);
        var right = Ui.Row(6, search, _grouping);
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        filterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(right, 2);
        filterRow.Children.Add(left);
        filterRow.Children.Add(right);

        var title = Ui.Text(ViewStrings.T("Sidebar_BackgroundTasks"), D1VTypography.PageTitle, Ui.Palette.Text, D1VTypography.SemiBold);
        title.Margin = new Thickness(16, 16, 16, 0);
        _list.Margin = new Thickness(10, 0, 10, 0);
        var listColumn = Ui.Rows("Auto,Auto,Auto,*", title, filterRow, new Border { Height = 1, Background = Ui.Palette.Divider }, _list);
        _detailHost = new Grid { Width = 0 };
        var root = Ui.Columns("*,Auto", 0, listColumn, _detailHost);
        Content = WithSchedules(root);

        _clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _clock.Tick += (_, _) => Tick();
        services.Store.PropertyChanged += OnStoreChanged;
        Loaded += (_, _) => { _clock.Start(); Apply(); };
        Unloaded += (_, _) => { _clock.Stop(); _refresh.Cancel(); services.Store.PropertyChanged -= OnStoreChanged; _detail?.Stop(); };
    }

    /// <summary>"Tasks" and "Scheduled" above the page.</summary>
    private Grid WithSchedules(FrameworkElement board)
    {
        var sections = new SelectorBar { HorizontalAlignment = HorizontalAlignment.Center };
        var tasks = new SelectorBarItem { Text = Core.Localization.L.T("Tasks"), IsSelected = true };
        var scheduled = new SelectorBarItem { Text = Core.Localization.L.T("Scheduled") };
        sections.Items.Add(tasks);
        sections.Items.Add(scheduled);
        SchedulesView? schedules = null;
        var host = new Grid { Children = { board } };
        sections.SelectionChanged += (_, _) =>
        {
            var show = sections.SelectedItem == scheduled;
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
        for (var i = 0; i < _list.Items.Count; i++)
            if (_list.ElementAt(i) is TaskRowView view) view.Tick(now);
    }

    private void UpdateDetail()
    {
        var task = _model.SelectedTask;
        if (task is null)
        {
            _detail?.Stop();
            _detail = null;
            _detailHost.Children.Clear();
            _detailHost.Width = 0;
            return;
        }
        if (_detail?.TaskId != task.Id)
        {
            _detail?.Stop();
            _detail = new TaskDetailView(_services, this, task.Id);
            _detailHost.Children.Clear();
            _detailHost.Children.Add(_detail);
            _detailHost.Width = 380;
        }
        _detail.Bind(task);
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
        _sessionFilter.Content = filter.SessionId is { } sid ? TaskBoardModel.SessionTitle(sid, _services.Store.Session(sid)) : ViewStrings.T("Tasks_AllSessions");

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

/// <summary>The selected task on the Background Tasks page: command, folder, timing, who it wakes, and its output tail (polled every second while shown).</summary>
internal sealed partial class TaskDetailView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly TaskOutputModel _output;
    private readonly TextBlock _title, _meta, _command, _outputText;
    private readonly ScrollViewer _outputScroll;
    private readonly DispatcherTimer _poll;

    public TaskDetailView(WorkbenchServices services, BackgroundTasksPage page, string taskId)
    {
        _services = services;
        TaskId = taskId;
        _output = new TaskOutputModel(services.Store, taskId);
        var p = Ui.Palette;
        _title = Ui.Text("", D1VTypography.RowTitle + 2, p.Text, D1VTypography.SemiBold, wrap: true);
        _meta = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _command = Ui.Text("", D1VTypography.Mono, p.Text, wrap: true, mono: true, selectable: true);
        _outputText = Ui.Text("", 12, p.Text, wrap: true, mono: true, selectable: true);
        _outputText.VerticalAlignment = VerticalAlignment.Top;
        _outputScroll = new ScrollViewer { Content = _outputText, Padding = new Thickness(10) };
        var outputBox = new Border { Child = _outputScroll, Background = p.CodeBackground, CornerRadius = new CornerRadius(6) };
        var close = Ui.IconButton(Glyph.Close, ViewStrings.T("Common_Close"), p, (_, _) => page.CloseDetail());
        var header = Ui.Columns("*,Auto", 6, _title, close);
        var root = Ui.Rows("Auto,Auto,Auto,Auto,*", header, _meta, new Border { Child = _command, Background = p.Fill, CornerRadius = new CornerRadius(6), Padding = new Thickness(8), Margin = new Thickness(0, 8, 0, 8) },
            Ui.SectionTitle(ViewStrings.T("Tasks_Output"), p), outputBox);
        root.RowSpacing = 4;
        Content = new Border { Child = root, Padding = new Thickness(14), BorderBrush = p.Divider, BorderThickness = new Thickness(1, 0, 0, 0), Background = p.Surface };
        _poll = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _poll.Tick += (_, _) => AsyncHandler.Run(PollAsync);
        Loaded += (_, _) => { _poll.Start(); AsyncHandler.Run(PollAsync); };
    }

    public string TaskId { get; }

    public void Stop() => _poll.Stop();

    public void Bind(LocalTaskInfo task)
    {
        var sessions = _services.Store.Directory.ById;
        _title.Text = task.Title;
        var parts = new List<string>
        {
            TaskBoardModel.KindTitle(task.Kind),
            TaskBoardModel.StateTitle(task.State),
            TaskExitStatus.StatusText(task, DateTimeOffset.Now),
            TaskBoardModel.WakeText(task.Wake, sessions),
        };
        if (task.Pid is { } pid) parts.Add("PID " + pid);
        if (task.Cwd is { } cwd) parts.Add(cwd);
        _meta.Text = string.Join(" · ", parts.Where(s => s.Length > 0));
        _command.Text = task.Command ?? task.Title;
    }

    private async Task PollAsync()
    {
        try
        {
            if (await _output.PollAsync())
            {
                _outputText.Text = _output.Text.Length == 0 ? ViewStrings.T("Tasks_NoOutput") : _output.Text;
                _outputScroll.ChangeView(null, double.MaxValue, null, disableAnimation: true);
            }
            else if (_outputText.Text.Length == 0) _outputText.Text = ViewStrings.T("Tasks_NoOutput");
        }
        catch (Exception) { }
    }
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
        _stopAll = Ui.Button(ViewStrings.T("Tasks_StopAll"), (_, _) => _model.StopAll(), glyph: Glyph.Stop);
        var header = Ui.Columns("*,Auto", 6, _header, _stopAll);
        header.Padding = new Thickness(12, 8, 8, 4);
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

    public void Select(string taskId) { }
    public void Stop(string taskId) => _model.Stop(taskId);
    public void Restart(string taskId) => _model.Restart(taskId);
    public void SetPinned(string taskId, bool pinned) => _model.SetPinned(taskId, pinned);
    public void OpenSession(string sessionId) => _navigator.ShowSession(sessionId);
    public void StopAll(string sessionId) => _model.StopAll();
    public void ToggleFinished(TaskGroupKey key) => _model.ToggleFinished();
    public void ToggleEarlier() { }
}
