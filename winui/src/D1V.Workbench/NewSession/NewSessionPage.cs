using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Environments;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Platform.Security;
using D1V.Workbench.Common;
using D1V.Workbench.Composer;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace D1V.Workbench.NewSession;

/// <summary>
/// The New Session page (NewSessionPage.swift and NewSessionOptionsBar.swift): a centred title, the
/// sessions' own composer (@, /, attachments, Enter or Ctrl+Enter starts), and under it the folder,
/// environment, worktree, model, effort and permission mode. Why Send is disabled shows under the
/// options. The draft is the composer's, so it survives leaving the page. A first message the daemon
/// did not take goes to the new session's composer.
/// </summary>
public sealed partial class NewSessionPage : UserControl
{
    private const double ContentWidth = 760;

    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly NewSessionModel _model;
    private readonly ConversationComposerView _composer;
    private readonly IUserConsentService? _consent;
    private readonly FrameCoalescer _refresh;
    private readonly TextBlock _title;
    private readonly InfoBar _fromLink;
    private readonly Button _folder = ComposerOptionButtons.Create();
    private readonly Button _environment = ComposerOptionButtons.Create();
    private readonly ToggleButton _worktree = ComposerOptionButtons.CreateToggle();
    private readonly Button _import = ComposerOptionButtons.Create();
    private readonly Grid _worktreeHost = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Button _modelButton = ComposerOptionButtons.Create();
    private readonly Button _effort = ComposerOptionButtons.Create();
    private readonly Button _preset = ComposerOptionButtons.Create();
    private readonly Button _plan;
    private string _key = "";
    private bool _updating;

    /// <param name="fromOutside">Opened from a d1v:// link, the Explorer verb, a share or the jump list (see <see cref="NewSessionModel.FromOutside"/>).</param>
    /// <param name="consent">Windows Hello, for Bypass Permissions (the same confirmation as the composer's).</param>
    public NewSessionPage(WorkbenchServices services, IWorkbenchNavigator navigator, string? folder = null, bool fromOutside = false,
        IUserConsentService? consent = null)
    {
        _services = services;
        _navigator = navigator;
        _consent = consent;
        _model = new NewSessionModel(services.Store, services.Settings, services.Files, services.Entry.Cloud == CloudAvailability.Available,
            services.Online.IsOnline, fromOutside, services.Account is { } signedIn ? new ProjectEnvironmentApi(signedIn.Api) : null);
        _model.SetAccount(services.Entry.IsSignedIn, services.Entry.Cloud == CloudAvailability.Available);
        if (folder is not null) _model.Request(folder);

        var draft = ComposerCenter.Shared.DraftState(services.Store, _model);
        _model.AttachComposer(draft);
        _composer = new ConversationComposerView(services.Store, ComposerCenter.NewSessionDraftId, services: new ComposerServices
        {
            FilePicker = services.Picker, Drop = services.Drops, Consent = consent, WindowHandle = () => navigator.WindowHandle,
        }, draft: draft);
        _composer.DraftSend = () => (_model.CanStart, _model.AwaitsFolderConfirmation ? LinkText.ConfirmFirst
            : _model.Blocker?.Message ?? ViewStrings.T("NewSession_StartHelp"));

        // A folder from outside is shown in full and read only after the user confirms it.
        _fromLink = new InfoBar
        {
            Severity = InfoBarSeverity.Warning,
            IsClosable = false,
            Title = LinkText.BannerTitle,
            Margin = new Thickness(0, 0, 0, 8),
            ActionButton = Ui.Button(LinkText.Confirm, (_, _) => AsyncHandler.Run(() => _model.ConfirmFolderAsync())),
        };

        _title = new TextBlock
        {
            Text = ViewStrings.T("NewSession_Title"), FontSize = D1VTypography.PageTitle, FontWeight = D1VTypography.SemiBold,
            FontFamily = D1VTypography.Display, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 16),
        };
        AutomationProperties.SetHeadingLevel(_title, AutomationHeadingLevel.Level1);

        _worktree.Click += (_, _) =>
        {
            if (_updating) return;
            _model.Worktree = _worktree.IsChecked == true;
            _key = "";
            Update();
        };
        _worktreeHost.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        _worktreeHost.Children.Add(_worktree);
        _modelButton.Click += (_, _) => OpenModels();

        _plan = ComposerOptionButtons.CreatePlanChip(() =>
        {
            _model.ComposerPlan = false;
            _composer.FocusField();
        });

