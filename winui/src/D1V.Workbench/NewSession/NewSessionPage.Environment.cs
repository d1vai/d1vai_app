using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Environments;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using D1V.Workbench.Composer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Windows.System;

namespace D1V.Workbench.NewSession;

/// <summary>
/// The environment option of the page (NewSessionOptionsBar.swift and EnvironmentSheets.swift): its
/// menu, the project picker, the create and merge dialogs, and the notes under the composer. The
/// rules are <see cref="SessionEnvironmentModel"/>'s. Variable values are never shown.
/// </summary>
public sealed partial class NewSessionPage
{
    private readonly StackPanel _notes = new() { Spacing = 0 };
    private string _notesKey = "";
    private bool _dialogOpen;
    private bool _askedProjects;

    /// <summary>The environment without the "Env:" in front, for text that already says what it is.</summary>
    private string PlainEnvironmentTitle() => EnvironmentTitle(prefixed: false);

    private string EnvironmentTitle(bool prefixed = true)
    {
        if (_model.Folder is null || _model.AwaitsFolderConfirmation) return EnvironmentStrings.Environment;
        var environment = _model.Environment;
        if (environment.IsSupported && _model.Env is null && _model.IsLoading) return ViewStrings.T("Common_Loading");
        // A bound folder is named after its project: the list is read once for that.
        if (!_askedProjects && environment.CloudAvailable && _model.Env?.ProjectId is { Length: > 0 })
        {
            _askedProjects = true;
            _ = environment.Projects.LoadAsync();
        }
        // A project's name alone reads like the folder's next to it: say what it is.
        var named = environment.Choice?.Kind == SessionEnvironmentKind.Existing
            || (environment.ProgressText is null && environment.IsSupported && _model.Env?.ProjectId is { Length: > 0 } id
                && environment.Choice?.Kind is null or SessionEnvironmentKind.Folder && environment.Projects.Find(id) is not null);
        return named && prefixed ? ViewStrings.TF("NewSession_EnvChip", environment.Title) : environment.Title;
    }

    private MenuFlyout EnvironmentMenu()
    {
        var menu = new MenuFlyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
        var environment = _model.Environment;
        if (!environment.IsSupported)
        {
            menu.Items.Add(new MenuFlyoutItem { Text = EnvironmentStrings.Unsupported, IsEnabled = false });
            return menu;
        }
        var kind = _model.EnvironmentChoice;
        if (environment.ShowsFolderOption)
            Item(EnvironmentStrings.FolderEnv, kind == SessionEnvironmentKind.Folder, true, () => environment.Choose(SessionEnvironmentChoice.Folder));
        Item(EnvironmentStrings.CreateNewMenu, kind == SessionEnvironmentKind.CreateNew, environment.CanCreateOrChoose, () =>
        {
            if (environment.Choose(SessionEnvironmentChoice.CreateNew)) AsyncHandler.Run(() => ShowCreateAsync(startAfter: false));
        });
        // After the menu has closed: a flyout opened from inside it would close with it.
        Item(EnvironmentStrings.ChooseMenu, kind == SessionEnvironmentKind.Existing, environment.CanCreateOrChoose,
            () => DispatcherQueue.TryEnqueue(ShowProjects));
        // A disabled item shows no tooltip: the reason is a line of its own.
        if (OnlineGates.Message(_model.NewEnvironmentGate) is { } reason)
            menu.Items.Add(new MenuFlyoutItem { Text = reason, IsEnabled = false });
        if (environment.ShowsNoneOption)
            Item(EnvironmentStrings.NoEnvironment, kind == SessionEnvironmentKind.None, true,
                () => environment.Choose(SessionEnvironmentChoice.WithoutEnvironment));
        if (environment.EnvFilePath is { } file)
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            menu.Items.Add(Ui.MenuItem(EnvironmentStrings.ShowEnvFile, Glyph.FolderOpen, () => AsyncHandler.Run(() => RevealAsync(file))));
        }
        return menu;

