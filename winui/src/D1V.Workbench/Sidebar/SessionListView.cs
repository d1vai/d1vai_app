using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace D1V.Workbench.Sidebar;

/// <summary>
/// The sessions list of the sidebar: folder groups, session rows with their markers, nested
/// forks and subtasks, inline rename, context menus, keyboard (arrows, Enter/F2 rename, Delete
/// archive with a confirmation, type-to-search), and dropping a folder from Explorer to start a
/// session there. Virtualized: 500 sessions realize only the rows on screen. The shell hosts it
/// through IWorkbenchHost.CreateSessionList; <see cref="SessionSidebar"/> adds the search box,
/// buttons and account row around it.
/// </summary>
public sealed partial class SessionListView : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly SidebarModel _model;
    private readonly VirtualList _list;
    private readonly FrameCoalescer _refresh;
    private readonly Grid _root;

    public SessionListView(WorkbenchServices services, IWorkbenchNavigator navigator, SidebarModel? model = null)
    {
        _services = services;
        _navigator = navigator;
        _model = model ?? new SidebarModel(services.Store, services.Settings);
        _list = new VirtualList(RowKind, CreateRow, BindRow, r => ((SidebarRow)r).Key, spacing: 1);
        _refresh = new FrameCoalescer(Apply);
        _model.Invalidated += _refresh.Request;
        _root = new Grid { AllowDrop = true, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        _root.Children.Add(_list);
        _root.DragOver += OnDragOver;
        _root.Drop += OnDrop;
        Content = _root;
        IsTabStop = true;
        TabFocusNavigation = KeyboardNavigationMode.Once;
        UseSystemFocusVisuals = true;
        AutomationProperties.SetName(this, ViewStrings.T("Sidebar_Sessions"));
        KeyDown += OnKeyDown;
        // Keyboard focus on the list shows the selected row's actions, as hovering does.
        GotFocus += (_, e) => { if (ReferenceEquals(e.OriginalSource, this)) UpdateRowActions(); };
        LostFocus += (_, e) => { if (ReferenceEquals(e.OriginalSource, this)) UpdateRowActions(); };
        AddAccelerators();
        Loaded += (_, _) => { _model.Refresh(); Apply(); };
        Unloaded += (_, _) => _refresh.Cancel();
        ActualThemeChanged += (_, _) => { _list.Update([]); Apply(); };
    }

    public SidebarModel Model => _model;
    public VirtualList List => _list;
    public FrameCoalescer Coalescer => _refresh;

    /// <summary>A printable key was typed in the list: the host focuses its search box with it.</summary>
    public event Action<string>? TypeToSearch;

    /// <summary>The search text (the shell's search box, or the sidebar's own).</summary>
    public string Query
    {
        get => _model.Query;
        set => _model.Query = value;
    }

    private D1VPalette P => Ui.PaletteOf(this);

    private void Apply()
    {
        _model.Refresh();
        _list.Update(_model.Rows.Cast<object>().ToList());
    }

    /// <summary>Applies pending changes now (screenshots, perf).</summary>
    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    // MARK: Rows

    private static string RowKind(object row) => row switch
    {
        SidebarFolderRow => "folder",
        SidebarSessionRow => "session",
        _ => "empty",
    };

    private FrameworkElement CreateRow(string kind) => kind switch
    {
        "folder" => new FolderRowView(this),
        "session" => new SessionRowView(this),
        _ => new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false },
    };

    private void BindRow(FrameworkElement element, object row)
    {
        switch (element, row)
        {
            case (FolderRowView view, SidebarFolderRow folder): view.Bind(folder); break;
            case (SessionRowView view, SidebarSessionRow session): view.Bind(session); break;
            case (ContentControl control, SidebarEmptyRow empty): control.Content = EmptyContent(empty); break;
        }
    }

    private FrameworkElement EmptyContent(SidebarEmptyRow row) => row.Kind switch
    {
        SidebarEmptyKind.Connecting => Ui.EmptyState("", row.Title, row.Detail, P, spinner: true),
        SidebarEmptyKind.LaunchProblem => Ui.EmptyState(Glyph.Warning, row.Title, row.Detail, P, ViewStrings.T("Agent_TryAgain"), (_, _) => _services.Store.RetryLaunch()),
        SidebarEmptyKind.NoMatches => Ui.EmptyState(Glyph.Search, row.Title, row.Detail, P),
        _ => NoSessions(row),
    };

    /// <summary>A link, not a filled button: the New Session item sits just above.</summary>
    private FrameworkElement NoSessions(SidebarEmptyRow row)
    {
        var state = Ui.EmptyState(Glyph.Chat, row.Title, row.Detail, P);
        var start = new HyperlinkButton { Content = ViewStrings.T("Sidebar_NewSession"), FontSize = D1VTypography.Caption, HorizontalAlignment = HorizontalAlignment.Center };
        start.Click += (_, _) => _navigator.ShowNewSession(null);
        if (state is Panel panel) panel.Children.Add(start);
        return state;
    }

    // MARK: Actions

    internal bool HasKeyboardFocus => FocusState == FocusState.Keyboard;

    private void UpdateRowActions()
    {
        var pending = new Stack<DependencyObject>([_list]);
        while (pending.TryPop(out var node))
        {
            if (node is SessionRowView row) { row.UpdateHover(); continue; }
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++) pending.Push(VisualTreeHelper.GetChild(node, i));
        }
    }

    /// <summary>The menu key and Shift+F10: the selected session's menu, which focus on the list cannot reach by itself.</summary>
    private bool ShowMenuForSelected()
    {
        if (_model.SelectedId is not { } id || Row(id) is not { } row) return false;
        Reveal(id);
        var pending = new Stack<DependencyObject>([_list]);
        while (pending.TryPop(out var node))
        {
            if (node is SessionRowView view && view.RowId == id) { ShowMenu(row, view, null); return true; }
            for (var i = 0; i < VisualTreeHelper.GetChildrenCount(node); i++) pending.Push(VisualTreeHelper.GetChild(node, i));
        }
        return false;
    }

    internal Task PreloadAsync(string sessionId) => _services.Store.PreloadAsync(sessionId);

    internal void Open(string sessionId)
    {
        _model.Select(sessionId);
        _navigator.ShowSession(sessionId);
    }

    public void CloseView(string id, bool hide = true)
    {
        var active = _model.SelectedId == id;
        var next = _model.CloseView(id, hide);
        if (!active) return;
        if (next != null) Open(next);
        else _navigator.ShowNewSession(null);
    }

    public MenuFlyout ArchiveMenu()
    {
        var menu = new MenuFlyout();
        foreach (var path in _model.ArchivedFolders)
        {
            var title = System.IO.Path.GetFileName(path.TrimEnd('\\', '/'));
            menu.Items.Add(Ui.MenuItem(title.Length == 0 ? path : title, Glyph.FolderOpen, () => _model.RestoreFolder(path)));
        }
        var closed = new MenuFlyoutSubItem { Text = ViewStrings.T("ReopenClosed") };
        foreach (var session in _model.ClosedSessions)
            closed.Items.Add(Ui.MenuItem(session.Title, Glyph.FolderOpen, () => Open(session.Id)));
        if (closed.Items.Count > 0) menu.Items.Add(closed);
        if (menu.Items.Count == 0)
            menu.Items.Add(new MenuFlyoutItem { Text = ViewStrings.T("Menu_NoArchivedProjects"), IsEnabled = false });
        return menu;
    }

    internal void NewSessionIn(string folder) => _navigator.ShowNewSession(folder);

    internal void ShowMenu(SidebarSessionRow row, UIElement target, Windows.Foundation.Point? at)
    {
        var running = _model.RunningTasks(row.Id);
        var menu = new MenuFlyout();
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_Rename"), Glyph.Edit, () => _model.BeginRename(row.Id)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_ChangeEmoji"), "", () => ShowEmojiPicker(row, target)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_OpenInNewWindow"), "", () => _navigator.OpenSessionInNewWindow(row.Id)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_RevealFolder"), Glyph.FolderOpen, () => _services.Launcher.RevealInExplorer(row.Cwd, select: false)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_CopyPath"), Glyph.Copy, () => Ui.CopyText(row.Cwd)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_StopAllTasks"), Glyph.Stop, () => _model.StopAllTasks(row.Id), enabled: running > 0));
        var close = Ui.MenuItem(ViewStrings.T("Menu_CloseSession"), Glyph.Close, () => CloseView(row.Id));
        close.KeyboardAcceleratorTextOverride = "Ctrl+W";
        menu.Items.Add(close);
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_Archive"), Glyph.Archive, () => _model.Archive(row.Id)));
        if (at is { } point) menu.ShowAt(target, new FlyoutShowOptions { Position = point });
        else menu.ShowAt(target as FrameworkElement);
    }

    internal void ShowFolderMenu(SidebarFolderRow row, UIElement target, Windows.Foundation.Point? at)
    {
        var menu = new MenuFlyout();
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_NewSessionInFolder"), Glyph.Add, () => _navigator.ShowNewSession(row.Folder)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_RevealFolder"), Glyph.FolderOpen, () => _services.Launcher.RevealInExplorer(row.Folder, select: false)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_CopyPath"), Glyph.Copy, () => Ui.CopyText(row.Folder)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_ArchiveProject"), Glyph.Archive, () =>
        {
            if (_model.ArchiveFolder(row.Folder) && _model.SelectedId is { } id) CloseView(id, hide: false);
        }));
        if (at is { } point) menu.ShowAt(target, new FlyoutShowOptions { Position = point });
        else menu.ShowAt(target as FrameworkElement);
    }

    internal void ShowEmojiPicker(SidebarSessionRow row, UIElement target) =>
        EmojiPicker(P, row.Emoji, emoji => _model.SetEmoji(row.Id, emoji)).ShowAt(target as FrameworkElement ?? this);

    /// <summary>Change Emoji…: the 30 gitmoji the daemon picks from, and a field for any emoji (Win+. opens the emoji panel).</summary>
    public static Flyout EmojiPicker(D1VPalette p, string current, Action<string> pick)
    {
        var flyout = new Flyout();
        var grid = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, MaximumRowsOrColumns = 6, ItemWidth = 34, ItemHeight = 34 };
        foreach (var emoji in SidebarModel.EmojiChoices)
        {
            var button = new Button
            {
                Content = new TextBlock { Text = emoji, FontFamily = Ui.Emoji, FontSize = 16 },
                Width = 32, Height = 32, Padding = new Thickness(0),
                Background = emoji == current ? p.Selected : p.Transparent,
                BorderThickness = new Thickness(0),
            };
            Ui.Help(button, emoji);
            button.Click += (_, _) => { pick(emoji); flyout.Hide(); };
            grid.Children.Add(button);
        }
        var custom = new TextBox { PlaceholderText = ViewStrings.T("Emoji_AnyPlaceholder"), FontFamily = Ui.Emoji, Width = 204 };
        AutomationProperties.SetName(custom, ViewStrings.T("Emoji_Any"));
        custom.TextChanged += (_, _) =>
        {
            if (SidebarModel.FirstEmoji(custom.Text) is { } picked)
            {
                pick(picked);
                flyout.Hide();
            }
        };
        flyout.Content = Ui.Column(8, grid, custom, Ui.Text(ViewStrings.T("Emoji_Hint"), D1VTypography.Caption, p.TertiaryText, wrap: true));
        return flyout;
    }

    internal async void ConfirmArchive(string sessionId)
    {
        if (_model.Session(sessionId) is not { } session || XamlRoot is null) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = ViewStrings.TF("Archive_Title", session.Title),
            Content = ViewStrings.T("Archive_Message"),
            PrimaryButtonText = ViewStrings.T("Menu_Archive"),
            CloseButtonText = ViewStrings.T("Common_Cancel"),
            // Archiving is the destructive choice: Enter (and initial focus) lands on Cancel.
            DefaultButton = ContentDialogButton.Close,
            RequestedTheme = ActualTheme,
        };
        try
        {
            if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary)
            {
                _model.Archive(sessionId);
                if (_model.SelectedId is { } next) _navigator.ShowSession(next);
            }
            Focus(FocusState.Programmatic);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
    }

    // MARK: Keyboard

    private void AddAccelerators()
    {
        for (var n = 1; n <= 9; n++)
        {
            var number = n;
            var accelerator = new KeyboardAccelerator { Key = VirtualKey.Number0 + n, Modifiers = VirtualKeyModifiers.Control };
            accelerator.Invoked += (_, e) => { if (_model.Nth(number) is { } id) { Open(id); e.Handled = true; } };
            KeyboardAccelerators.Add(accelerator);
        }
        var next = new KeyboardAccelerator { Key = VirtualKey.Down, Modifiers = VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu };
        next.Invoked += (_, e) => { if (_model.Next() is { } id) { Open(id); e.Handled = true; } };
        var previous = new KeyboardAccelerator { Key = VirtualKey.Up, Modifiers = VirtualKeyModifiers.Control | VirtualKeyModifiers.Menu };
        previous.Invoked += (_, e) => { if (_model.Previous() is { } id) { Open(id); e.Handled = true; } };
        KeyboardAccelerators.Add(next);
        KeyboardAccelerators.Add(previous);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (_model.RenamingId is not null) return;
        var selected = _model.SelectedId;
        var shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (e.Key == VirtualKey.Application || (e.Key == VirtualKey.F10 && shift))
        {
            e.Handled = ShowMenuForSelected();
            return;
        }
        switch (e.Key)
        {
            case VirtualKey.Down:
                if (_model.Next() is { } next) { Open(next); Reveal(next); }
                e.Handled = true;
                break;
            case VirtualKey.Up:
                if (_model.Previous() is { } previous) { Open(previous); Reveal(previous); }
                e.Handled = true;
                break;
            case VirtualKey.Home:
                if (_model.Nth(1) is { } first) { Open(first); Reveal(first); }
                e.Handled = true;
                break;
            case VirtualKey.End:
                if (_model.VisibleOrder.LastOrDefault() is { } last) { Open(last); Reveal(last); }
                e.Handled = true;
                break;
            case VirtualKey.F2 or VirtualKey.Enter when selected is not null:
                _model.BeginRename(selected);
                e.Handled = true;
                break;
            case VirtualKey.Delete when selected is not null:
                ConfirmArchive(selected);
                e.Handled = true;
                break;
            case VirtualKey.Right when selected is not null && Row(selected) is { HasChildren: true, IsExpanded: false }:
                _model.SetSessionExpanded(selected, true);
                e.Handled = true;
                break;
            case VirtualKey.Left when selected is not null && Row(selected) is { HasChildren: true, IsExpanded: true }:
                _model.SetSessionExpanded(selected, false);
                e.Handled = true;
                break;
        }
    }

    protected override void OnCharacterReceived(CharacterReceivedRoutedEventArgs e)
    {
        base.OnCharacterReceived(e);
        if (_model.RenamingId is not null || char.IsControl(e.Character) || e.Character == ' ') return;
        var ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (ctrl) return;
        TypeToSearch?.Invoke(e.Character.ToString());
        e.Handled = true;
    }

    private SidebarSessionRow? Row(string id) => _model.Rows.OfType<SidebarSessionRow>().FirstOrDefault(r => r.Id == id);

    private void Reveal(string sessionId)
    {
        _refresh.Flush();
        var index = _list.Items.ToList().FindIndex(r => r is SidebarSessionRow s && s.Id == sessionId);
        _list.BringIntoView(index);
    }

    /// <summary>Selects and shows the next / previous / nth visible session (window shortcuts call these).</summary>
    public bool SelectNext() => _model.Next() is { } id && Go(id);
    public bool SelectPrevious() => _model.Previous() is { } id && Go(id);
    public bool SelectNth(int n) => _model.Nth(n) is { } id && Go(id);

    private bool Go(string id)
    {
        Open(id);
        Reveal(id);
        return true;
    }

    // MARK: Drop a folder

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Link;
        e.DragUIOverride.Caption = ViewStrings.T("Sidebar_DropFolder");
        e.Handled = true;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.Handled = true;
        var deferral = e.GetDeferral();
        try
        {
            string? folder = null;
            if (_services.Drops is { } drops)
            {
                var payload = await drops.ReadAsync(e.DataView);
                folder = payload.Folders.FirstOrDefault() ?? payload.Files.Select(Path.GetDirectoryName).FirstOrDefault(f => f is not null);
            }
            else
            {
                var items = await e.DataView.GetStorageItemsAsync();
                folder = items.OfType<Windows.Storage.StorageFolder>().Select(f => f.Path).FirstOrDefault()
                    ?? items.OfType<Windows.Storage.StorageFile>().Select(f => Path.GetDirectoryName(f.Path)).FirstOrDefault();
            }
            if (folder is not null) _navigator.ShowNewSession(folder);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
        finally
        {
            deferral.Complete();
        }
    }
}