        var options = new WrapRow { Margin = new Thickness(2, 8, 2, 0) };
        foreach (var option in new FrameworkElement[] { _folder, _environment, _worktreeHost, _modelButton, _effort, _plan, _preset })
            options.Children.Add(option);

        _notes.Margin = new Thickness(10, 0, 10, 0);

        var column = Ui.Column(0, _title, _fromLink, _composer, options, _notes);
        column.Padding = new Thickness(24, 16, 24, 48);
        column.VerticalAlignment = VerticalAlignment.Center;
        // Left-aligned and centred by margin below: HorizontalAlignment.Center inside the ScrollViewer was
        // laid out off-centre and clipped (WinAppSDK 2.7).
        column.HorizontalAlignment = HorizontalAlignment.Left;
        var page = new Grid();
        page.Children.Add(column);
        var scroller = Ui.PageScroller(page);

        _import.Click += (_, _) => AsyncHandler.Run(() => SessionImportDialog.ShowAsync(services, navigator.ShowSession, XamlRoot, ActualTheme));
        _import.HorizontalAlignment = HorizontalAlignment.Right;
        // The text ends at the page's 24 px margin: 16 here and the button's own 8.
        _import.Margin = new Thickness(0, 8, 16, 0);

        var root = Ui.Rows("Auto,*", _import, scroller);
        root.AllowDrop = true;
        root.Background = Ui.Palette.Transparent;
        root.DragOver += OnDragOver;
        root.Drop += OnDrop;
        // A width of its own, centred like the Mac's page: sized to its content, the column grew and
        // shrank as a folder was picked or a banner appeared.
        root.SizeChanged += (_, e) =>
        {
            column.Width = Math.Min(ContentWidth + column.Padding.Left + column.Padding.Right, e.NewSize.Width);
            column.Margin = new Thickness(Math.Max(0, (e.NewSize.Width - column.Width) / 2), 0, 0, 0);
        };
        scroller.SizeChanged += (_, e) => page.MinHeight = e.NewSize.Height;
        Content = root;

