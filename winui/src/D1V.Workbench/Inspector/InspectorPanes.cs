using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using D1V.Workbench.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;
using Windows.System;

using D1V.Workbench.Conversation;

namespace D1V.Workbench.Inspector;

/// <summary>Makes the side panel's panes for a session. Terminal returns null: the shell owns the ConPTY terminal.</summary>
public static class InspectorPaneFactory
{
    public static FrameworkElement? Create(InspectorPane pane, string sessionId, WorkbenchServices services, IWorkbenchNavigator navigator, Action? onEmpty = null) => pane switch
    {
        InspectorPane.Changes => new ChangesPane(services, sessionId),
        InspectorPane.Files => services.Store.Session(sessionId) is { } session ? new FilesPane(services, sessionId, session.Cwd) : null,
        InspectorPane.Tasks => new SessionTasksPane(services, navigator, sessionId),
        InspectorPane.SideChat => new SideChatPane(services, sessionId, onEmpty),
        _ => null,
    };

    public static string PaneGlyph(InspectorPane pane) => pane switch
    {
        InspectorPane.Changes => "",
        InspectorPane.Files => Glyph.Folder,
        InspectorPane.Terminal => Glyph.Terminal,
        InspectorPane.Tasks => Glyph.Tasks,
        _ => Glyph.Chat,
    };
}

/// <summary>The Changes pane: files the agent edited, +/− per file; a row opens to its diff.</summary>
public sealed partial class ChangesPane : UserControl
{
    private readonly ChangesModel _model;
    private readonly ContentControl _empty;
    private readonly WorkbenchServices _services;
    private readonly HashSet<(string Path, long Seq)> _undone = [];

    private async Task UndoAsync(ChangedFileRow row, Button button)
    {
        if (XamlRoot is null || _services.IsDemo || _services.Store.Session(_model.SessionId) is not { } session) return;
        var edits = _services.Store.TranscriptChanges(_model.SessionId)
            .Where(e => e.Path == row.Path && e.Seq <= row.LastSeq).OrderByDescending(e => e.Seq).ToArray();
        if (edits.Length == 0) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot, RequestedTheme = ActualTheme,
            Title = ViewStrings.T("Review_Undo"),
            Content = row.Path + "\n\n" + ViewStrings.TF("Review_Confirm", edits.Length),
            PrimaryButtonText = ViewStrings.T("Review_Undo"), CloseButtonText = ViewStrings.T("Common_Cancel"),
            DefaultButton = ContentDialogButton.Close
        };
        if (await UI.ShowDialogAsync(dialog) != ContentDialogResult.Primary) return;
        if (button.Tag is not ChangedFileRow selected || selected != row) return;
        button.IsEnabled = false;
        try
        {
            await Task.Run(() => ReviewUndo.Apply(session.Cwd, row.Path, edits.Select(e => e.Diff).ToList()));
            _undone.Add((row.Path, row.LastSeq));
            _services.FilesCache.ModelFor(_model.SessionId, session.Cwd).Refresh();
        }
        catch (Exception error)
        {
            if (XamlRoot != null) await UI.ShowDialogAsync(new ContentDialog { XamlRoot = XamlRoot, RequestedTheme = ActualTheme,
                Title = ViewStrings.T("Review_Failed"),
                Content = new TextBlock { Text = row.Path + "\n\n" + error.Message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
                CloseButtonText = ViewStrings.T("Common_OK") });
        }
        finally
        {
            if (button.Tag is ChangedFileRow current && current == row)
                button.IsEnabled = !_undone.Contains((row.Path, row.LastSeq));
        }
    }

    private readonly LocalTranscriptState _state;
    private readonly VirtualList _list;
    private readonly FrameCoalescer _refresh;

