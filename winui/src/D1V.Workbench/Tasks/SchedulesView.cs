using D1V.Controls;
using D1V.Core.Agents;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Tasks;

/// <summary>Scheduled tasks: what runs when, how the last run went, and the form for a new one (SchedulesView.swift).</summary>
public sealed partial class SchedulesView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly StackPanel _cards = new() { Spacing = 8 };
    private readonly Button _new;
    private string? _refocus;
    /// <summary>The daemon's answer is in (or failed): until then the list says it is loading, not that there are none.</summary>
    private bool _loaded;
    private readonly InfoBar _error;
    private readonly Button _retry;

    public SchedulesView(WorkbenchServices services, IWorkbenchNavigator navigator)
    {
        _services = services;
        _navigator = navigator;
        var p = Ui.Palette;
        _new = Ui.Button(L.T("New Scheduled Task"), (_, _) => Edit(NewSpec()), accent: true, glyph: Glyph.Add);
        _retry = Ui.Button(L.T("Try again"), (_, _) => AsyncHandler.Run(ReloadAsync));
        _error = new InfoBar { Severity = InfoBarSeverity.Error, IsClosable = false, IsOpen = false, ActionButton = _retry };
        // The Tasks section's grid: a toolbar, a divider, then rows from 16 to 16.
        var note = Ui.Text(L.T("Tasks run while the D1V background service is running. Times missed while the computer was asleep run once."),
            D1VTypography.Caption, p.SecondaryText, wrap: true);
        note.VerticalAlignment = VerticalAlignment.Center;
        var toolbar = TaskParts.Toolbar(Ui.Columns("*,Auto", 16, note, _new));
        var column = Ui.Column(8, _error, _cards);
        column.Padding = new Thickness(16, 12, 16, 16);
        Content = Ui.Rows("Auto,Auto,*", toolbar, new Border { Height = 1, Background = p.Divider }, Ui.PageScroller(column));
        Loaded += (_, _) =>
        {
            services.Store.Schedules.Changed += Render;
            Render();
            AsyncHandler.Run(ReloadAsync);
        };
        Unloaded += (_, _) => services.Store.Schedules.Changed -= Render;
    }

    private async Task ReloadAsync()
    {
        try { await _services.Store.Schedules.RefreshAsync(); }
        finally
        {
            _loaded = true;
            Render();
        }
    }

    private void Render()
    {
        var schedules = _services.Store.Schedules;
        _new.IsEnabled = schedules.IsSupported;
        _error.Message = schedules.Error ?? "";
        _error.IsOpen = schedules.Error is not null;
        // Rebuilding the cards takes the focused control away, and XAML then focuses the window's first one.
        var focused = XamlRoot is null ? null : FocusManager.GetFocusedElement(XamlRoot) as FrameworkElement;
        // Kept until a rebuilt card takes it: a second change can arrive before the first cards load.
        if (focused?.Tag is string key) _refocus = key;
        TaskParts.CloseToolTips(this);
        _cards.Children.Clear();
        if (schedules.All.Count == 0)
        {
            var p = Ui.Palette;
            // One action per state: create a task when there are none, try again after a failed load.
            if (!_loaded && schedules.Error is null && schedules.IsSupported)
                _cards.Children.Add(Ui.EmptyState(Glyph.Tasks, L.T("Loading scheduled tasks…"), null, p, spinner: true));
            else if (!schedules.IsSupported)
                _cards.Children.Add(Ui.EmptyState(Glyph.Tasks, L.T("Update the D1V background service to use scheduled tasks."), null, p));
            else if (schedules.Error is not null)
                _cards.Children.Add(Ui.EmptyState(Glyph.Tasks, L.T("Scheduled tasks could not be loaded."), null, p, L.T("Try again"), (_, _) => AsyncHandler.Run(ReloadAsync)));
            else
                // The button above the list is the only one, as on macOS.
                _cards.Children.Add(Ui.EmptyState(Glyph.Tasks, L.T("No scheduled tasks yet."), L.T("Create one to run a prompt on a schedule."), p));
            if (_refocus is not null) { _refocus = null; DispatcherQueue.TryEnqueue(() => _new.Focus(FocusState.Programmatic)); }
            return;
        }
        foreach (var schedule in schedules.All) _cards.Children.Add(Card(schedule));
        if (_refocus is { } wanted)
        {
            if (Find(_cards, wanted) is Control target) target.Loaded += (_, _) => Refocus(wanted);
            else { _refocus = null; DispatcherQueue.TryEnqueue(() => _new.Focus(FocusState.Programmatic)); }
        }
    }

    private void Refocus(string tag)
    {
        if (_refocus != tag || Find(_cards, tag) is not Control { IsLoaded: true } target) return;
        _refocus = null;
        if (target.Focus(FocusState.Programmatic)) return;
        // Run Now is disabled while the task runs: stay on the same card.
        var edit = Find(_cards, "edit:" + tag[(tag.IndexOf(':') + 1)..]) as Control;
        if (edit?.Focus(FocusState.Programmatic) != true) _new.Focus(FocusState.Programmatic);
    }

    /// <summary>
    /// A dialog gives the focus back to the button that opened it, but saving or deleting has rebuilt
    /// the cards by then; this puts it on the new one.
    /// </summary>
    private void FocusAfterDialog(string tag) =>
        DispatcherQueue.TryEnqueue(() => (Find(_cards, tag) as Control ?? _new).Focus(FocusState.Programmatic));

    private Border Card(LocalSchedule schedule)
    {
        var p = Ui.Palette;
        var spec = schedule.Spec;
        var schedules = _services.Store.Schedules;
        var title = Ui.Row(8, Ui.Text(spec.Name, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold, maxLines: 1));
        if (schedule.LastRun is { } last)
        {
            var status = new HyperlinkButton { Content = ScheduleText.Run(last), Padding = new Thickness(6, 0, 6, 0), IsEnabled = last.SessionId is not null };
            status.Click += (_, _) => { if (last.SessionId is { } id) _navigator.ShowSession(id); };
            title.Children.Add(status);
        }
        var folder = spec.Cwd.TrimEnd('/', '\\');
        var name = folder[(folder.LastIndexOfAny(['/', '\\']) + 1)..];
        var text = Ui.Column(4, title, Ui.Text(string.Join(" · ", ScheduleText.Rule(spec.Rule), ScheduleText.Preset(spec.Preset), name),
            D1VTypography.Caption, p.SecondaryText, maxLines: 1));
        if (schedule.NextRunAt is { } next && spec.Enabled)
            text.Children.Add(Ui.Text(L.T("Next run: {0}", ScheduleText.Time(next)), D1VTypography.Caption, p.SecondaryText));
        text.Opacity = spec.Enabled ? 1 : 0.55;

        var run = Ui.IconButton("\uE768", L.T("Run Now"), p, (_, _) => AsyncHandler.Run(() => schedules.RunAsync(schedule.Id)));
        run.IsEnabled = !schedule.IsRunning;
        var edit = Ui.IconButton(Glyph.Edit, L.T("Edit"), p, (_, _) => Edit(spec));
        var delete = Ui.IconButton("\uE74D", L.T("Delete"), p, (_, _) => AsyncHandler.Run(() => DeleteAsync(schedule)));
        var enabled = new ToggleSwitch { IsOn = spec.Enabled, OnContent = null, OffContent = null, MinWidth = 0 };
        AutomationProperties.SetName(enabled, L.T("Enabled") + ": " + spec.Name);
        enabled.Toggled += (_, _) => AsyncHandler.Run(() => schedules.SaveAsync(spec with { Enabled = enabled.IsOn }));

        run.Tag = "run:" + schedule.Id;
        edit.Tag = "edit:" + schedule.Id;
        delete.Tag = "delete:" + schedule.Id;
        enabled.Tag = "enabled:" + schedule.Id;

        return new Border
        {
            Child = Ui.Columns("*,Auto,Auto", 12, text, Ui.Row(2, run, edit, delete), enabled),
            Padding = new Thickness(16, 12, 8, 12),
            Background = p.Surface,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        };
    }

    private static FrameworkElement? Find(DependencyObject root, string tag)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is FrameworkElement element && element.Tag as string == tag) return element;
            if (Find(child, tag) is { } found) return found;
        }
        return null;
    }

    private async Task DeleteAsync(LocalSchedule schedule)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme,
            Title = L.T("Delete this scheduled task?"),
            Content = new TextBlock { Text = L.T("\"{0}\" will not run again. Its past sessions are kept.", schedule.Spec.Name), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = L.T("Delete"),
            CloseButtonText = L.T("Cancel"),
            DefaultButton = ContentDialogButton.Close,
        };
        if (await UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary) await _services.Store.Schedules.DeleteAsync(schedule.Id);
        FocusAfterDialog("delete:" + schedule.Id);
    }

    /// <summary>Folder and model of the latest session that has one.</summary>
    private LocalScheduleSpec NewSpec()
    {
        var latest = _services.Store.Sessions.Where(s => s.Model.Length > 0 && s.State != LocalSessionState.Archived && Directory.Exists(s.Cwd))
            .OrderByDescending(s => s.UpdatedAt).FirstOrDefault();
        return new LocalScheduleSpec
        {
            Cwd = latest?.Cwd ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Engine = latest?.Engine ?? LocalEngine.Native, Provider = latest?.Provider, Model = latest?.Model,
        };
    }

    private void Edit(LocalScheduleSpec spec) => AsyncHandler.Run(async () =>
    {
        if (XamlRoot is null) return;
        var form = new ScheduleDialog(_services, _navigator, spec) { XamlRoot = XamlRoot, RequestedTheme = ActualTheme };
        await UI.ShowDialogAsync(form);
        FocusAfterDialog("edit:" + (spec.Id ?? ""));
    });
}