/// <summary>A folder group header: chevron, folder name, count; "+" on hover starts a session in it.</summary>
internal sealed partial class FolderRowView : Grid
{
    private readonly SessionListView _owner;
    private readonly FontIcon _chevron;
    private readonly ProjectAvatar _folder;
    private readonly TextBlock _title;
    private readonly TextBlock _count;
    private readonly Button _add;
    private readonly Button _more;
    private SidebarFolderRow? _row;

    public FolderRowView(SessionListView owner)
    {
        _owner = owner;
        var p = Ui.PaletteOf(owner);
        Height = 30;
        Padding = new Thickness(6, 0, 4, 0);
        CornerRadius = new CornerRadius(4);
        Background = p.Transparent;
        _chevron = Ui.Icon(Glyph.ChevronDown, D1VTypography.Chevron, p.TertiaryText);
        _folder = new ProjectAvatar();
        _title = Ui.Text("", D1VTypography.SectionLabel, p.SecondaryText, D1VTypography.SemiBold);
        _count = Ui.Text("", D1VTypography.Chip, p.TertiaryText);
        _add = Ui.IconButton(Glyph.Add, ViewStrings.T("Menu_NewSessionInFolder"), p, (_, _) => { if (_row is { } r) _owner_ShowNew(r.Folder); }, 11);
        _more = Ui.IconButton(Glyph.More, ViewStrings.T("Common_More"), p, (_, _) => { if (_row is { } r) _owner.ShowFolderMenu(r, _more!, null); }, 12);
        _add.Opacity = 0;
        _more.Opacity = 0;
        foreach (var action in new[] { _add, _more })
        {
            action.GotFocus += (_, _) => { _add.Opacity = 1; _more.Opacity = 1; };
            action.LostFocus += (_, _) => { _add.Opacity = 0; _more.Opacity = 0; };
        }
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        title.Children.Add(_title);
        title.Children.Add(_chevron);
        var columns = Ui.Columns("22,*,Auto,Auto", 4, _folder, title, _more, _add);
        columns.VerticalAlignment = VerticalAlignment.Center;
        Children.Add(columns);
        PointerEntered += (_, _) => { Background = Ui.PaletteOf(this).Hover; _add.Opacity = 1; _more.Opacity = 1; };
        PointerExited += (_, _) => { Background = Ui.PaletteOf(this).Transparent; _add.Opacity = 0; _more.Opacity = 0; };
        Tapped += (_, e) => { if (_row is { } r && e.OriginalSource is not Button) _owner.Model.ToggleFolder(r.Folder); };
        ContextRequested += (_, e) =>
        {
            if (_row is not { } r) return;
            e.Handled = true;
            _owner.ShowFolderMenu(r, this, e.TryGetPosition(this, out var point) ? point : null);
        };
    }