    public ChangesPane(WorkbenchServices services, string sessionId)
    {
        _services = services;
        services.Store.Open(sessionId);
        _model = new ChangesModel(services.Store, sessionId);
        _state = services.Store.TranscriptState(sessionId);
        // The list's repeater holds its factory, and so these delegates, strongly and out of the
        // collector's sight: they and the rows reach this pane only weakly, or the pane (with its
        // diffs) would stay in memory after every session switch.
        var self = new WeakReference<ChangesPane>(this);
        _list = new VirtualList(_ => "file",
            kind => self.TryGetTarget(out var pane) ? pane.Create(kind) : new Border(),
            (element, row) => { if (self.TryGetTarget(out var pane)) pane.Bind(element, row); },
            r => ((ChangedFileRow)r).Key, spacing: 2);
        _list.Margin = new Thickness(6, 6, 6, 0);
        _refresh = new FrameCoalescer(Apply);
        _empty = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch, Visibility = Visibility.Collapsed };
        Content = new Grid { Children = { _list, _empty } };
        EventHandler changed = (_, _) => _refresh.Request();
        Loaded += (_, _) => { _state.EventsChanged += changed; Apply(); };
        Unloaded += (_, _) => { _state.EventsChanged -= changed; _refresh.Cancel(); };
    }

    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void Apply()
    {
        var rows = _model.Rows;
        _list.Update(rows.Cast<object>().ToList());
        _empty.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (rows.Count == 0) _empty.Content ??= Ui.EmptyState("\uE70F", ViewStrings.T("Changes_Empty"), null, Ui.PaletteOf(this));
    }

    private FrameworkElement Create(string kind)
    {
        return new ChangeRowView(this, new WeakReference<ChangesPane>(this));
    }

    private void Bind(FrameworkElement element, object row)
    {
        if (element is ChangeRowView view && row is ChangedFileRow file) view.Bind(file);
    }

    internal void Toggle(string path)
    {
        _model.Toggle(path);
        Apply();
    }

    private sealed partial class ChangeRowView : StackPanel
    {
        private readonly WeakReference<ChangesPane> _owner;
        private readonly FontIcon _chevron;
        private readonly TextBlock _name, _added, _removed;
        private readonly Button _header;
        private FrameworkElement? _diff;
        private readonly Button _undo;
        private ChangedFileRow? _row;

        public ChangeRowView(ChangesPane pane, WeakReference<ChangesPane> owner)
        {
            _owner = owner;
            var p = Ui.PaletteOf(pane);
            _chevron = Ui.Icon(Glyph.ChevronRight, D1VTypography.Chevron, p.TertiaryText);
            _name = Ui.Text("", D1VTypography.RowTitle, p.Text);
            _added = Ui.Text("", D1VTypography.Chip + 1, p.Success, D1VTypography.Medium);
            _removed = Ui.Text("", D1VTypography.Chip + 1, p.Failure, D1VTypography.Medium);
            _header = new Button
            {
                Content = Ui.Columns("12,16,*,Auto,Auto", 6, _chevron, Ui.Icon(Glyph.Document, 12, p.SecondaryText), _name, _added, _removed),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = p.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(6, 5, 8, 5),
            };
            _header.Click += (_, _) => { if (_row is { } r && _owner.TryGetTarget(out var pane)) pane.Toggle(r.Path); };
            _undo = Ui.IconButton("\uE7A7", ViewStrings.T("Review_Undo"), p, (_, _) =>
            {
                if (_row is { } row && _owner.TryGetTarget(out var target)) AsyncHandler.Run(() => target.UndoAsync(row, _undo!));
            });
            Children.Add(Ui.Columns("*,Auto", 2, _header, _undo));
            Spacing = 4;
        }

        public void Bind(ChangedFileRow row)
        {
            if (!_owner.TryGetTarget(out var pane)) return;
            if (_row?.Path != row.Path || _row?.Diff != row.Diff)
            {
                if (_diff != null) Children.Remove(_diff);
                _diff = null;
            }
            _undo.Tag = row;
            _undo.IsEnabled = !pane._services.IsDemo && !pane._undone.Contains((row.Path, row.LastSeq));
            _row = row;
            _name.Text = row.Name;
            _added.Text = "+" + row.Added;
            _removed.Text = "−" + row.Removed;
            _chevron.Glyph = row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight;
            ToolTipService.SetToolTip(_header, row.Path);
            AutomationProperties.SetName(_header, $"{row.Path}, +{row.Added} −{row.Removed}");
            if (row.IsExpanded)
            {
                _diff ??= ReviewSurface.Create(pane._services, pane._model.SessionId, row.Path, row.Diff, true);
                if (!Children.Contains(_diff)) Children.Add(_diff);
            }
            else if (_diff is not null) Children.Remove(_diff);
        }
    }
}