/// <summary>The form of a scheduled task. Its permissions are fixed when it is saved; nothing is asked while it runs.</summary>
internal sealed class ScheduleDialog : ContentDialog
{
    private readonly ScheduleDraft _draft;

    public ScheduleDialog(WorkbenchServices services, IWorkbenchNavigator navigator, LocalScheduleSpec spec)
    {
        _draft = new ScheduleDraft(spec, DateTimeOffset.Now);
        Title = _draft.IsNew ? L.T("New Scheduled Task") : L.T("Edit Scheduled Task");
        PrimaryButtonText = L.T("Save");
        CloseButtonText = L.T("Cancel");
        DefaultButton = ContentDialogButton.Primary;

        // Why Save is off (or failed) is said right above the buttons, in a line that is always there.
        var p = Ui.Palette;
        _hint = new TextBlock { TextWrapping = TextWrapping.Wrap, FontSize = D1VTypography.Caption, Foreground = p.SecondaryText, VerticalAlignment = VerticalAlignment.Center };
        var name = new TextBox { Header = L.T("Name"), Text = _draft.Name };
        name.TextChanged += (_, _) => { _draft.Name = name.Text; Validate(); };
        var prompt = new TextBox { Header = L.T("What to do"), Text = _draft.Prompt, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 72, MaxHeight = 160 };
        prompt.TextChanged += (_, _) => { _draft.Prompt = prompt.Text; Validate(); };

        var time = TimeField(_draft.TimeOfDay, value => _draft.TimeOfDay = value);

        var days = new FlowPanel { Gap = 4, LineGap = 4 };
        var everyDay = new ToggleButton { Content = L.T("Every day"), IsChecked = _draft.Weekdays.Count == 0, MinWidth = 0, Padding = new Thickness(8, 4, 8, 4) };
        var dayToggles = new List<ToggleButton>();
        days.Children.Add(everyDay);
        for (var i = 1; i <= 7; i++)
        {
            var day = i;
            var toggle = new ToggleButton { Content = ScheduleText.Weekday(day), IsChecked = _draft.Weekdays.Contains(day), MinWidth = 0, Padding = new Thickness(8, 4, 8, 4) };
            toggle.Click += (_, _) =>
            {
                if (toggle.IsChecked == true) _draft.Weekdays.Add(day); else _draft.Weekdays.Remove(day);
                everyDay.IsChecked = _draft.Weekdays.Count == 0;
            };
            dayToggles.Add(toggle);
            days.Children.Add(toggle);
        }
        // "Every day" is what no chosen day means, so it is shown as the choice it is.
        everyDay.Click += (_, _) =>
        {
            _draft.Weekdays.Clear();
            foreach (var toggle in dayToggles) toggle.IsChecked = false;
            everyDay.IsChecked = true;
        };
        var daily = Ui.Column(12, time, Ui.Column(4, FieldLabel(L.T("Days")), days));

        var minutes = new NumberBox
        {
            Header = L.T("Every (minutes)"), Value = _draft.Minutes, Minimum = ScheduleDraft.MinMinutes, Maximum = ScheduleDraft.MaxMinutes,
            SmallChange = 5, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
        };
        minutes.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) _draft.Minutes = (int)e.NewValue; };

        var date = new CalendarDatePicker { Header = L.T("Date"), Date = _draft.Date, MinDate = DateTimeOffset.Now.Date };
        var atTime = _draft.Date.TimeOfDay;
        void SetDate()
        {
            var day = (date.Date ?? _draft.Date).ToLocalTime().Date + atTime;
            _draft.Date = new DateTimeOffset(day, TimeZoneInfo.Local.GetUtcOffset(day));
        }
        var at = TimeField(atTime, value => { atTime = value; SetDate(); });
        date.DateChanged += (_, _) => SetDate();
        var once = Ui.Column(8, date, at);

        var kind = new ComboBox
        {
            Header = L.T("Repeat"), ItemsSource = new[] { L.T("Every day or week"), L.T("At an interval"), L.T("Once") },
            SelectedIndex = (int)_draft.Kind, HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        void ShowKind()
        {
            daily.Visibility = _draft.Kind == ScheduleKind.Daily ? Visibility.Visible : Visibility.Collapsed;
            minutes.Visibility = _draft.Kind == ScheduleKind.Every ? Visibility.Visible : Visibility.Collapsed;
            once.Visibility = _draft.Kind == ScheduleKind.Once ? Visibility.Visible : Visibility.Collapsed;
        }
        kind.SelectionChanged += (_, _) => { _draft.Kind = (ScheduleKind)kind.SelectedIndex; ShowKind(); };
        ShowKind();

        var folderText = new TextBlock { Text = _draft.Cwd, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        ToolTipService.SetToolTip(folderText, _draft.Cwd);
        var choose = Ui.Button(L.T("Choose…"), (_, _) => AsyncHandler.Run(async () =>
        {
            if (await services.Picker.PickFolderAsync(navigator.WindowHandle) is not { } folder) return;
            _draft.Cwd = folder;
            folderText.Text = folder;
            ToolTipService.SetToolTip(folderText, folder);
            Validate();
        }));

        // The model is picked the way the composer picks one (ModelBrowser, from the folder's catalogue). The
        // schedule keeps its saved model; "Use Default" (there only while a model is chosen) clears it so the run
        // uses the account's default.
        var modelText = new TextBlock { Text = _draft.Model?.Title ?? L.T("Default model"), TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        // The chevron says it opens a list, and the text starts where the other fields' text does.
        var modelButton = new DropDownButton { Content = modelText, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left };
        AutomationProperties.SetName(modelButton, L.T("Model"));
        Button? defaultModel = null;
        void PickModel(LocalModelInfo picked, LocalModelProvider provider)
        {
            if (!provider.Available) return;
            _draft.Model = new ScheduleModelChoice(spec.Engine, provider.Id, picked.Id);
            modelText.Text = _draft.Model.Title;
            defaultModel!.Visibility = Visibility.Visible;
        }
        modelButton.Click += (_, _) => ModelBrowser.Create(services.Store.ModelCatalog(_draft.Cwd), _draft.Model?.Provider, _draft.Model?.Model,
            PickModel, agents: AgentUsageCenter.For(services.Store), load: () => services.Store.LoadCatalogAsync(_draft.Cwd)).ShowAt(modelButton);
        defaultModel = Ui.Button(L.T("Use Default"), (_, _) =>
        {
            _draft.Model = null;
            modelText.Text = L.T("Default model");
            defaultModel!.Visibility = Visibility.Collapsed;
            modelButton.Focus(FocusState.Programmatic);
        });
        defaultModel.Visibility = _draft.Model is null ? Visibility.Collapsed : Visibility.Visible;
        var model = Ui.Column(4, FieldLabel(L.T("Model")), Ui.Columns("*,Auto", 8, modelButton, defaultModel));

        var presets = new[] { LocalPermissionPreset.ReadOnly, LocalPermissionPreset.AcceptEdits, LocalPermissionPreset.FullAccess };
        var preset = new ComboBox
        {
            Header = L.T("Permissions"), ItemsSource = presets.Select(ScheduleText.Preset).ToList(), HorizontalAlignment = HorizontalAlignment.Stretch,
            SelectedIndex = Array.IndexOf(presets, _draft.Preset),
        };
        var warning = new TextBlock { Text = L.T("It will change files and run commands on this PC without anyone watching."), TextWrapping = TextWrapping.Wrap, Foreground = Ui.Palette.Waiting };
        void ShowWarning() => warning.Visibility = _draft.Preset == LocalPermissionPreset.FullAccess ? Visibility.Visible : Visibility.Collapsed;
        preset.SelectionChanged += (_, _) => { if (preset.SelectedIndex >= 0) _draft.Preset = presets[preset.SelectedIndex]; ShowWarning(); };
        ShowWarning();

        var form = Ui.Column(12, name, prompt, kind, daily, minutes, once,
            Ui.Column(4, FieldLabel(L.T("Folder")), Ui.Columns("*,Auto", 8, folderText, choose)),
            model, preset,
            new TextBlock { Text = L.T("Chosen now and never asked while it runs: anything beyond it is refused."), TextWrapping = TextWrapping.Wrap, Foreground = p.SecondaryText, FontSize = D1VTypography.SectionLabel },
            warning);
        form.MinWidth = 420;
        // Room for the scroll bar, which otherwise lies over the right edge of the fields.
        form.Margin = new Thickness(0, 0, 16, 0);
        var scroll = new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        // In a short window the form is cut off; say so, in space that is reserved either way.
        var more = Ui.Row(4, Ui.Icon(Glyph.ChevronDown, D1VTypography.Chevron, p.SecondaryText), Ui.Text(L.T("Scroll for more"), D1VTypography.SectionLabel, p.SecondaryText));
        more.VerticalAlignment = VerticalAlignment.Center;
        more.Opacity = 0;
        AutomationProperties.SetAccessibilityView(more, AccessibilityView.Raw);
        var bottom = Ui.Columns("*,Auto", 12, _hint, more);
        bottom.MinHeight = 36;
        bottom.Margin = new Thickness(0, 0, 16, 0);
        var edge = new Border { Child = bottom, BorderThickness = new Thickness(0, 1, 0, 0), BorderBrush = p.Transparent };
        void ShowMore()
        {
            var below = scroll.ScrollableHeight - scroll.VerticalOffset > 4;
            more.Opacity = below ? 1 : 0;
            edge.BorderBrush = below ? p.Divider : p.Transparent;
        }
        scroll.ViewChanged += (_, _) => ShowMore();
        scroll.SizeChanged += (_, _) => ShowMore();
        form.SizeChanged += (_, _) => DispatcherQueue.TryEnqueue(ShowMore);
        Content = Ui.Rows("*,Auto", scroll, edge);
        Validate();

        PrimaryButtonClick += (_, args) =>
        {
            // Stays open until the daemon took it.
            args.Cancel = true;
            IsPrimaryButtonEnabled = false;
            AsyncHandler.Run(async () =>
            {
                if (await services.Store.Schedules.SaveAsync(_draft.Spec())) { Hide(); return; }
                Validate();
                if (services.Store.Schedules.Error is { } failure)
                {
                    _hint.Text = failure;
                    _hint.Foreground = p.Failure;
                }
            });
        };
    }

    private readonly TextBlock _hint;

    /// <summary>A time as a drop-down button showing the chosen clock time, opening the system time picker.</summary>
    private static StackPanel TimeField(TimeSpan initial, Action<TimeSpan> changed)
    {
        var chinese = L.IsChinese;
        var text = new TextBlock { Text = ScheduleClock.Text(initial, chinese), MinWidth = 72 };
        var flyout = new TimePickerFlyout { ClockIdentifier = ScheduleClock.Identifier(chinese), Time = initial };
        var button = new DropDownButton { Content = Ui.Row(8, new FontIcon { Glyph = Glyph.Clock, FontFamily = D1VTypography.Icons, FontSize = 14 }, text), Flyout = flyout };
        AutomationProperties.SetName(button, L.T("Time") + ": " + text.Text);
        flyout.TimePicked += (_, e) =>
        {
            text.Text = ScheduleClock.Text(e.NewTime, chinese);
            AutomationProperties.SetName(button, L.T("Time") + ": " + text.Text);
            changed(e.NewTime);
        };
        return Ui.Column(4, FieldLabel(L.T("Time")), button);
    }

    /// <summary>A label of a field that is not a control with a header of its own.</summary>
    private static TextBlock FieldLabel(string text) => new() { Text = text, Margin = new Thickness(0, 0, 0, 4) };

    /// <summary>What is missing before the task can be saved; null when Save is on.</summary>
    private string? SaveProblem() =>
        _draft.Name.Trim().Length == 0 ? L.T("Enter a name to save.")
        : _draft.Prompt.Trim().Length == 0 ? L.T("Describe what to do to save.")
        : _draft.Cwd.Length == 0 ? L.T("Choose a folder to save.")
        : null;

    private void Validate()
    {
        var problem = SaveProblem();
        IsPrimaryButtonEnabled = problem is null && _draft.CanSave;
        _hint.Text = problem ?? "";
        _hint.Foreground = Ui.Palette.SecondaryText;
    }
}