    private void _owner_ShowNew(string folder) => _owner.NewSessionIn(folder);

    public void Bind(SidebarFolderRow row)
    {
        _row = row;
        _chevron.Glyph = row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight;
        _folder.Bind(row.Folder, row.Title);
        _title.Text = row.Title;
        _count.Text = row.Count.ToString(System.Globalization.CultureInfo.CurrentCulture);
        RowToolTip.Set(this, row.Folder);
        AutomationProperties.SetName(this, row.Title);
        AutomationProperties.SetHelpText(this, ViewStrings.T(row.IsExpanded ? "Common_Expanded" : "Common_Collapsed"));
    }
}

/// <summary>
/// A session row: disclosure for nested sessions, emoji, title (cross-fades when the daemon names
/// the session), inline rename, and at the end the background-task count and the state: a spinner
/// while running, an orange dot when it needs the user, a warning when interrupted. "…" on hover.
/// </summary>
internal sealed partial class SessionRowView : Grid
{
    private readonly SessionListView _owner;
    private readonly Border _indent;
    private readonly Button _disclosure;
    private readonly TextBlock _emoji;
    private readonly TextBlock _title;
    private readonly TextBox _rename;
    private readonly StackPanel _tasks;
    private readonly StackPanel _accessories;
    private readonly StackPanel _actions;
    private readonly TextBlock _taskCount;
    private readonly ProgressRing _spinner;
    private readonly Microsoft.UI.Xaml.Shapes.Ellipse _dot;
    private readonly FontIcon _warning;
    private readonly Button _more;
    private readonly Button _close;
    private readonly Border _selection;
    private readonly Grid _state;
    private SidebarSessionRow? _row;
    private bool _hovering;