/// <summary>
/// The Files pane: the session folder as a lazily read tree with a filter (whole folder,
/// breadth-first), a preview of the selected file, and Open, Reveal in Explorer and Copy Path.
/// Double-click opens a file with its default app.
/// </summary>
public sealed partial class FilesPane : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly FilesBrowserModel _model;
    private readonly ContentControl _message;
    private readonly string _sessionId;
    private readonly VirtualList _list;
    private readonly TextBox _filter;
    private readonly Grid _previewHost;
    private readonly FrameCoalescer _refresh;
    private FilePreview? _shownPreview;
    private string? _shownPath;

    public FilesPane(WorkbenchServices services, string sessionId, string cwd)
    {
        _services = services;
        _sessionId = sessionId;
        _model = services.FilesCache.ModelFor(sessionId, cwd);
        var p = Ui.Palette;
        _filter = new TextBox { PlaceholderText = ViewStrings.T("Files_Filter"), Text = _model.Query };
        AutomationProperties.SetName(_filter, ViewStrings.T("Files_Filter"));
        _filter.TextChanged += (_, _) => _model.Query = _filter.Text;
        _filter.KeyDown += (_, e) => { if (e.Key == VirtualKey.Escape) { _filter.Text = ""; e.Handled = true; } };
        var refresh = Ui.IconButton(Glyph.Refresh, ViewStrings.T("Common_Refresh"), p, (_, _) => _model.Refresh());
        var bar = Ui.Columns("*,Auto", 4, _filter, refresh);
        bar.Padding = new Thickness(8, 8, 6, 6);
        // As in ChangesPane: the list's factory reaches this pane only weakly.
        var self = new WeakReference<FilesPane>(this);
        _list = new VirtualList(_ => "file",
            kind => self.TryGetTarget(out var pane) ? pane.Create(kind) : new Border(),
            (element, row) => { if (self.TryGetTarget(out var pane)) pane.Bind(element, row); },
            r => ((FileRow)r).Node.RelativePath);
        _message = new ContentControl { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        _previewHost = new Grid();
        var split = Ui.Rows("*,Auto", new Grid { Children = { _list, _message } }, _previewHost);
        Content = Ui.Rows("Auto,*", bar, split);
        _refresh = new FrameCoalescer(Apply);
        Action changed = _refresh.Request;
        Loaded += (_, _) => { _model.Changed += changed; _model.LoadRootIfNeeded(); Apply(); };
        Unloaded += (_, _) => { _model.Changed -= changed; _refresh.Cancel(); };
    }

    public FilesBrowserModel Model => _model;

    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void Apply()
    {
        IReadOnlyList<FileRow> rows = [];
        var state = "";
        if (_model.Results is { } results)
        {
            rows = results.Select(n => new FileRow(n, 0, false, _model.Selected?.RelativePath == n.RelativePath)).ToList();
            if (rows.Count == 0) state = "nomatch";
        }
        else if (_model.Query.Trim().Length > 0) state = "searching";
        else if (!_model.IsRootLoaded) state = "loading";
        else if (_model.RootFailed) state = "failed";
        else
        {
            rows = _model.VisibleRows;
            if (rows.Count == 0) state = "emptyfolder";
        }
        _list.Update(rows.Cast<object>().ToList());
        ShowMessage(state);
        UpdatePreview();
    }

    private string _shownMessage = "";

    private void ShowMessage(string state)
    {
        _message.Visibility = state.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (state == _shownMessage) return;
        _shownMessage = state;
        var p = Ui.PaletteOf(this);
        _message.Content = state switch
        {
            "" => null,
            "nomatch" => Ui.EmptyState(Glyph.Search, ViewStrings.T("Files_NoMatch"), null, p),
            "searching" or "loading" => Ui.EmptyState("", ViewStrings.T("Common_Loading"), null, p, spinner: true),
            "failed" => Ui.EmptyState(Glyph.Warning, ViewStrings.T("Files_CannotRead"), _model.Root, p),
            _ => Ui.EmptyState(Glyph.Folder, ViewStrings.T("Files_EmptyFolder"), null, p),
        };
    }

    private FrameworkElement Create(string kind) => new FileRowView(this, new WeakReference<FilesPane>(this));

    private void Bind(FrameworkElement element, object row)
    {
        if (element is FileRowView view && row is FileRow file) view.Bind(file, _model.Results is not null);
    }

    internal void Activate(FileNode node, bool open)
    {
        if (node.IsDirectory)
        {
            if (_model.Results is not null) _model.ShowInTree(node);
            else _model.Toggle(node);
            if (_model.Results is null && _filter.Text.Length > 0) _filter.Text = "";
            return;
        }
        // Scripts, installers and shortcuts the agent wrote only preview on a double-click or Enter.
        if (open && FileOpenPolicy.OnActivate(node.FullPath) == FileOpenAction.Open) _services.Launcher.Open(node.FullPath);
        else _model.Select(node);
    }

    /// <summary>The Open command: a file that would run (a script, installer, shortcut) asks first, showing its full path.</summary>
    internal async void OpenFile(FileNode node)
    {
        try
        {
            if (FileOpenPolicy.OnOpenCommand(node.FullPath) == FileOpenAction.Confirm)
            {
                if (XamlRoot is null) return;
                var dialog = new ContentDialog
                {
                    Title = ViewStrings.T("Files_OpenRiskyTitle"),
                    Content = new TextBlock
                    {
                        Text = ViewStrings.TF("Files_OpenRiskyMessage", node.FullPath),
                        TextWrapping = TextWrapping.Wrap,
                        IsTextSelectionEnabled = true,
                    },
                    PrimaryButtonText = ViewStrings.T("Files_OpenAnyway"),
                    SecondaryButtonText = ViewStrings.T("Files_Reveal"),
                    CloseButtonText = ViewStrings.T("Common_Cancel"),
                    DefaultButton = ContentDialogButton.Close,
                    XamlRoot = XamlRoot,
                    RequestedTheme = ActualTheme,
                };
                switch (await D1V.Controls.UI.ShowDialogAsync(dialog))
                {
                    case ContentDialogResult.Primary: break;
                    case ContentDialogResult.Secondary: _services.Launcher.RevealInExplorer(node.FullPath); return;
                    default: return;
                }
            }
            _services.Launcher.Open(node.FullPath);
        }
        catch (Exception)
        {
            // The dialog could not show (another is open) or the shell refused: nothing was started.
        }
    }

    internal void ShowMenu(FileNode node, UIElement target, Windows.Foundation.Point? at)
    {
        var menu = new MenuFlyout();
        if (!node.IsDirectory) menu.Items.Add(Ui.MenuItem(ViewStrings.T(FileOpenPolicy.IsRisky(node.FullPath) ? "Files_OpenEllipsis" : "Files_Open"), "", () => OpenFile(node)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Files_Reveal"), Glyph.FolderOpen, () => _services.Launcher.RevealInExplorer(node.FullPath)));
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("Menu_CopyPath"), Glyph.Copy, () => Ui.CopyText(node.FullPath)));
        if (at is { } point) menu.ShowAt(target, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
        else menu.ShowAt(target as FrameworkElement);
    }

    private void UpdatePreview()
    {
        var node = _model.Selected;
        var preview = _model.Preview;
        if (node is null || preview is null)
        {
            _previewHost.Children.Clear();
            _shownPreview = null;
            _shownPath = null;
            return;
        }
        if (ReferenceEquals(preview, _shownPreview) && node.FullPath == _shownPath) return;
        _shownPreview = preview;
        _shownPath = node.FullPath;
        var p = Ui.PaletteOf(this);
        var name = Ui.Text(node.Name, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold);
        var open = Ui.IconButton("", ViewStrings.T(FileOpenPolicy.IsRisky(node.FullPath) ? "Files_OpenEllipsis" : "Files_Open"), p, (_, _) => OpenFile(node));
        var reveal = Ui.IconButton(Glyph.FolderOpen, ViewStrings.T("Files_Reveal"), p, (_, _) => _services.Launcher.RevealInExplorer(node.FullPath));
        var close = Ui.IconButton(Glyph.Close, ViewStrings.T("Files_ClosePreview"), p, (_, _) => _model.ClearSelection());
        var header = Ui.Columns("*,Auto,Auto,Auto", 2, name, open, reveal, close);
        header.Padding = new Thickness(10, 6, 6, 4);
        FrameworkElement body = preview.Kind switch
        {
            FilePreviewKind.Loading => Ui.EmptyState("", ViewStrings.T("Common_Loading"), null, p, spinner: true),
            FilePreviewKind.Text => ReviewSurface.Create(_services, _sessionId, node.FullPath, Trimmed(preview.Text ?? ""), false),
            FilePreviewKind.Image => ImageOf(preview.Image ?? []),
            FilePreviewKind.TooLarge => Ui.EmptyState(Glyph.Document, ViewStrings.TF("Files_TooLarge", FilesBrowserModel.FormatSize(preview.Size)), null, p),
            FilePreviewKind.Binary => Ui.EmptyState(Glyph.Document, ViewStrings.T("Files_NoPreview"), null, p),
            _ => Ui.EmptyState(Glyph.Warning, ViewStrings.T("Files_PreviewFailed"), preview.Error, p),
        };
        var box = Ui.Rows("Auto,*", header, body);
        box.Height = 260;
        box.BorderBrush = p.Divider;
        box.BorderThickness = new Thickness(0, 1, 0, 0);
        box.Background = p.Surface;
        _previewHost.Children.Clear();
        _previewHost.Children.Add(box);
    }

    /// <summary>The first 2,000 lines: a TextBlock with half a megabyte is slow to lay out.</summary>
    private static string Trimmed(string text)
    {
        var lines = 0;
        for (var i = 0; i < text.Length; i++)
            if (text[i] == '\n' && ++lines == 2000) return text[..i] + "\n…";
        return text;
    }

    private static FrameworkElement ImageOf(byte[] bytes)
    {
        var image = new Image { Stretch = Microsoft.UI.Xaml.Media.Stretch.Uniform, Margin = new Thickness(10) };
        var bitmap = new BitmapImage();
        image.Source = bitmap;
        _ = LoadAsync();
        return image;

        async Task LoadAsync()
        {
            try
            {
                using var stream = new InMemoryRandomAccessStream();
                using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
                {
                    writer.WriteBytes(bytes);
                    await writer.StoreAsync();
                    await writer.FlushAsync();
                    writer.DetachStream();
                }
                stream.Seek(0);
                await bitmap.SetSourceAsync(stream);
            }
            catch (Exception) { }
        }
    }

    private sealed partial class FileRowView : Grid
    {
        private readonly WeakReference<FilesPane> _ownerRef;
        private FilesPane? Owner => _ownerRef.TryGetTarget(out var pane) ? pane : null;
        private readonly Border _indent;
        private readonly FontIcon _chevron, _icon;
        private readonly TextBlock _name, _detail;
        private FileRow? _row;

        public FileRowView(FilesPane pane, WeakReference<FilesPane> owner)
        {
            _ownerRef = owner;
            var p = Ui.PaletteOf(pane);
            Height = 26;
            CornerRadius = new CornerRadius(4);
            Background = p.Transparent;
            _indent = new Border();
            _chevron = Ui.Icon(Glyph.ChevronRight, D1VTypography.Chevron, p.TertiaryText);
            _icon = Ui.Icon(Glyph.Document, 12, p.SecondaryText);
            _name = Ui.Text("", D1VTypography.Caption + 0.5, p.Text);
            _detail = Ui.Text("", D1VTypography.Chip, p.TertiaryText);
            var columns = Ui.Columns("Auto,12,16,*,Auto", 4, _indent, _chevron, _icon, _name, _detail);
            columns.Padding = new Thickness(6, 0, 8, 0);
            Children.Add(columns);
            PointerEntered += (_, _) => { if (_row?.IsSelected != true) Background = Ui.PaletteOf(this).Hover; };
            PointerExited += (_, _) => { if (_row?.IsSelected != true) Background = Ui.PaletteOf(this).Transparent; };
            Tapped += (_, _) => { if (_row is { } r) Owner?.Activate(r.Node, open: false); };
            DoubleTapped += (_, e) => { if (_row is { Node.IsDirectory: false } r) { Owner?.Activate(r.Node, open: true); e.Handled = true; } };
            ContextRequested += (_, e) =>
            {
                if (_row is not { } r) return;
                e.Handled = true;
                Owner?.ShowMenu(r.Node, this, e.TryGetPosition(this, out var point) ? point : null);
            };
            KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter && _row is { } r) { Owner?.Activate(r.Node, open: !r.Node.IsDirectory); e.Handled = true; } };
            IsTabStop = true;
        }

        public void Bind(FileRow row, bool flat)
        {
            _row = row;
            var p = Ui.PaletteOf(this);
            _indent.Width = row.Depth * 14;
            _chevron.Visibility = row.Node.IsDirectory && !flat ? Visibility.Visible : Visibility.Collapsed;
            _chevron.Glyph = row.IsExpanded ? Glyph.ChevronDown : Glyph.ChevronRight;
            _icon.Glyph = row.Node.IsDirectory ? (row.IsExpanded ? Glyph.FolderOpen : Glyph.Folder) : FilesBrowserModel.IsImage(row.Node.Name) ? Glyph.Picture : Glyph.Document;
            _name.Text = flat ? row.Node.RelativePath : row.Node.Name;
            _name.Foreground = row.Node.IsHeavy ? p.TertiaryText : p.Text;
            _detail.Text = row.Node.Size is { } size && !row.Node.IsDirectory ? FilesBrowserModel.FormatSize(size) : "";
            Background = row.IsSelected ? p.Selected : p.Transparent;
            ToolTipService.SetToolTip(this, row.Node.FullPath);
            AutomationProperties.SetName(this, row.Node.Name);
            AutomationProperties.SetHelpText(this, row.Node.IsDirectory ? ViewStrings.T(row.IsExpanded ? "Common_Expanded" : "Common_Collapsed") : "");
        }
    }
}

