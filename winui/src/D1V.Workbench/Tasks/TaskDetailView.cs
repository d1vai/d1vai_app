using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace D1V.Workbench.Tasks;

/// <summary>The selected task on the Background Tasks page: state, command, folder, who it wakes, and its output tail (polled every second while shown).</summary>
internal sealed partial class TaskDetailView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly TaskOutputModel _output;
    private readonly TextBlock _title, _status, _meta, _command, _outputText, _placeholder, _ended;
    private readonly Microsoft.UI.Xaml.Shapes.Ellipse _dot;
    private readonly ScrollViewer _outputScroll;
    private readonly Button _back, _close, _stop, _restart, _copy;
    private readonly DispatcherTimer _poll;
    private LocalTaskInfo? _task;
    private bool _loaded, _polling;

    public TaskDetailView(WorkbenchServices services, BackgroundTasksPage page, string taskId)
    {
        _services = services;
        TaskId = taskId;
        _output = new TaskOutputModel(services.Store, taskId);
        var p = Ui.Palette;
        _title = Ui.Text("", D1VTypography.RowTitle + 2, p.Text, D1VTypography.SemiBold, wrap: true, maxLines: 3);
        _title.VerticalAlignment = VerticalAlignment.Center;
        _dot = Ui.Dot(p.Running, 8);
        _status = Ui.Text("", D1VTypography.Caption, p.Text, wrap: true);
        Microsoft.UI.Xaml.Documents.Typography.SetNumeralAlignment(_status, FontNumeralAlignment.Tabular);
        _meta = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true, selectable: true);
        _command = Ui.Text("", D1VTypography.Mono, p.Text, wrap: true, mono: true, selectable: true);
        _outputText = Ui.Text("", D1VTypography.Mono, p.Text, wrap: true, mono: true, selectable: true);
        _outputText.VerticalAlignment = VerticalAlignment.Top;
        _outputScroll = new ScrollViewer { Content = _outputText, Padding = new Thickness(12, 8, 12, 8) };
        AutomationProperties.SetName(_outputText, ViewStrings.T("Tasks_Output"));
        _placeholder = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _placeholder.HorizontalAlignment = HorizontalAlignment.Center;
        _placeholder.VerticalAlignment = VerticalAlignment.Center;
        _placeholder.Margin = new Thickness(12);
        _ended = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        var endedBar = new Border { Child = _ended, Padding = new Thickness(12, 4, 12, 6), BorderBrush = p.Divider, BorderThickness = new Thickness(0, 1, 0, 0) };
        _ended.RegisterPropertyChangedCallback(TextBlock.TextProperty, (_, _) => endedBar.Visibility = _ended.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed);
        endedBar.Visibility = Visibility.Collapsed;
        var log = new Grid { Children = { _outputScroll, _placeholder } };
        var outputBox = new Border { Child = Ui.Rows("*,Auto", log, endedBar), Background = p.CodeBackground, CornerRadius = new CornerRadius(8), MinHeight = 96 };

        _back = Ui.IconButton(Glyph.ChevronLeft, ViewStrings.T("Tasks_Back"), p, (_, _) => page.CloseDetail());
        _close = Ui.IconButton(Glyph.Close, ViewStrings.T("Common_Close"), p, (_, _) => page.CloseDetail());
        _stop = Ui.IconButton(TaskGlyph.Stop, ViewStrings.T("Tasks_Stop"), p, (_, _) => page.Stop(TaskId), 11);
        _restart = Ui.IconButton(Glyph.Refresh, ViewStrings.T("Tasks_Restart"), p, (_, _) => page.Restart(TaskId), 12);
        _copy = Ui.IconButton(Glyph.Copy, ViewStrings.T("Tasks_CopyOutput"), p, (_, _) => Ui.CopyText(_output.Text), 12);
        _copy.IsEnabled = false;
        var header = Ui.Columns("Auto,*,Auto,Auto,Auto", 4, _back, _title, _restart, _stop, _close);
        var statusRow = Ui.Columns("Auto,*", 8, _dot, _status);
        var command = new Border
        {
            Child = new ScrollViewer { Content = _command, MaxHeight = 96 },
            Background = p.Fill, CornerRadius = new CornerRadius(4), Padding = new Thickness(8), Margin = new Thickness(0, 4, 0, 4),
        };
        var outputTitle = Ui.SectionTitle(ViewStrings.T("Tasks_Output"), p);
        outputTitle.VerticalAlignment = VerticalAlignment.Center;
        var outputHeader = Ui.Columns("*,Auto", 8, outputTitle, _copy);
        var root = Ui.Rows("Auto,Auto,Auto,Auto,Auto,*", header, statusRow, _meta, command, outputHeader, outputBox);
        root.RowSpacing = 4;
        Content = new Border
        {
            Child = root, Padding = new Thickness(12), Background = p.Surface,
            BorderBrush = p.Divider, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8),
        };

        var escape = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Escape };
        escape.Invoked += (_, e) => { e.Handled = true; page.CloseDetail(); };
        KeyboardAccelerators.Add(escape);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;

        _poll = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _poll.Tick += (_, _) => AsyncHandler.Run(PollAsync);
        Loaded += (_, _) =>
        {
            _poll.Start();
            AsyncHandler.Run(PollAsync);
            if (_back.Visibility == Visibility.Visible) _back.Focus(FocusState.Programmatic);
        };
        SetFullPage(false);
    }

    public string TaskId { get; }

    public void Stop() => _poll.Stop();

    /// <summary>Over the whole board it is left with Back; beside the list, with Close.</summary>
    public void SetFullPage(bool full)
    {
        _back.Visibility = full ? Visibility.Visible : Visibility.Collapsed;
        _close.Visibility = full ? Visibility.Collapsed : Visibility.Visible;
    }

    public void Bind(LocalTaskInfo task)
    {
        _task = task;
        var p = Ui.PaletteOf(this);
        var sessions = _services.Store.Directory.ById;
        _title.Text = task.Title;
        _dot.Fill = TaskRowView.StateBrush(task.State, p);
        Tick(DateTimeOffset.Now);
        var parts = new List<string> { TaskBoardModel.KindTitle(task.Kind), TaskBoardModel.WakeText(task.Wake, sessions) };
        if (task.Pid is { } pid) parts.Add("PID " + pid);
        if (task.Cwd is { } cwd) parts.Add(cwd);
        _meta.Text = string.Join(" · ", parts.Where(s => s.Length > 0));
        _command.Text = task.Command ?? task.Title;
        _stop.Visibility = task.State.IsActive() ? Visibility.Visible : Visibility.Collapsed;
        _restart.Visibility = task.State.IsTerminal() && task.Command is not null ? Visibility.Visible : Visibility.Collapsed;
        ShowState();
    }

    public void Tick(DateTimeOffset now)
    {
        if (_task is not { } task) return;
        var state = TaskBoardModel.StateTitle(task.State);
        var status = TaskExitStatus.StatusText(task, now);
        _status.Text = status == state ? state : state + " · " + status;
    }

    private void ShowState()
    {
        var ended = _task?.State.IsTerminal() == true;
        var hasText = _output.Text.Length > 0;
        var key = OutputPlaceholder.Key(_loaded, hasText, ended);
        _placeholder.Text = key is null ? "" : ViewStrings.T(key);
        _placeholder.Visibility = key is null ? Visibility.Collapsed : Visibility.Visible;
        _copy.IsEnabled = hasText;
        _ended.Text = ended && hasText && _task is { } task
            ? ViewStrings.TF("Tasks_Ended", TaskExitStatus.StatusText(task, DateTimeOffset.Now))
            : "";
    }

    private async Task PollAsync()
    {
        if (_polling) return;
        _polling = true;
        try
        {
            if (await _output.PollAsync())
            {
                var follow = OutputFollow.IsAtEnd(_outputScroll.VerticalOffset, _outputScroll.ScrollableHeight);
                _outputText.Text = _output.Text;
                if (follow)
                {
                    _outputScroll.UpdateLayout();
                    _outputScroll.ChangeView(null, _outputScroll.ScrollableHeight, null, disableAnimation: true);
                }
            }
        }
        catch (Exception) { }
        finally
        {
            _polling = false;
            _loaded = true;
            ShowState();
        }
    }
}