    public SessionRowView(SessionListView owner)
    {
        _owner = owner;
        var p = Ui.PaletteOf(owner);
        MinHeight = 32;
        CornerRadius = new CornerRadius(4);
        Background = p.Transparent;
        _selection = new Border { CornerRadius = new CornerRadius(4), Background = p.Transparent, IsHitTestVisible = false };
        _indent = new Border { Width = 0 };
        _disclosure = new Button
        {
            Content = Ui.Icon(Glyph.ChevronRight, D1VTypography.Chevron, p.TertiaryText),
            Width = 14, Height = 22, Padding = new Thickness(0), MinWidth = 0, Background = p.Transparent, BorderThickness = new Thickness(0),
            IsTabStop = false,
        };
        _disclosure.Click += (_, _) => { if (_row is { } r) _owner.Model.ToggleSession(r.Id); };
        _emoji = new TextBlock { FontFamily = Ui.Emoji, FontSize = 14, VerticalAlignment = VerticalAlignment.Center, Width = 20, TextAlignment = TextAlignment.Center };
        _title = Ui.Text("", D1VTypography.RowTitle, p.SidebarText);
        _rename = new TextBox
        {
            MinHeight = 26, Padding = new Thickness(6, 2, 6, 2), CornerRadius = new CornerRadius(6),
            FontSize = D1VTypography.RowTitle, Background = p.Surface, Foreground = p.Text,
            BorderBrush = p.Divider, BorderThickness = new Thickness(1),
            Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetName(_rename, ViewStrings.T("Sidebar_SessionTitle"));
        _rename.KeyDown += OnRenameKey;
        _rename.LostFocus += (_, _) => { if (_row?.IsRenaming == true) _owner.Model.CommitRename(_rename.Text); };
        _taskCount = Ui.Text("", D1VTypography.Caption, p.SecondaryText);
        _tasks = Ui.Row(2, Ui.Icon(Glyph.Tasks, 11, p.SecondaryText), _taskCount);
        _spinner = new ProgressRing { IsActive = false, Width = 12, Height = 12, MinWidth = 12, MinHeight = 12, Visibility = Visibility.Collapsed };
        _dot = Ui.Dot(p.Waiting);
        _warning = Ui.Icon(Glyph.Warning, 11, p.Waiting);
        var state = _state = new Grid { Width = 14, Height = 14, VerticalAlignment = VerticalAlignment.Center, Background = p.Transparent };
        state.Children.Add(_spinner);
        state.Children.Add(_dot);
        state.Children.Add(_warning);
        _more = Ui.IconButton(Glyph.More, ViewStrings.T("Common_More"), p, (_, _) => { if (_row is { } r) _owner.ShowMenu(r, _more!, null); }, 14);
        _close = Ui.IconButton(Glyph.Close, ViewStrings.T("Menu_CloseSession"), p, (_, _) =>
        {
            if (_row is { } r) _owner.CloseView(r.Id);
        }, 10);
        // Not tab stops: the list is one stop, with Ctrl+W, Delete and the menu key for these.
        foreach (var action in new[] { _close, _more })
        {
            action.Width = action.MinWidth = 24;
            action.Height = action.MinHeight = 24;
            action.Padding = new Thickness(0);
            action.CornerRadius = new CornerRadius(4);
            action.IsTabStop = false;
        }
        // The actions take the place of the state on hover, so at rest the title has all the width.
        _accessories = Ui.Row(4, _tasks, state);
        _actions = Ui.Row(0, _close, _more);
        _actions.Visibility = Visibility.Collapsed;
        var accessories = new Grid { VerticalAlignment = VerticalAlignment.Center };
        accessories.Children.Add(_accessories);
        accessories.Children.Add(_actions);
        var titleArea = new Grid();
        titleArea.Children.Add(_title);
        titleArea.Children.Add(_rename);
        var columns = Ui.Columns("Auto,Auto,Auto,*,Auto", 4, _indent, _disclosure, _emoji, titleArea, accessories);
        columns.Padding = new Thickness(4, 2, 6, 2);
        Children.Add(_selection);
        Children.Add(columns);

        PointerEntered += (_, _) => { _hovering = true; UpdateHover(); PreloadAfterRest(); };
        PointerExited += (_, _) => { _hovering = false; _hoverRest++; UpdateHover(); };
        Tapped += (_, e) =>
        {
            if (_row is not { } r || r.IsRenaming || IsInside(e.OriginalSource, _disclosure) || IsInside(e.OriginalSource, _more) || IsInside(e.OriginalSource, _close)) return;
            _owner.Open(r.Id);
            _owner.Focus(FocusState.Programmatic);
        };
        DoubleTapped += (_, e) => { if (_row is { } r && !IsInside(e.OriginalSource, _disclosure) && !IsInside(e.OriginalSource, _close) && !IsInside(e.OriginalSource, _more)) { _owner.Model.BeginRename(r.Id); e.Handled = true; } };
        ContextRequested += (_, e) =>
        {
            if (_row is not { } r) return;
            e.Handled = true;
            _owner.ShowMenu(r, this, e.TryGetPosition(this, out var point) ? point : null);
        };
    }

    private int _hoverRest;

    /// <summary>The pointer resting on a row reads that session ahead, so selecting it shows it at once.</summary>
    private void PreloadAfterRest()
    {
        var rest = ++_hoverRest;
        if (_row is not { } row) return;
        AsyncHandler.Run(async () =>
        {
            await Task.Delay(100);
            if (rest == _hoverRest && _hovering && _row?.Id == row.Id) await _owner.PreloadAsync(row.Id);
        });
    }

    private static bool IsInside(object source, DependencyObject container)
    {
        for (var current = source as DependencyObject; current is not null; current = VisualTreeHelper.GetParent(current))
            if (current == container) return true;
        return false;
    }

    internal string? RowId => _row?.Id;

    internal void UpdateHover()
    {
        var p = Ui.PaletteOf(this);
        var selected = _row?.IsSelected == true;
        Background = _hovering && !selected ? p.Hover : p.Transparent;
        var actions = _row is { IsRenaming: false } && (_hovering || (selected && _owner.HasKeyboardFocus));
        _actions.Visibility = actions ? Visibility.Visible : Visibility.Collapsed;
        _accessories.Visibility = actions || _row?.IsRenaming == true ? Visibility.Collapsed : Visibility.Visible;
        // In high contrast the selected and hovered fills are the highlight colour: its own text colour goes on them.
        var onHighlight = p.IsHighContrast && (selected || _hovering);
        _title.Foreground = onHighlight ? p.OnAccent : _row?.IsPlaceholderTitle == true ? p.TertiaryText : selected ? p.Text : p.SidebarText;
        var glyph = onHighlight ? p.OnAccent : p.SecondaryText;
        foreach (var button in new[] { _close, _more })
            if (button.Content is FontIcon icon) icon.Foreground = glyph;
    }

    private void OnRenameKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter)
        {
            _owner.Model.CommitRename(_rename.Text);
            _owner.Focus(FocusState.Programmatic);
            e.Handled = true;
        }
        else if (e.Key == VirtualKey.Escape)
        {
            _owner.Model.CancelRename();
            _owner.Focus(FocusState.Programmatic);
            e.Handled = true;
        }
    }

    public void Bind(SidebarSessionRow row)
    {
        var previous = _row;
        _row = row;
        var p = Ui.PaletteOf(this);
        _indent.Width = row.Depth * 14;
        // Keeps its space when there is nothing to disclose, so emoji and titles line up.
        _disclosure.Opacity = row.HasChildren ? 1 : 0;
        _disclosure.IsHitTestVisible = row.HasChildren;
        if (_disclosure.Content is FontIcon chevron) chevron.Glyph = row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight;
        // Only a row with subtasks has a disclosure for screen readers; an invisible one is left out.
        AutomationProperties.SetAccessibilityView(_disclosure, row.HasChildren ? Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Content : Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        AutomationProperties.SetName(_disclosure, ViewStrings.T(row.IsExpanded ? "Sidebar_HideSubtasks" : "Sidebar_ShowSubtasks"));
        Ui.Help(_disclosure, ChildrenText(row));
        _emoji.Text = row.Emoji;

        var titleChanged = previous?.Id == row.Id && previous.Title != row.Title;
        _title.Text = row.Title;
        _title.FontWeight = row.IsSelected ? D1VTypography.Medium : D1VTypography.Regular;
        if (titleChanged && SystemTheme.AnimationsEnabled) FadeIn(_title);

        _tasks.Visibility = row.RunningTasks > 0 ? Visibility.Visible : Visibility.Collapsed;
        _taskCount.Text = row.RunningTasks.ToString(System.Globalization.CultureInfo.CurrentCulture);
        var tasks = ViewStrings.TF("Sidebar_BackgroundTasksRunning", row.RunningTasks);
        ToolTipService.SetToolTip(_tasks, tasks);
        AutomationProperties.SetName(_taskCount, tasks);

        _spinner.Visibility = row.IsRunning ? Visibility.Visible : Visibility.Collapsed;
        _spinner.IsActive = row.IsRunning;
        _dot.Visibility = row.NeedsYou ? Visibility.Visible : Visibility.Collapsed;
        _warning.Visibility = row.IsInterrupted ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(_state, row.State == LocalSessionState.Idle ? null : LocalStateTitle(row.State));

        _selection.Background = row.IsSelected ? p.SessionSelected : p.Transparent;
        RowToolTip.Set(this, row.Tooltip);
        AutomationProperties.SetName(this, row.Title);
        AutomationProperties.SetItemStatus(this, row.AccessibleStatus);

        if (row.IsRenaming && previous?.IsRenaming != true)
        {
            _rename.Text = row.Title;
            _rename.Visibility = Visibility.Visible;
            _title.Visibility = Visibility.Collapsed;
            DispatcherQueue.TryEnqueue(() => { _rename.Focus(FocusState.Programmatic); _rename.SelectAll(); });
        }
        else if (!row.IsRenaming)
        {
            _rename.Visibility = Visibility.Collapsed;
            _title.Visibility = Visibility.Visible;
        }
        UpdateHover();
    }

    private static string LocalStateTitle(LocalSessionState state) => Core.Workbench.LocalAgentStyle.Title(state);

    private static string ChildrenText(SidebarSessionRow row)
    {
        var parts = new List<string>();
        if (row.ForkCount > 0) parts.Add(ViewStrings.TF(row.ForkCount == 1 ? "Sidebar_OneFork" : "Sidebar_Forks", row.ForkCount));
        if (row.SubtaskCount > 0) parts.Add(ViewStrings.TF(row.SubtaskCount == 1 ? "Sidebar_OneSubtask" : "Sidebar_Subtasks", row.SubtaskCount));
        return string.Join(" · ", parts);
    }

    private static void FadeIn(UIElement element)
    {
        var animation = new DoubleAnimation { From = 0.15, To = 1, Duration = new Duration(TimeSpan.FromMilliseconds(350)), EnableDependentAnimation = false };
        Storyboard.SetTarget(animation, element);
        Storyboard.SetTargetProperty(animation, "Opacity");
        var storyboard = new Storyboard();
        storyboard.Children.Add(animation);
        storyboard.Begin();
    }
}

/// <summary>A row's tooltip, placed beside the whole row so it never lies over the title being read.</summary>
internal static class RowToolTip
{
    public static void Set(FrameworkElement row, string text)
    {
        if (ToolTipService.GetToolTip(row) is not ToolTip tip)
        {
            tip = new ToolTip { Placement = PlacementMode.Right };
            // Without a rectangle a pointer's tooltip opens at the pointer, on top of the row.
            tip.Opened += (_, _) => tip.PlacementRect = new Windows.Foundation.Rect(0, 0, row.ActualWidth, row.ActualHeight);
            row.SizeChanged += (_, e) => tip.PlacementRect = new Windows.Foundation.Rect(0, 0, e.NewSize.Width, e.NewSize.Height);
            ToolTipService.SetToolTip(row, tip);
        }
        tip.Content = text;
    }
}
