using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Tasks;

/// <summary>Scheduled tasks: what runs when, how the last run went, and the form for a new one (SchedulesView.swift).</summary>
public sealed partial class SchedulesView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly StackPanel _cards = new() { Spacing = 8 };
    private readonly Button _new;
    private readonly TextBlock _error = new() { TextWrapping = TextWrapping.Wrap };

    public SchedulesView(WorkbenchServices services, IWorkbenchNavigator navigator)
    {
        _services = services;
        _navigator = navigator;
        var p = Ui.Palette;
        _new = Ui.Button(L.T("New Scheduled Task"), (_, _) => Edit(NewSpec()), accent: true, glyph: Glyph.Add);
        _error.Foreground = p.Failure;
        var header = Ui.Columns("*,Auto", 16,
            Ui.Text(L.T("Tasks run while the D1V background service is running. Times missed while the computer was asleep run once."),
                D1VTypography.Caption, p.SecondaryText, wrap: true), _new);
        var column = Ui.Column(12, header, _error, _cards);
        column.MaxWidth = 760;
        column.Padding = new Thickness(16);
        Content = Ui.PageScroller(column);
        Loaded += (_, _) =>
        {
            services.Store.Schedules.Changed += Render;
            Render();
            AsyncHandler.Run(services.Store.Schedules.RefreshAsync);
        };
        Unloaded += (_, _) => services.Store.Schedules.Changed -= Render;
    }

    private void Render()
    {
        var schedules = _services.Store.Schedules;
        _new.IsEnabled = schedules.IsSupported;
        _error.Text = schedules.Error ?? "";
        _error.Visibility = schedules.Error is null ? Visibility.Collapsed : Visibility.Visible;
        _cards.Children.Clear();
        if (schedules.All.Count == 0)
        {
            _cards.Children.Add(Ui.EmptyState(Glyph.Tasks,
                schedules.IsSupported ? L.T("No scheduled tasks yet.") : L.T("Update the D1V background service to use scheduled tasks."), null, Ui.Palette));
            return;
        }
        foreach (var schedule in schedules.All) _cards.Children.Add(Card(schedule));
    }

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

        return new Border
        {
            Child = Ui.Columns("*,Auto,Auto", 12, text, Ui.Row(2, run, edit, delete), enabled),
            Padding = new Thickness(16, 12, 8, 12),
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(12),
        };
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

        var name = new TextBox { Header = L.T("Name"), Text = _draft.Name };
        name.TextChanged += (_, _) => { _draft.Name = name.Text; Validate(); };
        var prompt = new TextBox { Header = L.T("What to do"), Text = _draft.Prompt, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 80, MaxHeight = 180 };
        prompt.TextChanged += (_, _) => { _draft.Prompt = prompt.Text; Validate(); };

        var time = new TimePicker { Header = L.T("Time"), ClockIdentifier = "24HourClock", SelectedTime = _draft.TimeOfDay };
        time.SelectedTimeChanged += (_, _) => { if (time.SelectedTime is { } value) _draft.TimeOfDay = value; };
        var days = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        for (var i = 1; i <= 7; i++)
        {
            var day = i;
            var toggle = new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton { Content = ScheduleText.Weekday(day), IsChecked = _draft.Weekdays.Contains(day), MinWidth = 0, Padding = new Thickness(8, 4, 8, 4) };
            toggle.Click += (_, _) => { if (toggle.IsChecked == true) _draft.Weekdays.Add(day); else _draft.Weekdays.Remove(day); };
            days.Children.Add(toggle);
        }
        var daily = Ui.Column(8, time, new TextBlock { Text = L.T("Days (none means every day)") }, days);

        var minutes = new NumberBox
        {
            Header = L.T("Every (minutes)"), Value = _draft.Minutes, Minimum = ScheduleDraft.MinMinutes, Maximum = ScheduleDraft.MaxMinutes,
            SmallChange = 5, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
        };
        minutes.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) _draft.Minutes = (int)e.NewValue; };

        var date = new CalendarDatePicker { Header = L.T("Date"), Date = _draft.Date, MinDate = DateTimeOffset.Now.Date };
        var at = new TimePicker { Header = L.T("Time"), ClockIdentifier = "24HourClock", SelectedTime = _draft.Date.TimeOfDay };
        void SetDate()
        {
            var day = (date.Date ?? _draft.Date).ToLocalTime().Date + (at.SelectedTime ?? _draft.Date.TimeOfDay);
            _draft.Date = new DateTimeOffset(day, TimeZoneInfo.Local.GetUtcOffset(day));
        }
        date.DateChanged += (_, _) => SetDate();
        at.SelectedTimeChanged += (_, _) => SetDate();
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
        var choose = Ui.Button(L.T("Choose…"), (_, _) => AsyncHandler.Run(async () =>
        {
            if (await services.Picker.PickFolderAsync(navigator.WindowHandle) is not { } folder) return;
            _draft.Cwd = folder;
            folderText.Text = folder;
            Validate();
        }));

        var choices = ScheduleModelChoice.Choices(spec, services.Store.Sessions);
        var model = new ComboBox
        {
            Header = L.T("Model"), PlaceholderText = L.T("Default"), ItemsSource = choices.Select(c => c.Title).ToList(), HorizontalAlignment = HorizontalAlignment.Stretch,
            SelectedIndex = _draft.Model is { } current ? choices.ToList().IndexOf(current) : -1,
        };
        model.SelectionChanged += (_, _) => { if (model.SelectedIndex >= 0) _draft.Model = choices[model.SelectedIndex]; };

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

        var error = new TextBlock { TextWrapping = TextWrapping.Wrap, Foreground = Ui.Palette.Failure, Visibility = Visibility.Collapsed };
        var form = Ui.Column(12, name, prompt, kind, daily, minutes, once,
            Ui.Column(4, new TextBlock { Text = L.T("Folder") }, Ui.Columns("*,Auto", 8, folderText, choose)),
            model, preset,
            new TextBlock { Text = L.T("Chosen now and never asked while it runs: anything beyond it is refused."), TextWrapping = TextWrapping.Wrap, Opacity = 0.65, FontSize = 12 },
            warning, error);
        form.MinWidth = 420;
        // Room for the scroll bar, which otherwise lies over the right edge of the fields.
        form.Margin = new Thickness(0, 0, 16, 0);
        Content = new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Validate();

        PrimaryButtonClick += (_, args) =>
        {
            // Stays open until the daemon took it.
            args.Cancel = true;
            IsPrimaryButtonEnabled = false;
            AsyncHandler.Run(async () =>
            {
                if (await services.Store.Schedules.SaveAsync(_draft.Spec())) { Hide(); return; }
                error.Text = services.Store.Schedules.Error ?? "";
                error.Visibility = Visibility.Visible;
                Validate();
            });
        };
    }

    private void Validate() => IsPrimaryButtonEnabled = _draft.CanSave;
}
