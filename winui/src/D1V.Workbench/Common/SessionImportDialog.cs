using D1V.Controls;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace D1V.Workbench.Common;

/// <summary>Importing conversations from other coding agents on this computer (SessionImport.swift).</summary>
public sealed class SessionImportDialog : ContentDialog
{
    private readonly SessionImportModel _model;
    private readonly Button _importAll = new();
    private readonly Button _selectNew;
    private readonly Button _clear;
    private readonly StackPanel _chips = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    private readonly ProgressRing _loading = new() { Width = 18, Height = 18, IsActive = false };
    private readonly TextBlock _empty = new() { TextWrapping = TextWrapping.Wrap, Opacity = 0.7 };
    private readonly ListView _list = new() { SelectionMode = ListViewSelectionMode.None, Height = 300 };
    private readonly TextBlock _status = new() { TextWrapping = TextWrapping.Wrap };
    private readonly ProgressBar _progress = new() { Visibility = Visibility.Collapsed };

    private SessionImportDialog(WorkbenchServices services)
    {
        _model = new SessionImportModel(services.Store);
        Title = L.T("Import Sessions");
        PrimaryButtonText = L.T("Import");
        CloseButtonText = L.T("Cancel");
        DefaultButton = ContentDialogButton.Primary;
        Resources["ContentDialogMaxWidth"] = 720d;

        _importAll.Click += (_, _) => AsyncHandler.Run(_model.RunAllAsync);
        ToolTipService.SetToolTip(_importAll, L.T("Import every new conversation from every agent found on this PC"));
        _selectNew = Ui.Button(L.T("Select New"), (_, _) => _model.SelectNew());
        ToolTipService.SetToolTip(_selectNew, L.T("Conversations not imported yet, and those with new messages"));
        _clear = Ui.Button(L.T("Clear"), (_, _) => _model.Clear());
        var search = new TextBox { PlaceholderText = L.T("Search titles and folders") };
        AutomationProperties.SetName(search, L.T("Search titles and folders"));
        search.TextChanged += (_, _) => _model.Query = search.Text;

        var note = new TextBlock
        {
            Text = L.T("The last 20 messages of each conversation, what you and the assistant wrote, become a D1V session you can continue. Importing again adds only what is new."),
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.7,
        };
        Content = new StackPanel
        {
            Spacing = 10,
            MinWidth = 560,
            Children =
            {
                Ui.Columns("*,Auto", 8, new ScrollViewer { Content = _chips, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled }, _importAll),
                note,
                Ui.Columns("*,Auto,Auto", 8, search, _selectNew, _clear),
                _loading, _empty, _list, _progress, _status,
            },
        };

        PrimaryButtonClick += (_, args) =>
        {
            args.Cancel = true;
            AsyncHandler.Run(_model.RunAsync);
        };
        Closing += (_, args) => { if (_model.IsBusy) args.Cancel = true; };
        _model.Changed += Render;
        Opened += (_, _) => AsyncHandler.Run(_model.LoadAsync);
        Render();
    }

    /// <summary>Shows the dialog; "Open" shows the first imported session.</summary>
    public static async Task ShowAsync(WorkbenchServices services, Action<string> open, XamlRoot? root, ElementTheme theme)
    {
        if (root is null) return;
        var dialog = new SessionImportDialog(services) { XamlRoot = root, RequestedTheme = theme };
        if (await UI.ShowDialogAsync(dialog) == ContentDialogResult.Secondary && dialog._model.Summary?.FirstSession is { } first) open(first);
    }

    private void Render()
    {
        var busy = _model.IsBusy;
        var loading = _model.Phase == SessionImportPhase.Loading;
        _loading.IsActive = loading;
        _loading.Visibility = loading ? Visibility.Visible : Visibility.Collapsed;

        var all = _model.EverythingNewCount;
        _importAll.Content = all > 0 ? L.T("Import All ({0})", all) : L.T("Import All");
        _importAll.IsEnabled = all > 0 && !busy && !loading;

        _chips.Children.Clear();
        foreach (var source in _model.Detected)
        {
            var chip = new ToggleButton { Content = $"{source.Name()}  {_model.Candidates(source).Count}", IsChecked = source == _model.Source, IsEnabled = !busy };
            chip.Click += (_, _) => { _model.SwitchSource(source); Render(); };
            _chips.Children.Add(chip);
        }

        var shown = _model.Shown;
        var failure = _model.Failure(_model.Source);
        _empty.Text = loading ? L.T("Looking for conversations on this PC…")
            : failure is not null ? L.T("Could not list conversations: {0}", failure)
            : shown.Count == 0 ? (_model.Query.Trim().Length > 0 ? L.T("No Matches") : L.T("{0} has no conversations on this PC.", _model.Source.Name()))
            : _model.Updates > 0 && _model.Query.Length == 0 ? _model.Updates == 1 ? L.T("1 imported conversation has new messages.") : L.T("{0} imported conversations have new messages.", _model.Updates) : "";
        _empty.Visibility = _empty.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;

        _list.Items.Clear();
        foreach (var candidate in shown) _list.Items.Add(Row(candidate, busy));
        _list.Visibility = shown.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        _selectNew.IsEnabled = !busy && shown.Any(c => c.WantsImport);
        _clear.IsEnabled = !busy && _model.Selected.Count > 0;

        _progress.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        _progress.Maximum = Math.Max(_model.Total, 1);
        _progress.Value = _model.Done;
        var finished = _model.Phase == SessionImportPhase.Finished;
        _status.Text = busy ? L.T("Importing {0} of {1}…", _model.Done, _model.Total)
            : finished ? _model.Summary!.Text + (_model.Summary.LastError is { } error ? "\n" + error : "")
            : _model.Selected.Count > 0 ? L.T("{0} selected", _model.Selected.Count) : "";

        IsPrimaryButtonEnabled = !busy && _model.Selected.Count > 0;
        CloseButtonText = finished ? L.T("Done") : L.T("Cancel");
        SecondaryButtonText = finished && _model.Summary?.FirstSession is not null ? L.T("Open") : "";
    }

    private CheckBox Row(LocalImportCandidate candidate, bool busy)
    {
        var badge = candidate.HasNew ? L.T("{0} new", candidate.NewMessages) : candidate.IsImported ? L.T("Imported") : "";
        var detail = string.Join(" · ", new[] { candidate.Cwd, ScheduleText.Time(candidate.UpdatedAt), badge }.Where(s => s.Length > 0));
        var box = new CheckBox
        {
            IsChecked = _model.Selected.Contains(candidate.SourceId),
            IsEnabled = !busy,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Content = new StackPanel
            {
                Children =
                {
                    new TextBlock { Text = candidate.Title, TextTrimming = TextTrimming.CharacterEllipsis },
                    new TextBlock { Text = detail, TextTrimming = TextTrimming.CharacterEllipsis, Opacity = 0.65, FontSize = 12 },
                },
            },
        };
        AutomationProperties.SetName(box, candidate.Title + ", " + detail);
        box.Click += (_, _) => _model.Toggle(candidate.SourceId);
        return box;
    }
}