        _refresh = new FrameCoalescer(Update);
        PropertyChangedEventHandler changed = (_, _) => _refresh.Request();
        Action submit = () => AsyncHandler.Run(StartAsync);
        Action bypass = () => AsyncHandler.Run(ConfirmBypassAsync);
        PropertyChangedEventHandler storeChanged = (_, e) =>
        {
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) && _services.Store.Connection.IsConnected && _model.Catalog is null) _ = _model.ReloadAsync();
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) or nameof(Core.Store.LocalAgentStore.Sessions)) _refresh.Request();
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.ModelCatalogs)) _model.AdoptStoreCatalog();
        };
        Action<bool> online = isOnline =>
        {
            _model.SetOnline(isOnline);
            _model.SetAccount(_services.Entry.IsSignedIn, _services.Entry.Cloud == CloudAvailability.Available);
        };
        // Signing in or out changes what needs the cloud and the model picker's note.
        PropertyChangedEventHandler account = (_, _) =>
        {
            _model.SetAccount(_services.Entry.IsSignedIn, _services.Entry.Cloud == CloudAvailability.Available);
            _refresh.Request();
        };
        ActualThemeChanged += (_, _) => { _key = ""; Update(); };
        Loaded += (_, _) =>
        {
            _services.Entry.PropertyChanged += account;
            _model.PropertyChanged += changed;
            _model.SubmitRequested += submit;
            _model.BypassRequested += bypass;
            _services.Store.PropertyChanged += storeChanged;
            _services.Online.Changed += online;
            // What changed while the page was not on screen: signing in happens on the entry screen, over it.
            online(_services.Online.IsOnline);
            Update();
            AsyncHandler.Run(async () =>
            {
                await _model.PrepareAsync();
                _composer.FocusField();
            });
        };
        Unloaded += (_, _) =>
        {
            _services.Entry.PropertyChanged -= account;
            _model.PropertyChanged -= changed;
            _model.SubmitRequested -= submit;
            _model.BypassRequested -= bypass;
            _services.Store.PropertyChanged -= storeChanged;
            _services.Online.Changed -= online;
            _refresh.Cancel();
        };
    }

    public NewSessionModel Model => _model;

    /// <summary>Puts the caret in the first message.</summary>
    public void FocusMessage() => _composer.FocusField();

    /// <summary>Switches to a folder (the sidebar's "New Session in This Folder", a dropped folder).</summary>
    public async Task ShowFolderAsync(string folder) => await _model.SelectFolderAsync(folder);

    private void Update()
    {
        _updating = true;
        var p = Ui.PaletteOf(this);
        _title.Foreground = p.Text;
        _fromLink.Message = _model.AwaitsFolderConfirmation ? LinkText.BannerMessage(_model.Folder!) : "";
        _fromLink.IsOpen = _model.AwaitsFolderConfirmation;
        _fromLink.Visibility = _fromLink.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        UpdateOptions(p);
        UpdateNotes(p);
        _updating = false;
        _composer.RefreshSend();
        // Asked whenever variables wait for a .env that already exists; one dialog at a time.
        if (_model.Environment.PendingMerge is not null && !_dialogOpen && IsLoaded) AsyncHandler.Run(ShowMergeAsync);
    }

    private static string FolderName(string folder) =>
        Path.GetFileName(folder.TrimEnd('\\', '/')) is { Length: > 0 } name ? name : folder;

    private void UpdateOptions(D1VPalette p)
    {
        var folder = _model.Folder;
        var readable = folder is not null && !_model.AwaitsFolderConfirmation;
        var supportsEffort = _model.Model?.SupportsEffort == true && _model.SupportsOptions;
        var catalog = _model.Catalog;
        var modelTitle = _model.Model?.DisplayName ?? (catalog is not null ? ViewStrings.T("NewSession_ModelNone")
            // Models are read per folder: without one (or before it is confirmed) nothing is loading.
            : ViewStrings.T(_model.IsLoading ? "NewSession_ModelLoading" : "NewSession_Model"));

        _worktreeHost.Visibility = readable ? Visibility.Visible : Visibility.Collapsed;
        _worktree.IsEnabled = _model.IsGitRepository && _model.SupportsOptions;
                ToolTipService.SetToolTip(_worktreeHost, ViewStrings.T(_model.IsGitRepository ? "NewSession_WorktreeHelp" : "NewSession_WorktreeNeedsGit"));

        // Rebuilding an option while its menu is open would close the menu.
        var key = string.Join("|", folder, string.Join(";", _model.Recents), readable, _model.EnvironmentChoice, _model.Env?.EnvFile, _model.Env?.ProjectId,
            _model.Env?.KeyNames.Count, _model.IsLoading, _model.NewEnvironmentGate,
            _model.Environment.Title, _model.Environment.IsBusy, _model.Environment.IsSupported, _model.Environment.Choice?.Project?.Id, modelTitle, supportsEffort, _model.Choice?.Effort, _model.Preset, _model.ComposerPlan,
            _model.SupportsOptions, _model.Worktree, _worktree.IsEnabled, ActualTheme);
        if (key == _key) return;
        _key = key;

        ComposerOptionButtons.ShowToggle(_worktree, ViewStrings.T("NewSession_Worktree"), _model.Worktree, p);
        var import = Core.Localization.L.T("Import Sessions");
        ComposerOptionButtons.Show(_import, Glyph.Download, import, import, p, chevron: false);
        AutomationProperties.SetName(_import, import);
        ToolTipService.SetToolTip(_import, null);
        ComposerOptionButtons.Show(_folder, Glyph.Folder, folder is null ? ViewStrings.T("NewSession_ChooseFolder") : FolderName(folder),
            ViewStrings.T("NewSession_Folder"), p);
        if (folder is not null) ToolTipService.SetToolTip(_folder, folder);
        _folder.Flyout = FolderMenu();

        ComposerOptionButtons.Show(_environment, "\uE753", EnvironmentTitle(), EnvironmentStrings.Environment, p,
            described: EnvironmentStrings.Environment + ": " + PlainEnvironmentTitle());
        _environment.IsEnabled = readable && !_model.Environment.IsBusy && (_model.Env is not null || !_model.Environment.IsSupported);
        _environment.Flyout = EnvironmentMenu();

        ComposerOptionButtons.Show(_modelButton, ComposerOptionButtons.ModelGlyph, modelTitle, ViewStrings.T("NewSession_Model"), p);
        if (_model.Provider is { } provider) ToolTipService.SetToolTip(_modelButton, provider.DisplayName + " · " + modelTitle);
        _modelButton.IsEnabled = readable;

        _effort.Visibility = supportsEffort ? Visibility.Visible : Visibility.Collapsed;
        var effort = _model.Choice?.Effort ?? LocalEffort.Medium;
        ComposerOptionButtons.Show(_effort, ComposerOptionButtons.EffortGlyph, effort.Title(), ViewStrings.T("NewSession_Effort"), p);
        _effort.Flyout = ComposerOptionButtons.EffortMenu(_model.Choice?.Effort, _model.PickEffort);

        ComposerOptionButtons.Show(_preset, ComposerIcons.Preset(_model.Preset), ComposerOptions.PresetTitle(_model.Preset),
            ViewStrings.T("NewSession_Permissions"), p, _model.Preset == LocalPermissionPreset.FullAccess ? p.Waiting : null);
        ComposerOptionButtons.ShowPlan(_plan, _model.ComposerPlan, p);
        _preset.Flyout = ComposerOptionButtons.PresetMenu(_model.Preset, value => AsyncHandler.Run(() => PickPresetAsync(value)),
            _model.ComposerPlan, () => _model.ComposerPlan = !_model.ComposerPlan);
    }

    private MenuFlyout FolderMenu()
    {
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft };
        foreach (var recent in _model.Recents)
        {
            var path = recent;
            var item = new ToggleMenuFlyoutItem { Text = FolderName(path), IsChecked = path == _model.Folder };
            ToolTipService.SetToolTip(item, path);
            AutomationProperties.SetHelpText(item, path);
            item.Click += (_, _) => AsyncHandler.Run(() => _model.SelectFolderAsync(path));
            menu.Items.Add(item);
        }
        if (_model.Recents.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("NewSession_ChooseFolderEllipsis"), Glyph.FolderOpen, PickFolder));
        return menu;
    }

    private async void PickFolder()
    {
        try
        {
            if (await _services.Picker.PickFolderAsync(_navigator.WindowHandle) is { } folder) await _model.SelectFolderAsync(folder);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
    }

    private void OpenModels()
    {
        ModelBrowser.Create(_model.Catalog, _model.Choice?.Provider, _model.Choice?.Model, (m, pr) =>
            {
                _model.PickModel(m, pr);
                FocusMessage();
            },
            _model.Catalog?.Providers.Any(pr => pr.IsPai && pr.Available) == true ? null : _services.Entry.HostedModelsNote,
            D1V.Core.Agents.AgentUsageCenter.For(_services.Store), _services.Online.IsOnline, _navigator.ShowSettings,
            ReadCatalogAsync).ShowAt(_modelButton);
    }

    private async Task<LocalModelsListResult?> ReadCatalogAsync()
    {
        await _model.ReloadAsync();
        return _model.Catalog;
    }

    /// <summary>Bypass Permissions goes through the composer's confirmation: Windows Hello, or a dialog where Hello is not set up.</summary>
    private async Task PickPresetAsync(LocalPermissionPreset preset)
    {
        if (!_model.PickPreset(preset)) await ConfirmBypassAsync();
        _key = "";
        _refresh.Request();
    }

    private async Task ConfirmBypassAsync()
    {
        var services = new ComposerServices { Consent = _consent, WindowHandle = () => _navigator.WindowHandle };
        if (await BypassConfirmation.ConfirmAsync(services, XamlRoot, ActualTheme)) _model.ConfirmBypass();
    }

    private async Task StartAsync() => await FollowAsync(await _model.SendAsync());

    /// <summary>Shows the session that started, or the create dialog where one has to be made first.</summary>
    private async Task FollowAsync(SendResult result)
    {
        if (result.SessionId is { } sessionId) _navigator.ShowSession(sessionId);
        else if (result.Step == SendStep.NeedsCreate) await ShowCreateAsync(startAfter: true);
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = ViewStrings.T("NewSession_Drop");
        e.Handled = true;
    }

    /// <summary>A folder picks the folder; files become attachments of the first message.</summary>
    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.Handled = true;
        var deferral = e.GetDeferral();
        try
        {
            var items = await e.DataView.GetStorageItemsAsync();
            var files = items.OfType<Windows.Storage.StorageFile>().Select(f => f.Path).Where(path => path.Length > 0).ToList();
            if (files.Count > 0) _composer.State.AddFiles(files);
            if (items.OfType<Windows.Storage.StorageFolder>().Select(f => f.Path).FirstOrDefault() is { } folder)
                await _model.SelectFolderAsync(folder);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
        finally
        {
            deferral.Complete();
        }
    }
}

/// <summary>The page's link texts (Views.resw).</summary>
internal static class LinkText
{
    public static string BannerTitle => ViewStrings.T("NewSession_FromLinkTitle");

    public static string BannerMessage(string folder) => ViewStrings.TF("NewSession_FromLinkMessage", folder);

    public static string Confirm => ViewStrings.T("NewSession_FromLinkConfirm");

    public static string ConfirmFirst => ViewStrings.T("NewSession_FromLinkConfirmFirst");
}