/// <summary>
/// The Side Chat pane: the session's side questions (/btw), one tab each with a close button that
/// archives it, "New Side Chat", the selected one's conversation (streaming), and a follow-up field.
/// </summary>
public sealed partial class SideChatPane : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly SideChatModel _model;
    private readonly StackPanel _tabs;
    private readonly ScrollViewer _tabScroll;
    private readonly Grid _header;
    private readonly Grid _body;
    private readonly FrameCoalescer _refresh;
    private readonly Action? _onEmpty;
    /// <summary>The selected side chat in the transcript's compact form: the same rows, so its approvals
    /// can be answered here and its tool work is folded as in the main conversation.</summary>
    private ConversationTranscriptView? _conversation;
    private TextBox? _input;
    private string? _shownSide;
    /// <summary>The question field had focus (or a question was just asked): the next field shown takes focus.</summary>
    private bool _keepInputFocus;

    public SideChatPane(WorkbenchServices services, string parentId, Action? onEmpty = null)
    {
        _services = services;
        _onEmpty = onEmpty;
        _model = new SideChatModel(services.Store, parentId);
        _tabs = Ui.Row(4);
        _tabScroll = new ScrollViewer
        {
            Content = _tabs, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Disabled, Padding = new Thickness(8, 6, 8, 6),
        };
        _body = new Grid();
        _header = new Grid();
        Content = Ui.Rows("Auto,Auto,*", _tabScroll, _header, _body);
        _refresh = new FrameCoalescer(Apply);
        PropertyChangedEventHandler storeChanged = (_, e) => { if (e.PropertyName is nameof(LocalAgentStore.Sessions) or nameof(LocalAgentStore.Connection) or null) _refresh.Request(); };
        PropertyChangedEventHandler modelChanged = (_, _) => _refresh.Request();
        Loaded += (_, _) =>
        {
            services.Store.PropertyChanged += storeChanged;
            _model.PropertyChanged += modelChanged;
            // The composer's /btw and "Ask in side chat" change the shared selection.
            _model.Center.PropertyChanged += modelChanged;
            if (_model.Selected is { } s) services.Store.Open(s.Id);
            Apply();
        };
        Unloaded += (_, _) =>
        {
            services.Store.PropertyChanged -= storeChanged;
            _model.PropertyChanged -= modelChanged;
            _model.Center.PropertyChanged -= modelChanged;
            _refresh.Cancel();
        };
    }

    public SideChatModel Model => _model;

    /// <summary>"New Side Chat" from the side panel's + menu.</summary>
    public void StartNew() => _model.StartNew();

    public void FlushPending()
    {
        _refresh.Cancel();
        Apply();
    }

    private void Apply()
    {
        var p = Ui.PaletteOf(this);
        var tabs = _model.Tabs;
        // One side chat needs no tabs: its title and the two actions.
        var single = tabs.Count == 1 && !_model.IsComposing;
        _tabs.Children.Clear();
        _header.Children.Clear();
        if (single) _header.Children.Add(SingleHeader(tabs[0], p));
        else
        {
            foreach (var tab in tabs) _tabs.Children.Add(TabButton(tab, p));
            if (tabs.Count > 0) _tabs.Children.Add(Ui.IconButton(Glyph.Add, ViewStrings.T("Inspector_NewSideChat"), p, (_, _) => _model.StartNew(), 11));
        }
        _tabScroll.Visibility = tabs.Count > 0 && !single ? Visibility.Visible : Visibility.Collapsed;
        _header.Visibility = single ? Visibility.Visible : Visibility.Collapsed;

        if (_model.ShowsNewField)
        {
            CloseConversation();
            if (_shownSide != "new") ShowNewField(p);
            return;
        }
        if (_model.Selected is not { } side)
        {
            CloseConversation();
            if (InputHasFocus) _keepInputFocus = true;
            _shownSide = "asking";
            _body.Children.Clear();
            _body.Children.Add(Ui.EmptyState("", ViewStrings.T("SideChat_Asking"), null, p, spinner: true));
            return;
        }
        if (_shownSide != side.Id) ShowConversation(side.Id, p);
    }

    private void CloseConversation()
    {
        if (_conversation is not { } view) return;
        _conversation = null;
        _body.Children.Clear();
        view.Model.Dispose();
    }

    private FrameworkElement TabButton(SideChatTab tab, D1VPalette p)
    {
        var title = Ui.Text(tab.Title, D1VTypography.Chip + 1, tab.IsSelected ? p.Text : p.SecondaryText, tab.IsSelected ? D1VTypography.SemiBold : D1VTypography.Regular);
        title.MaxWidth = 140;
        var select = new Button { Content = title, Background = p.Transparent, BorderThickness = new Thickness(0), Padding = new Thickness(6, 2, 2, 3) };
        Ui.Help(select, tab.Title);
        select.Click += (_, _) => _model.Select(tab.Id);
        var close = CloseButton(tab, p, 8);
        return new Border
        {
            Child = Ui.Row(0, select, close),
            Background = tab.IsSelected ? p.Selected : p.Transparent,
            CornerRadius = new CornerRadius(6),
        };
    }

    private FrameworkElement SingleHeader(SideChatTab tab, D1VPalette p)
    {
        var title = Ui.Text(tab.Title, D1VTypography.Caption, p.SecondaryText, D1VTypography.Medium, maxLines: 1);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        title.VerticalAlignment = VerticalAlignment.Center;
        Ui.Help(title, tab.Title);
        var add = Ui.IconButton(Glyph.Add, ViewStrings.T("Inspector_NewSideChat"), p, (_, _) => _model.StartNew(), 11);
        var row = Ui.Columns("*,Auto,Auto", 4, title, add, CloseButton(tab, p, 10));
        row.Padding = new Thickness(12, 4, 8, 4);
        return row;
    }

    private Button CloseButton(SideChatTab tab, D1VPalette p, double size)
    {
        var close = Ui.IconButton(Glyph.Close, ViewStrings.TF("SideChat_CloseTab", tab.Title), p, (_, _) =>
        {
            var remaining = _model.Tabs.Count - 1;
            _model.Close(tab.Id);
            if (remaining == 0) _onEmpty?.Invoke();
        }, size);
        // The tooltip says what closing does; the name stays "Close <title>".
        ToolTipService.SetToolTip(close, ViewStrings.T("SideChat_CloseHelp"));
        return close;
    }

    private void ShowNewField(D1VPalette p)
    {
        _keepInputFocus = false;
        _shownSide = "new";
        var input = _input = new TextBox
        {
            PlaceholderText = ViewStrings.T("SideChat_AskPlaceholder"), AcceptsReturn = false, TextWrapping = TextWrapping.Wrap, MaxHeight = 140,
        };
        AutomationProperties.SetName(input, ViewStrings.T("SideChat_Question"));
        D1V.Controls.UI.SingleLinePlaceholder(input);
        var send = Ui.IconButton(Glyph.Up, ViewStrings.T("Common_Send"), p, (_, _) => AsyncHandler.Run(AskAsync), 12);
        input.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; AsyncHandler.Run(AskAsync); } else if (e.Key == VirtualKey.Escape && _model.Sides.Count > 0) _model.CancelNew(); };
        var error = _model.Error is { } message ? Ui.Text(message, D1VTypography.Caption, p.Failure, wrap: true) : null;
        var field = Ui.Columns("*,Auto", 4, input, send);
        field.Margin = new Thickness(10);
        _body.Children.Clear();
        _body.Children.Add(Ui.Rows("*,Auto,Auto", Ui.EmptyState(Glyph.Chat, ViewStrings.T("SideChat_Intro"), null, p), error, field));
        DispatcherQueue.TryEnqueue(() => input.Focus(FocusState.Programmatic));
    }

    private async Task AskAsync()
    {
        if (_input is not { } input || !_model.CanSend(input.Text)) return;
        var question = input.Text;
        input.Text = "";
        // The field is replaced by the conversation's follow-up field: focus goes there, not to the
        // next focusable element after the removed one (the pane splitter).
        _keepInputFocus = true;
        await _model.AskAsync(question);
    }

    /// <summary>Focuses <paramref name="input"/> once it is in the tree, when the field it replaces had focus.</summary>
    private void FocusReplacement(TextBox input, bool force = false)
    {
        if (!force && !_keepInputFocus) return;
        _keepInputFocus = false;
        void Focus() => input.Focus(FocusState.Programmatic);
        if (input.XamlRoot is not null) DispatcherQueue.TryEnqueue(Focus);
        else
        {
            RoutedEventHandler? loaded = null;
            loaded = (_, _) => { input.Loaded -= loaded; Focus(); };
            input.Loaded += loaded;
        }
    }

    /// <summary>Whether the side chat's field has keyboard focus now.</summary>
    private bool InputHasFocus => _input is { FocusState: not FocusState.Unfocused };

    private void ShowConversation(string sideId, D1VPalette p)
    {
        if (InputHasFocus) _keepInputFocus = true;
        _shownSide = sideId;
        CloseConversation();
        _conversation = new ConversationTranscriptView(new ConversationViewModel(_services.Store, sideId, _model.Center, compact: true)) { TopInset = 8 };
        var input = _input = new TextBox { PlaceholderText = ViewStrings.T("SideChat_FollowUpPlaceholder"), TextWrapping = TextWrapping.Wrap, MaxHeight = 140 };
        AutomationProperties.SetName(input, ViewStrings.T("SideChat_FollowUp"));
        D1V.Controls.UI.SingleLinePlaceholder(input);
        void Send()
        {
            if (!_model.CanSend(input.Text)) return;
            _model.FollowUp(input.Text);
            input.Text = "";
        }
        input.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; Send(); } };
        var send = Ui.IconButton(Glyph.Up, ViewStrings.T("Common_Send"), p, (_, _) => Send(), 12);
        // One rounded field with the send button inside.
        input.BorderThickness = new Thickness(0);
        input.Background = p.Transparent;
        send.VerticalAlignment = VerticalAlignment.Bottom;
        var field = new Border
        {
            Child = Ui.Columns("*,Auto", 4, input, send), Margin = new Thickness(10), Padding = new Thickness(6, 3, 4, 3),
            CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1), BorderBrush = p.Divider,
        };
        _body.Children.Clear();
        _body.Children.Add(Ui.Rows("*,Auto", _conversation, field));
        FocusReplacement(input);
    }

}