        void Item(string title, bool on, bool enabled, Action pick)
        {
            var item = new ToggleMenuFlyoutItem { Text = title, IsChecked = on, IsEnabled = enabled };
            item.Click += (_, _) =>
            {
                pick();
                // The click flipped the check mark: build the menu again from the choice.
                _key = "";
                _refresh.Request();
            };
            menu.Items.Add(item);
        }
    }

    private static async Task RevealAsync(string file)
    {
        var folder = await Windows.Storage.StorageFolder.GetFolderFromPathAsync(Path.GetDirectoryName(file)!);
        var options = new FolderLauncherOptions();
        if (await folder.TryGetItemAsync(Path.GetFileName(file)) is { } item) options.ItemsToSelect.Add(item);
        await Launcher.LaunchFolderAsync(folder, options);
    }

    // MARK: Choose an existing project

    private void ShowProjects()
    {
        var environment = _model.Environment;
        var projects = environment.Projects;
        var p = Ui.PaletteOf(this);
        var search = new TextBox { PlaceholderText = EnvironmentStrings.SearchProjects };
        AutomationProperties.SetName(search, EnvironmentStrings.SearchProjects);
        var list = new ListView { SelectionMode = ListViewSelectionMode.Single, IsItemClickEnabled = true, MaxHeight = 280 };
        AutomationProperties.SetName(list, EnvironmentStrings.ChooseMenu);
        var empty = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        empty.Margin = new Thickness(8, 16, 8, 16);
        var retry = new HyperlinkButton { Content = EnvironmentStrings.Retry, HorizontalAlignment = HorizontalAlignment.Center };
        var content = Ui.Column(8, search, list, empty, retry);
        content.Width = Math.Max(240, Math.Min(340, XamlRoot.Size.Width - 48));
        var flyout = new Flyout { Content = content, Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
        var results = (IReadOnlyList<EnvironmentProject>)[];

        void Fill()
        {
            results = projects.Search(search.Text);
            list.Items.Clear();
            foreach (var project in results)
            {
                var selected = project.Id == environment.SelectedProjectId;
                var name = Ui.Text(project.Name, D1VTypography.Body, p.Text);
                name.TextTrimming = TextTrimming.CharacterEllipsis;
                var lines = Ui.Column(0, name);
                if (project.Summary.Length > 0)
                {
                    var summary = Ui.Text(project.Summary, D1VTypography.Caption, p.SecondaryText);
                    summary.TextTrimming = TextTrimming.CharacterEllipsis;
                    lines.Children.Add(summary);
                }
                var row = new Grid { ColumnSpacing = 8, MinHeight = 44 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                lines.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(lines);
                if (selected)
                {
                    var check = new FontIcon { FontFamily = D1VTypography.Icons, FontSize = 12, Glyph = "\uE73E" };
                    Grid.SetColumn(check, 1);
                    row.Children.Add(check);
                }
                var item = new ListViewItem { Content = row };
                AutomationProperties.SetName(item, selected ? project.Name + ", " + EnvironmentStrings.Selected : project.Name);
                list.Items.Add(item);
            }
            var chosen = results.ToList().FindIndex(x => x.Id == environment.SelectedProjectId);
            list.SelectedIndex = results.Count == 0 ? -1 : Math.Max(0, chosen);
            empty.Text = results.Count == 0 ? projects.EmptyMessage(search.Text) : "";
            empty.Visibility = results.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            list.Visibility = results.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            retry.Visibility = projects.Error is null ? Visibility.Collapsed : Visibility.Visible;
        }

        void Pick(int index)
        {
            if (index < 0 || index >= results.Count) return;
            var project = results[index];
            flyout.Hide();
            AsyncHandler.Run(() => PickProjectAsync(project));
        }

        System.ComponentModel.PropertyChangedEventHandler changed = (_, _) => Fill();
        search.TextChanged += (_, _) => Fill();
        search.KeyDown += (_, e) =>
        {
            if (e.Key is VirtualKey.Down or VirtualKey.Up && results.Count > 0)
            {
                list.SelectedIndex = Math.Clamp(list.SelectedIndex + (e.Key == VirtualKey.Down ? 1 : -1), 0, results.Count - 1);
                list.ScrollIntoView(list.SelectedItem);
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Enter)
            {
                Pick(list.SelectedIndex);
                e.Handled = true;
            }
        };
        list.ItemClick += (_, e) => Pick(list.Items.ToList().FindIndex(x => ReferenceEquals(x, e.ClickedItem) || ReferenceEquals(((ListViewItem)x).Content, e.ClickedItem)));
        retry.Click += (_, _) => AsyncHandler.Run(() => projects.LoadAsync(force: true));
        flyout.Opened += (_, _) => search.Focus(FocusState.Programmatic);
        flyout.Closed += (_, _) => projects.PropertyChanged -= changed;
        projects.PropertyChanged += changed;
        AsyncHandler.Run(() => projects.LoadAsync());
        Fill();
        flyout.ShowAt(_environment);
    }

    private async Task PickProjectAsync(EnvironmentProject project) => await _model.ContinueAsync(await _model.Environment.PickProjectAsync(project));

    // MARK: Create dialog

    /// <param name="startAfter">Send opened it: the session starts afterwards, and it may also start without an environment.</param>
    private async Task ShowCreateAsync(bool startAfter)
    {
        if (_dialogOpen || _model.Folder is not { } folder || !IsLoaded) return;
        var environment = _model.Environment;
        var form = new CreateEnvironmentForm(folder);
        var p = Ui.PaletteOf(this);

        var subtitle = Ui.Text(EnvironmentStrings.CreateSubtitle, D1VTypography.Caption, p.SecondaryText, wrap: true);
        var name = new TextBox { Header = EnvironmentStrings.ProjectName, Text = form.Name };
        var search = new TextBox { PlaceholderText = EnvironmentStrings.SearchServices };
        AutomationProperties.SetName(search, EnvironmentStrings.SearchServices);
        var count = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        var boxes = new List<(EnvironmentService Service, CheckBox Box)>();
        var services = new StackPanel { Spacing = 4 };
        foreach (var service in EnvironmentServices.All)
        {
            var detail = Ui.Text(service.Detail(), D1VTypography.Caption, p.SecondaryText, wrap: true);
            var box = new CheckBox
            {
                Content = Ui.Column(0, Ui.Text(service.Title(), D1VTypography.Body, p.Text, wrap: true), detail),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Top,
            };
            AutomationProperties.SetName(box, service.Title());
            AutomationProperties.SetHelpText(box, service.Detail());
            boxes.Add((service, box));
            services.Children.Add(box);
        }
        var hint = Ui.Text(EnvironmentStrings.LastServiceHint, D1VTypography.Caption, p.SecondaryText, wrap: true);
        var fields = Ui.Column(8, subtitle, name, search, count,
            // As tall as the window allows, so every service shows without scrolling where there is room.
            new ScrollViewer { Content = services, MaxHeight = Math.Clamp(XamlRoot.Size.Height - 400, 160, 320), VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, hint);

        var creatingTitle = Ui.Text(EnvironmentStrings.CreatingTitle, D1VTypography.Body, p.Text, wrap: true);
        var creatingDetail = Ui.Text(EnvironmentStrings.CreatingDetail, D1VTypography.Caption, p.SecondaryText, wrap: true);
        AutomationProperties.SetLiveSetting(creatingTitle, AutomationLiveSetting.Polite);
        var progress = Ui.Column(12, new ProgressRing { IsActive = true, Width = 32, Height = 32 }, creatingTitle, creatingDetail);
        progress.Visibility = Visibility.Collapsed;

        // A link in the form, not a third dialog button: three of them clip this label.
        var without = new HyperlinkButton { Content = EnvironmentStrings.StartWithout, Padding = new Thickness(0, 4, 0, 4) };
        if (startAfter) fields.Children.Add(without);

        var content = Ui.Column(0, fields, progress);
        content.MinWidth = Math.Max(240, Math.Min(420, XamlRoot.Size.Width - 96));
        var dialog = new ContentDialog
        {
            Title = EnvironmentStrings.CreateTitle,
            Content = content,
            PrimaryButtonText = EnvironmentStrings.CreateButton,
            CloseButtonText = EnvironmentStrings.Cancel,
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = XamlRoot,
            RequestedTheme = ActualTheme,
        };

        var updating = false;
        var creating = false;
        var finished = false;
        var dismissed = false;
        void Sync()
        {
            updating = true;
            foreach (var (service, box) in boxes)
            {
                box.IsChecked = form.IsOn(service);
                box.IsEnabled = !form.IsOn(service) || form.CanToggle(service);
                box.Visibility = form.Shown.Contains(service) ? Visibility.Visible : Visibility.Collapsed;
            }
            count.Text = form.CountText;
            dialog.IsPrimaryButtonEnabled = !creating && form.CanCreate;
            updating = false;
        }
        foreach (var (service, box) in boxes)
        {
            box.Click += (_, _) =>
            {
                if (updating) return;
                form.Set(service, box.IsChecked == true);
                Sync();
            };
        }
        name.TextChanged += (_, _) => { form.Name = name.Text; Sync(); };
        search.TextChanged += (_, _) => { form.Query = search.Text; Sync(); };

        async Task CreateAsync()
        {
            var outcome = await environment.CreateAsync(form.Name, form.Selected, thenStart: startAfter);
            finished = true;
            if (!dismissed) dialog.Hide();
            // A dialog closed during the write (which cannot be cancelled) starts nothing.
            if (!dismissed && IsLoaded) await FollowAsync(await _model.ContinueAsync(outcome));
        }
        dialog.PrimaryButtonClick += (_, e) =>
        {
            e.Cancel = true;
            if (creating || !form.CanCreate) return;
            creating = true;
            fields.Visibility = Visibility.Collapsed;
            progress.Visibility = Visibility.Visible;
            dialog.IsPrimaryButtonEnabled = false;
            AsyncHandler.Run(CreateAsync);
        };
        dialog.Closed += (_, _) =>
        {
            if (!creating || finished) return;
            dismissed = true;
            environment.Cancel();
        };
        Sync();

        var startWithout = false;
        without.Click += (_, _) => { startWithout = true; dialog.Hide(); };

        _dialogOpen = true;
        try { await D1V.Controls.UI.ShowDialogAsync(dialog); }
        finally { _dialogOpen = false; }
        if (!creating && startWithout && environment.Choose(SessionEnvironmentChoice.WithoutEnvironment))
            await StartAsync();
        else _refresh.Request();
    }

    // MARK: Merge dialog

    private async Task ShowMergeAsync()
    {
        var environment = _model.Environment;
        if (_dialogOpen || environment.IsBusy || environment.PendingMerge is not { } pending || XamlRoot is null) return;
        var p = Ui.PaletteOf(this);
        var choice = new RadioButtons();
        choice.Items.Add(EnvironmentStrings.MergeFill);
        choice.Items.Add(EnvironmentStrings.MergeReplace);
        choice.SelectedIndex = 0;
        LocalEnvMergeMode Mode() => choice.SelectedIndex == 1 ? LocalEnvMergeMode.Replace : LocalEnvMergeMode.Fill;

        var keys = new StackPanel { Spacing = 12 };
        void Preview()
        {
            var preview = pending.Preview(Mode());
            keys.Children.Clear();
            Group(EnvironmentStrings.Added(preview.Added.Count), preview.Added);
            Group(EnvironmentStrings.Replaced(preview.Replaced.Count), preview.Replaced);
            Group(EnvironmentStrings.Kept(preview.Kept.Count), preview.Kept);
            keys.Children.Add(Ui.Text(Mode() == LocalEnvMergeMode.Replace ? EnvironmentStrings.ReplaceNote : EnvironmentStrings.FillNote,
                D1VTypography.Caption, p.SecondaryText, wrap: true));
        }
        // Key names only; the values never reach the screen.
        void Group(string title, IEnumerable<string> names)
        {
            var list = string.Join("   ", names);
            var text = Ui.Text(list.Length == 0 ? EnvironmentStrings.NoKeys : list, D1VTypography.Caption, p.SecondaryText, wrap: true, selectable: true);
            keys.Children.Add(Ui.Column(4, Ui.Text(title, D1VTypography.Body, p.Text, wrap: true), text));
        }
        choice.SelectionChanged += (_, _) => Preview();
        Preview();

        var content = Ui.Column(12, Ui.Text(EnvironmentStrings.MergeSubtitle(pending.ExistingKeys.Count), D1VTypography.Body, p.Text, wrap: true),
            choice, new ScrollViewer { Content = keys, MaxHeight = 220, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        content.MinWidth = Math.Max(240, Math.Min(420, XamlRoot.Size.Width - 96));
        var dialog = new ContentDialog
        {
            Title = EnvironmentStrings.MergeTitle(pending.ProjectName),
            Content = content,
            PrimaryButtonText = EnvironmentStrings.WriteButton,
            CloseButtonText = EnvironmentStrings.Cancel,
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = XamlRoot,
            RequestedTheme = ActualTheme,
        };
        _dialogOpen = true;
        ContentDialogResult result;
        try { result = await D1V.Controls.UI.ShowDialogAsync(dialog); }
        finally { _dialogOpen = false; }
        // Signing out or another folder drops the variables while the dialog is open.
        if (!ReferenceEquals(environment.PendingMerge, pending)) _refresh.Request();
        else if (result != ContentDialogResult.Primary) environment.DismissMerge();
        else
        {
            var outcome = await environment.MergeAsync(Mode());
            if (IsLoaded) await FollowAsync(await _model.ContinueAsync(outcome));
        }
    }

    // MARK: Notes under the composer

    private async Task RetryEnvironmentAsync()
    {
        var outcome = await _model.Environment.RetryAsync();
        if (IsLoaded) await FollowAsync(await _model.ContinueAsync(outcome));
    }

    /// <summary>Everything worth saying about the choices made; <see cref="PageNotes"/> picks what shows.</summary>
    private List<PageNote> CollectNotes()
    {
        var notes = new List<PageNote>();
        var environment = _model.Environment;
        var awaiting = _model.AwaitsFolderConfirmation;
        var connected = _services.Store.Connection.IsConnected;
        if (_model.Error is { } failure)
            notes.Add(new(NoteKind.Error, failure, new NoteAction(ViewStrings.T("ComposerDismiss"), () => { _model.Error = null; Update(); })));
        if (environment.Error is { } error)
        {
            var dismiss = new NoteAction(ViewStrings.T("ComposerDismiss"), environment.DismissError);
            notes.Add(environment.CanRetry
                ? new(NoteKind.Error, error, new NoteAction(EnvironmentStrings.Retry, () => AsyncHandler.Run(RetryEnvironmentAsync)), dismiss)
                : new(NoteKind.Error, error, dismiss));
        }
        if (environment.ProgressText is { } progress)
            notes.Add(environment.CanCancel
                ? new(NoteKind.Progress, progress, new NoteAction(EnvironmentStrings.Cancel, environment.Cancel))
                : new(NoteKind.Progress, progress));
        // The banner above the field says that a linked folder waits to be confirmed.
        if (!awaiting)
        {
            if (connected && _model.Folder is not null && _model.Catalog is null && !_model.IsLoading && _services.Store.SupportsOptions != false)
                notes.Add(new(NoteKind.Warning, ViewStrings.T("ModelLoadFailed"),
                    new NoteAction(ViewStrings.T("ModelRetry"), () => AsyncHandler.Run(_model.ReloadAsync))));
            else if (_model.Blocker is { Kind: not (NewSessionBlockerKind.EmptyText or NewSessionBlockerKind.Sending) } blocker)
                // A model that cannot answer: the way out is a provider.
                notes.Add(blocker.Kind is NewSessionBlockerKind.NoEnvironment or NewSessionBlockerKind.ProviderUnavailable
                    ? new(NoteKind.Warning, blocker.Message, new NoteAction(ViewStrings.T("ModelAddProvider"), _navigator.ShowSettings))
                    : new(NoteKind.Warning, blocker.Message));
        }
        if (!environment.IsBusy && environment.IsolationWarning is { } project)
            notes.Add(new(NoteKind.Warning, EnvironmentStrings.IsolationWarning,
                new NoteAction(EnvironmentStrings.UseNewEnvironment, () => environment.Choose(SessionEnvironmentChoice.CreateNew)),
                new NoteAction(EnvironmentStrings.KeepProject(project.Name), () => AsyncHandler.Run(() => KeepProjectAsync(project)))));
        // Another session already works in this folder.
        var shared = _model.Folder is { } folder && !_model.Worktree && _services.Store.Sessions.Any(s =>
            s.State is LocalSessionState.Running or LocalSessionState.Waiting &&
            Core.Workbench.WorkbenchPaths.FolderComparer.Equals(s.Cwd, folder));
        if (shared)
            notes.Add(new(NoteKind.Warning, ViewStrings.T(_model.IsGitRepository ? "NewSession_SharedFolderWorktree" : "NewSession_SharedFolder")));

        if (environment.Notice is { } written) notes.Add(new(NoteKind.Info, written));
        if (_model.Notice is { } notice) notes.Add(new(NoteKind.Info, notice));
        if (environment.ShowsCreatesOnStartNote) notes.Add(new(NoteKind.Info, EnvironmentStrings.CreatesOnStart));
        if (_model.ShowsNoEnvironmentHint) notes.Add(new(NoteKind.Info, ViewStrings.T("NewSession_NoEnvHint")));
        if (_model.IsLoading) notes.Add(new(NoteKind.Info, ViewStrings.T("Common_Loading")));
        if (_model.Env is { EnvFile: true } env && !_model.HasOwnEnvironment)
            notes.Add(new(NoteKind.Info, ViewStrings.TF("NewSession_EnvFileFound", env.KeyNames.Count)));
        return notes;
    }

    /// <summary>One style for every note: an icon that carries the colour, readable text, the actions after it.</summary>
    private void UpdateNotes(D1VPalette p)
    {
        var notes = PageNotes.Pick(CollectNotes());
        var key = string.Join("|", notes.Select(n => n.Kind + n.Text + string.Join(",", n.Actions.Select(a => a.Label)))) + ActualTheme
            + _model.Folder + _model.Environment.IsolationWarning?.Id;
        // Rebuilt only on change, so that focus stays on a link.
        if (key == _notesKey) return;
        _notesKey = key;
        _notes.Children.Clear();
        foreach (var note in notes)
        {
            FrameworkElement icon = note.Kind == NoteKind.Progress
                ? new ProgressRing { IsActive = true, Width = 14, Height = 14, MinWidth = 14, MinHeight = 14 }
                : new FontIcon
                {
                    FontFamily = D1VTypography.Icons, FontSize = 13,
                    Glyph = note.Kind == NoteKind.Info ? Glyph.Info : Glyph.Warning,
                    Foreground = note.Kind == NoteKind.Error ? p.Failure : note.Kind == NoteKind.Warning ? p.Waiting : p.SecondaryText,
                };
            icon.VerticalAlignment = VerticalAlignment.Top;
            icon.Margin = new Thickness(0, 2, 0, 0);
            var brush = note.Kind == NoteKind.Info ? p.SecondaryText : p.Text;
            var text = new TextBlock
            {
                FontSize = D1VTypography.Caption, FontFamily = D1VTypography.Text, TextWrapping = TextWrapping.Wrap,
                Foreground = brush, IsTextSelectionEnabled = true,
            };
            text.Inlines.Add(new Run { Text = note.Text });
            foreach (var action in note.Actions)
            {
                var link = new Hyperlink { Foreground = p.Link };
                link.Inlines.Add(new Run { Text = action.Label });
                var run = action.Run;
                // The link goes away with its note: the message field takes focus first, or it falls to the sidebar splitter.
                link.Click += (_, _) => { _composer.FocusField(); run(); };
                text.Inlines.Add(new Run { Text = "   " });
                text.Inlines.Add(link);
            }
            AutomationProperties.SetLiveSetting(text,
                note.Kind == NoteKind.Error ? AutomationLiveSetting.Assertive : AutomationLiveSetting.Polite);
            var row = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 8, 0, 0) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(text, 1);
            row.Children.Add(icon);
            row.Children.Add(text);
            _notes.Children.Add(row);
        }
    }

    /// <summary>"Keep": binds the folder to the picked project now.</summary>
    private async Task KeepProjectAsync(EnvironmentProject project) => await _model.ContinueAsync(await _model.Environment.BindAsync(project));
}
