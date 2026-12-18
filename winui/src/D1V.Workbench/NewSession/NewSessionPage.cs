using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Composer;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace D1V.Workbench.NewSession;

/// <summary>
/// The New Session page: folder (recent folders, Choose Folder…, drop a folder from Explorer),
/// environment (the folder's own, a new one, or none), model, effort, permission mode (Bypass
/// asks once), worktree, the first message, and Start (Ctrl+Enter). Start is disabled with the
/// reason shown while something is missing. A first message the daemon did not take waits in
/// <see cref="NewSessionDrafts"/> for the session's composer.
/// </summary>
public sealed partial class NewSessionPage : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly NewSessionModel _model;
    private readonly DropDownButton _folderButton;
    private readonly StackPanel _environment;
    private readonly DropDownButton _modelButton, _effortButton, _presetButton;
    private readonly ToggleSwitch _worktree;
    private readonly TextBox _text;
    private readonly Button _start;
    private readonly TextBlock _blocker;
    private readonly InfoBar _error;
    private readonly InfoBar _notice;
    private readonly TextBlock _isolation;
    private readonly InfoBar _fromLink;
    private readonly D1V.Platform.Security.IUserConsentService? _consent;
    private readonly FrameCoalescer _refresh;
    private bool _updating;

    /// <param name="fromOutside">Opened from a d1v:// link, the Explorer verb, a share or the jump list (see <see cref="NewSessionModel.FromOutside"/>).</param>
    /// <param name="consent">Windows Hello, for Bypass Permissions (the same confirmation as the composer's).</param>
    public NewSessionPage(WorkbenchServices services, IWorkbenchNavigator navigator, string? folder = null, bool fromOutside = false,
        D1V.Platform.Security.IUserConsentService? consent = null)
    {
        _services = services;
        _navigator = navigator;
        _consent = consent;
        _model = new NewSessionModel(services.Store, services.Settings, services.Files, services.Entry.Cloud == CloudAvailability.Available, services.Online.IsOnline,
            fromOutside);
        if (folder is not null) _model.Request(folder);
        var p = Ui.Palette;

        // A folder from outside is shown in full and read only after the user confirms it.
        _fromLink = new InfoBar
        {
            Severity = InfoBarSeverity.Warning,
            IsClosable = false,
            Title = LinkText.BannerTitle,
            ActionButton = Ui.Button(LinkText.Confirm, (_, _) => AsyncHandler.Run(() => _model.ConfirmFolderAsync())),
        };

        var title = Ui.Text(ViewStrings.T("NewSession_Title"), D1VTypography.PageTitle, p.Text, D1VTypography.SemiBold);

        _folderButton = new DropDownButton { HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left, MinHeight = 36 };
        AutomationProperties.SetName(_folderButton, ViewStrings.T("NewSession_Folder"));
        _environment = Ui.Column(6);
        _modelButton = new DropDownButton { MinWidth = 180 };
        AutomationProperties.SetName(_modelButton, ViewStrings.T("NewSession_Model"));
        _effortButton = new DropDownButton();
        AutomationProperties.SetName(_effortButton, ViewStrings.T("NewSession_Effort"));
        _presetButton = new DropDownButton();
        AutomationProperties.SetName(_presetButton, ViewStrings.T("NewSession_Permissions"));
        _worktree = new ToggleSwitch { OnContent = ViewStrings.T("NewSession_Worktree"), OffContent = ViewStrings.T("NewSession_Worktree") };
        ToolTipService.SetToolTip(_worktree, ViewStrings.T("NewSession_WorktreeHelp"));
        _worktree.Toggled += (_, _) => { if (!_updating) { _model.Worktree = _worktree.IsOn; Update(); } };
        _isolation = Ui.Text("", D1VTypography.Caption, p.Waiting, wrap: true);

        _text = new TextBox
        {
            PlaceholderText = ViewStrings.T("NewSession_Placeholder"),
            AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 120, MaxHeight = 320,
        };
        AutomationProperties.SetName(_text, ViewStrings.T("NewSession_FirstMessage"));
        _text.TextChanged += (_, _) => { if (!_updating) { _model.Text = _text.Text; UpdateStart(); } };
        var send = new KeyboardAccelerator { Key = VirtualKey.Enter, Modifiers = VirtualKeyModifiers.Control };
        send.Invoked += (_, e) => { e.Handled = true; AsyncHandler.Run(StartAsync); };
        _text.KeyboardAccelerators.Add(send);
        // Enter starts the session and Shift+Enter adds a line, as in the Mac's New Session page
        // (ComposerTextView); a key an input method is composing with stays with it.
        _text.TextCompositionStarted += (_, _) => _composing = true;
        _text.TextCompositionEnded += (_, _) => _composing = false;
        _text.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter) return;
            var ime = _composing || e.OriginalKey == (VirtualKey)229;
            if (NewSessionKeys.Enter(Down(VirtualKey.Shift), Down(VirtualKey.Control), Down(VirtualKey.Menu), ime) != NewSessionKeyAction.Start) return;
            e.Handled = true;
            AsyncHandler.Run(StartAsync);
        };

        _start = Ui.Button(ViewStrings.T("NewSession_Start"), (_, _) => AsyncHandler.Run(StartAsync), accent: true, glyph: Glyph.Up);
        ToolTipService.SetToolTip(_start, ViewStrings.T("NewSession_StartHelp"));
        _blocker = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _error = new InfoBar { Severity = InfoBarSeverity.Error, IsClosable = true };
        _error.Closed += (_, _) => _model.Error = null;
        _notice = new InfoBar { Severity = InfoBarSeverity.Informational, IsClosable = false };

        var optionsRow = Ui.Row(8, _modelButton, _effortButton, _presetButton);
        var column = Ui.Column(14,
            title,
            _fromLink,
            Section(ViewStrings.T("NewSession_Folder"), _folderButton, p),
            Section(ViewStrings.T("NewSession_Environment"), _environment, p),
            Section(ViewStrings.T("NewSession_ModelAndPermissions"), Ui.Column(8, optionsRow, _worktree, _isolation), p),
            Section(ViewStrings.T("NewSession_FirstMessage"), _text, p),
            _error, _notice,
            Ui.Columns("*,Auto", 12, _blocker, _start));
        column.MaxWidth = 720;
        column.Padding = new Thickness(28, 24, 28, 28);
        // Left-aligned: a centred column inside the ScrollViewer was laid out off-centre and clipped (WinAppSDK 2.7).
        column.HorizontalAlignment = HorizontalAlignment.Left;
        var root = new Grid { AllowDrop = true, Background = p.Transparent };
        root.Children.Add(Ui.PageScroller(column));
        root.DragOver += OnDragOver;
        root.Drop += OnDrop;
        Content = root;

        _refresh = new FrameCoalescer(Update);
        PropertyChangedEventHandler changed = (_, _) => _refresh.Request();
        PropertyChangedEventHandler storeChanged = (_, e) =>
        {
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) && _services.Store.Connection.IsConnected && _model.Catalog is null) _ = _model.ReloadAsync();
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) or nameof(Core.Store.LocalAgentStore.Sessions)) _refresh.Request();
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.ModelCatalogs)) _model.AdoptStoreCatalog();
        };
        Action<bool> online = isOnline =>
        {
            _model.SetOnline(isOnline);
            _model.SetCloudAvailable(_services.Entry.Cloud == CloudAvailability.Available);
        };
        // Signing in or out changes what needs the cloud and the model picker's note.
        PropertyChangedEventHandler account = (_, _) =>
        {
            _model.SetCloudAvailable(_services.Entry.Cloud == CloudAvailability.Available);
            _refresh.Request();
        };
        Loaded += (_, _) =>
        {
            _services.Entry.PropertyChanged += account;
            _model.PropertyChanged += changed;
            _services.Store.PropertyChanged += storeChanged;
            _services.Online.Changed += online;
            Update();
            AsyncHandler.Run(async () =>
            {
                await _model.PrepareAsync();
                _text.Focus(FocusState.Programmatic);
            });
        };
        Unloaded += (_, _) =>
        {
            _services.Entry.PropertyChanged -= account;
            _model.PropertyChanged -= changed;
            _services.Store.PropertyChanged -= storeChanged;
            _services.Online.Changed -= online;
            _refresh.Cancel();
        };
    }

    public NewSessionModel Model => _model;

    private bool _composing;

    private static bool Down(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    /// <summary>Puts the caret in the first message.</summary>
    public void FocusMessage() => _text.Focus(FocusState.Programmatic);

    /// <summary>Switches to a folder (the sidebar's "New Session in This Folder", a dropped folder).</summary>
    public async Task ShowFolderAsync(string folder) => await _model.SelectFolderAsync(folder);

    private static FrameworkElement Section(string title, UIElement content, D1VPalette p) =>
        Ui.Column(6, Ui.SectionTitle(title, p), content);

    private void Update()
    {
        _updating = true;
        var p = Ui.PaletteOf(this);
        UpdateFolder(p);
        UpdateEnvironment(p);
        UpdateOptions(p);
        if (_text.Text != _model.Text) _text.Text = _model.Text;
        _error.Message = _model.Error ?? "";
        _error.IsOpen = _model.Error is not null;
        _notice.Message = _model.Notice ?? "";
        _notice.IsOpen = _model.Notice is not null;
        _fromLink.Message = _model.AwaitsFolderConfirmation ? LinkText.BannerMessage(_model.Folder!) : "";
        _fromLink.IsOpen = _model.AwaitsFolderConfirmation;
        _updating = false;
        UpdateStart();
    }

    private void UpdateStart()
    {
        var blocker = _model.Blocker;
        _start.IsEnabled = _model.CanStart;
        _blocker.Text = _model.AwaitsFolderConfirmation ? LinkText.ConfirmFirst
            : blocker is { Kind: not NewSessionBlockerKind.EmptyText } b ? b.Message : _model.IsLoading ? ViewStrings.T("Common_Loading") : "";
        AutomationProperties.SetHelpText(_start, _model.AwaitsFolderConfirmation ? LinkText.ConfirmFirst : blocker?.Message ?? "");
    }

    private void UpdateFolder(D1VPalette p)
    {
        var folder = _model.Folder;
        _folderButton.Content = Ui.Row(8, Ui.Icon(Glyph.Folder, 14, p.SecondaryText),
            Ui.Column(0,
                Ui.Text(folder is null ? ViewStrings.T("NewSession_ChooseFolder") : Path.GetFileName(folder.TrimEnd('\\', '/')) is { Length: > 0 } name ? name : folder, D1VTypography.RowTitle, p.Text),
                folder is null ? null : Ui.Text(folder, D1VTypography.Chip + 1, p.SecondaryText)));
        var menu = new MenuFlyout();
        foreach (var recent in _model.Recents)
        {
            var path = recent;
            var item = Ui.MenuItem(Path.GetFileName(path.TrimEnd('\\', '/')) + "  —  " + path, Glyph.Folder, () => _ = _model.SelectFolderAsync(path));
            menu.Items.Add(item);
        }
        if (_model.Recents.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Ui.MenuItem(ViewStrings.T("NewSession_ChooseFolderEllipsis"), Glyph.FolderOpen, PickFolder));
        _folderButton.Flyout = menu;
    }

    private async void PickFolder()
    {
        try
        {
            if (await _services.Picker.PickFolderAsync(_navigator.WindowHandle) is { } folder) await _model.SelectFolderAsync(folder);
        }
        catch (Exception error) { AsyncHandler.Report(error); }
    }

    private void UpdateEnvironment(D1VPalette p)
    {
        _environment.Children.Clear();
        if (_model.Folder is null)
        {
            _environment.Children.Add(Ui.Text(ViewStrings.T("NewSession_EnvNeedsFolder"), D1VTypography.Caption, p.SecondaryText));
            return;
        }
        if (_model.Env is not { } env)
        {
            _environment.Children.Add(Ui.Text(_model.IsLoading ? ViewStrings.T("Common_Loading") : ViewStrings.T("NewSession_EnvUnknown"), D1VTypography.Caption, p.SecondaryText, wrap: true));
            return;
        }
        var choice = _model.EnvironmentChoice;
        var group = Ui.Column(4);
        if (_model.HasOwnEnvironment)
            group.Children.Add(Choice(EnvironmentChoice.Folder, ViewStrings.T("NewSession_EnvFolder"),
                env.IsBound ? ViewStrings.T("NewSession_EnvFolderBound") : ViewStrings.TF("NewSession_EnvFolderKeys", env.KeyNames.Count), choice, p));
        var create = Choice(EnvironmentChoice.CreateNew, ViewStrings.T("NewSession_EnvNew"), ViewStrings.T("NewSession_EnvNewDetail"), choice, p);
        var gate = _model.NewEnvironmentGate;
        if (OnlineGates.IsBlocked(gate))
        {
            create.IsEnabled = false;
            create.Opacity = OnlineGates.DimmedOpacity;
            ToolTipService.SetToolTip(create, OnlineGates.Message(gate));
            group.Children.Add(Ui.Row(6, create, Ui.Help(Ui.Icon(gate == OnlineGate.Offline ? "" : "", 12, p.TertiaryText), OnlineGates.Message(gate) ?? "")));
        }
        else group.Children.Add(create);
        group.Children.Add(Choice(EnvironmentChoice.WithoutEnvironment, ViewStrings.T("NewSession_EnvNone"), ViewStrings.T("NewSession_EnvNoneDetail"), choice, p));
        _environment.Children.Add(group);
        if (env.EnvFile && !_model.HasOwnEnvironment)
            _environment.Children.Add(Ui.Text(ViewStrings.TF("NewSession_EnvFileFound", env.KeyNames.Count), D1VTypography.Caption, p.SecondaryText, wrap: true));
        if (_model.ShowsNoEnvironmentHint)
            _environment.Children.Add(Ui.Text(ViewStrings.T("NewSession_NoEnvHint"), D1VTypography.Caption, p.Waiting, wrap: true));
    }

    private RadioButton Choice(EnvironmentChoice value, string title, string detail, EnvironmentChoice? current, D1VPalette p)
    {
        var radio = new RadioButton
        {
            GroupName = "env",
            IsChecked = current == value,
            Content = Ui.Column(0, Ui.Text(title, D1VTypography.RowTitle, p.Text), Ui.Text(detail, D1VTypography.Caption, p.SecondaryText, wrap: true)),
        };
        AutomationProperties.SetName(radio, title);
        radio.Checked += (_, _) => { if (!_updating) _model.ChooseEnvironment(value); };
        return radio;
    }

    private void UpdateOptions(D1VPalette p)
    {
        // Model
        var catalog = _model.Catalog;
        _modelButton.Content = _model.Model?.DisplayName ?? (catalog is null ? ViewStrings.T("NewSession_ModelLoading") : ViewStrings.T("NewSession_ModelNone"));
        if (_model.Provider is { } provider) ToolTipService.SetToolTip(_modelButton, provider.Name);
        var menu = new MenuFlyout();
        if (catalog is not null)
        {
            foreach (var prov in catalog.Providers)
            {
                var sub = new MenuFlyoutSubItem { Text = prov.Name, IsEnabled = prov.Available && !prov.Models.IsEmpty };
                // D1V PAI without a folder key: say why the account's models are missing (signed out, expired, offline).
                var why = !prov.Available && prov.IsPai ? _services.Entry.HostedModelsNote ?? prov.Reason : prov.Reason;
                if (!prov.Available && why is not null) ToolTipService.SetToolTip(sub, why);
                foreach (var model in prov.Models)
                {
                    var (m, pr) = (model, prov);
                    var item = new ToggleMenuFlyoutItem { Text = model.DisplayName, IsChecked = _model.Choice?.Provider == prov.Id && _model.Choice?.Model == model.Id };
                    item.Click += (_, _) => _model.PickModel(m, pr);
                    sub.Items.Add(item);
                }
                menu.Items.Add(sub);
            }
            if (!catalog.Providers.Any(pr => pr.IsPai && pr.Available) && _services.Entry.HostedModelsNote is { } note)
            {
                menu.Items.Add(new MenuFlyoutSeparator());
                menu.Items.Add(new MenuFlyoutItem { Text = note, IsEnabled = false });
            }
        }
        _modelButton.Flyout = menu;
        _modelButton.IsEnabled = catalog is not null;

        // Effort
        var supportsEffort = _model.Model?.SupportsEffort == true && _model.SupportsOptions;
        _effortButton.Visibility = supportsEffort ? Visibility.Visible : Visibility.Collapsed;
        _effortButton.Content = (_model.Choice?.Effort ?? LocalEffort.Unknown).Title();
        var efforts = new MenuFlyout();
        foreach (var effort in LocalEffortTitles.Offered)
        {
            var e = effort;
            efforts.Items.Add(new ToggleMenuFlyoutItem { Text = e.Title(), IsChecked = _model.Choice?.Effort == e });
            ((ToggleMenuFlyoutItem)efforts.Items[^1]).Click += (_, _) => _model.PickEffort(e);
        }
        _effortButton.Flyout = efforts;

        // Permission mode
        _presetButton.Content = Ui.Row(6, Ui.Icon(PresetGlyph(_model.Preset), 12, _model.Preset == LocalPermissionPreset.FullAccess ? p.Waiting : p.SecondaryText),
            new TextBlock { Text = ComposerOptions.PresetTitle(_model.Preset) });
        var presets = new MenuFlyout();
        foreach (var preset in PermissionPresets.Offered)
        {
            var value = preset;
            var item = new ToggleMenuFlyoutItem
            {
                Text = ComposerOptions.PresetTitle(value), IsChecked = _model.Preset == value,
                Icon = new FontIcon { Glyph = PresetGlyph(value), FontFamily = D1VTypography.Icons },
            };
            ToolTipService.SetToolTip(item, ComposerOptions.PresetDetail(value));
            item.Click += (_, _) => AsyncHandler.Run(() => PickPresetAsync(value));
            presets.Items.Add(item);
        }
        _presetButton.Flyout = presets;

        // Worktree
        _worktree.IsEnabled = _model.IsGitRepository && _model.SupportsOptions;
        _worktree.IsOn = _model.Worktree;
        _worktree.Visibility = _model.Folder is null ? Visibility.Collapsed : Visibility.Visible;
        if (!_model.IsGitRepository) ToolTipService.SetToolTip(_worktree, ViewStrings.T("NewSession_WorktreeNeedsGit"));

        // Isolation: another session already works in this folder.
        var shared = _model.Folder is { } folder && !_model.Worktree && _services.Store.Sessions.Any(s =>
            s.State is LocalSessionState.Running or LocalSessionState.Waiting &&
            Core.Workbench.WorkbenchPaths.FolderComparer.Equals(s.Cwd, folder));
        _isolation.Text = shared ? ViewStrings.T(_model.IsGitRepository ? "NewSession_SharedFolderWorktree" : "NewSession_SharedFolder") : "";
        _isolation.Visibility = shared ? Visibility.Visible : Visibility.Collapsed;
    }

    private static string PresetGlyph(LocalPermissionPreset preset) => preset switch
    {
        LocalPermissionPreset.ReadOnly => "",
        LocalPermissionPreset.Ask => "",
        LocalPermissionPreset.AcceptEdits => Glyph.Edit,
        LocalPermissionPreset.FullAccess => "",
        _ => "",
    };

    /// <summary>Bypass Permissions goes through the composer's confirmation: Windows Hello, or a dialog where Hello is not set up.</summary>
    private async Task PickPresetAsync(LocalPermissionPreset preset)
    {
        if (_model.PickPreset(preset)) return;
        var services = new D1V.Workbench.Composer.ComposerServices { Consent = _consent, WindowHandle = () => _navigator.WindowHandle };
        if (await D1V.Workbench.Composer.BypassConfirmation.ConfirmAsync(services, XamlRoot, ActualTheme)) _model.ConfirmBypass();
    }

    private async Task StartAsync()
    {
        if (!_model.CanStart) return;
        if (await _model.StartAsync() is { } sessionId) _navigator.ShowSession(sessionId);
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Link;
        e.DragUIOverride.Caption = ViewStrings.T("NewSession_DropFolder");
        e.Handled = true;
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.Handled = true;
        var deferral = e.GetDeferral();
        try
        {
            var items = await e.DataView.GetStorageItemsAsync();
            var folder = items.OfType<Windows.Storage.StorageFolder>().Select(f => f.Path).FirstOrDefault()
                ?? items.OfType<Windows.Storage.StorageFile>().Select(f => Path.GetDirectoryName(f.Path)).FirstOrDefault();
            if (folder is not null) await _model.SelectFolderAsync(folder);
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
