using System.ComponentModel;
using D1V.Core.Localization;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Agents;
using D1V.Core.Composer;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using D1V.Workbench.NewSession;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Settings;

/// <summary>
/// The workbench's settings: Model Providers (your providers, one-click Ollama / LM Studio, a
/// server on the local network, add / edit / test / remove), defaults for new sessions (model,
/// effort, permission mode), remembered permissions (revoke), and offline behaviour.
/// The shell asks for it with the page key "providers".
/// </summary>
public sealed partial class WorkbenchSettingsPage : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly ProvidersModel _providers;
    private readonly GrantsModel _grants;
    private readonly ModelChoiceMemory _models;
    private readonly PermissionPresetMemory _presets;
    private readonly StackPanel _providerList;
    private readonly AgentUsageCenter _agents;
    private readonly ContentControl _usage = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false };
    private readonly StackPanel _grantList;
    private readonly StackPanel _defaults;
    private readonly TextBlock _offlineFooter;
    /// <summary>Whether D1V's own models are there, and why not (signed out, expired, offline).</summary>
    private readonly InfoBar _hostedModels;
    private readonly FrameCoalescer _refresh;
    private LocalModelsListResult? _catalog;
    /// <summary>Why the model list is missing (agent not running, or the load failed); null while it loads or once it is there.</summary>
    private string? _catalogError;

    public WorkbenchSettingsPage(WorkbenchServices services)
    {
        _services = services;
        _providers = new ProvidersModel(services.Store);
        _grants = new GrantsModel(services.Store);
        _models = new ModelChoiceMemory(services.Settings);
        _presets = new PermissionPresetMemory(services.Settings);
        _agents = AgentUsageCenter.For(services.Store);
        var p = Ui.Palette;

        _providerList = Ui.Column(2);
        _grantList = Ui.Column(2);
        _defaults = Ui.Column(10);
        _offlineFooter = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _hostedModels = new InfoBar { IsClosable = false, IsOpen = true, Title = "D1V PAI" };

        var addProvider = Ui.Button(ViewStrings.T("Providers_Add"), (_, _) => AsyncHandler.Run(() => EditAsync(new ProviderDraft())), glyph: Glyph.Add);
        var local = new WrapRow(
            Ui.Button("Ollama", (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(ProvidersModel.OnThisPc.First(k => k.Id == "ollama"))))),
            Ui.Button("LM Studio", (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(ProvidersModel.OnThisPc.First(k => k.Id == "lmstudio"))))),
            Ui.Button(ViewStrings.T("Providers_LanServer"), (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(null))), glyph: ""));

        var offlineToggle = new ToggleSwitch
        {
            IsOn = services.Settings.Get(NewSessionModel.OfflinePrefersLocalKey) != "false",
            OnContent = "",
            OffContent = "",
            MinWidth = 0,
        };
        AutomationProperties.SetName(offlineToggle, ViewStrings.T("Settings_OfflinePrefersLocal"));
        offlineToggle.Toggled += (_, _) => services.Settings.Set(NewSessionModel.OfflinePrefersLocalKey, offlineToggle.IsOn ? "true" : "false");

        var browser = Group(L.T("Browser"), null, p, new Conversation.BrowserConnectView { IsSettings = true, Connection = services.Store.Browser });

        var title = SettingsKit.Title(ViewStrings.T("Settings_Title"));
        title.Margin = new Thickness(0, 0, 0, SettingsKit.TitleSpacing - SettingsKit.GroupSpacing);
        var column = Ui.Column(SettingsKit.GroupSpacing,
            title,
            _hostedModels,
            Group(ViewStrings.T("AgentUsage"), ViewStrings.T("AgentDetail"), p, _usage,
                Ui.Button(ViewStrings.T("AgentRefresh"), (_, _) => AsyncHandler.Run(() => _agents.RefreshAsync()))),
            Group(ViewStrings.T("Providers_Yours"), ViewStrings.T("Providers_YoursDetail"), p, _providerList, addProvider),
            Group(ViewStrings.T("Providers_LocalAndLan"), ViewStrings.T("Providers_LocalAndLanDetail"), p, local, _offlineFooter),
            Group(ViewStrings.T("Settings_Defaults"), ViewStrings.T("Settings_DefaultsDetail"), p, _defaults),
            Group(ViewStrings.T("Grants_Title"), ViewStrings.T("Grants_Detail"), p, _grantList),
            browser,
            Group(ViewStrings.T("Settings_Offline"), ViewStrings.T("Settings_OfflineDetail"), p,
                Ui.Columns("*,Auto", 12, Ui.Text(ViewStrings.T("Settings_OfflinePrefersLocal"), D1VTypography.RowTitle, p.Text, wrap: true), offlineToggle)));
        column.Padding = SettingsKit.PagePadding;
        // The same page grid as the Settings window's pages (SettingsWindow.Show).
        Content = Ui.SettingsScroller(column, SettingsKit.PageMaxWidth);

        _refresh = new FrameCoalescer(Update);
        PropertyChangedEventHandler changed = (_, _) => _refresh.Request();
        PropertyChangedEventHandler storeChanged = (_, e) =>
        {
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) && services.Store.Connection.IsConnected && !_providers.IsLoaded) AsyncHandler.Run(ReloadAsync);
        };
        Action<bool> online = _ => _refresh.Request();
        // An older agent service has no browser connection: the group goes.
        PropertyChangedEventHandler browserChanged = (_, _) => browser.Visibility = services.Store.Browser.IsSupported ? Visibility.Visible : Visibility.Collapsed;
        Loaded += (_, _) =>
        {
            _providers.PropertyChanged += changed;
            _grants.PropertyChanged += changed;
            services.Store.PropertyChanged += storeChanged;
            services.Store.Browser.PropertyChanged += browserChanged;
            services.Online.Changed += online;
            services.Entry.PropertyChanged += changed;
            // The terminal view needs what the initializer set.
            _usage.Content ??= new AgentUsageSection(_agents, CreateTerminalView, CursorRow());
            Update();
            AsyncHandler.Run(ReloadAsync);
        };
        Unloaded += (_, _) =>
        {
            _providers.PropertyChanged -= changed;
            _grants.PropertyChanged -= changed;
            services.Store.PropertyChanged -= storeChanged;
            services.Store.Browser.PropertyChanged -= browserChanged;
            services.Online.Changed -= online;
            services.Entry.PropertyChanged -= changed;
            _refresh.Cancel();
        };
    }

    /// <summary>The view of a sign-in's terminal; the app supplies it.</summary>
    public Func<IAgentTerminal, FrameworkElement>? CreateTerminalView { get; init; }
    public Func<XamlRoot, UsageTerminalCommand, Task>? OpenUsageTerminal { get; init; }

    public ProvidersModel Providers => _providers;
    public GrantsModel Grants => _grants;

    /// <summary>Reads providers, the default catalogue and grants again.</summary>
    public async Task ReloadAsync()
    {
        await Task.WhenAll(_agents.RefreshAsync(), _providers.ReloadAsync(), _grants.ReloadAsync(), LoadCatalogAsync());
        Update();
    }

    /// <summary>Cursor is not one of the daemon's agents: only its sign-in is offered.</summary>
    private FrameworkElement? CursorRow()
    {
        if (OpenUsageTerminal is null) return null;
        var p = Ui.PaletteOf(this);
        var button = Ui.Button(ViewStrings.T("Usage_Login"), (_, _) =>
        {
            if (OpenUsageTerminal is { } open && XamlRoot is { } root)
                AsyncHandler.Run(() => open(root, UsageTerminalCommand.CursorLogin));
        });
        button.HorizontalAlignment = HorizontalAlignment.Right;
        AutomationProperties.SetName(button, ViewStrings.T("Usage_Login") + " " + ViewStrings.T("Usage_Cursor"));
        // The same columns as the agents above: the mark in the rings' place.
        var mark = new FontIcon { Glyph = "\uE756", FontSize = 14, Width = 38, Foreground = p.SecondaryText };
        return SettingsKit.AdaptiveRow(mark, Ui.Text(ViewStrings.T("Usage_Cursor"), D1VTypography.RowTitle, p.Text), button, SettingsKit.AgentNameWidth, SettingsKit.NarrowAgentRow);
    }

    private async Task LoadCatalogAsync()
    {
        // Why there is no list is kept, so the model row says so and offers Retry instead of "Loading" for ever.
        if (!_services.Store.Connection.IsConnected) { _catalogError = ViewStrings.T("Providers_AgentNotRunning"); return; }
        try
        {
            _catalog = await _services.Store.LoadCatalogAsync(null, force: true);
            _catalogError = null;
        }
        catch (Exception) { _catalog = null; _catalogError = ViewStrings.T("Settings_ModelListFailed"); }
    }

    private static FrameworkElement Group(string title, string? detail, D1VPalette p, params UIElement?[] content)
    {
        // The same card as the Settings window's rows.
        var card = SettingsKit.Surface();
        card.MinHeight = 0;
        card.Children.Add(Ui.Column(8, content));
        return Ui.Column(6, Ui.SectionTitle(title, p), detail is null ? null : Ui.Text(detail, D1VTypography.Caption, p.SecondaryText, wrap: true), card);
    }

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        UpdateProviders(p);
        UpdateDefaults(p);
        UpdateGrants(p);
        _offlineFooter.Text = _services.Online.IsOnline ? ViewStrings.T("Providers_LocalFooter") : ViewStrings.T("Providers_LocalFooterOffline");
        var models = _services.Entry.HostedModels;
        _hostedModels.Severity = models == Onboarding.HostedModels.Available ? InfoBarSeverity.Success : InfoBarSeverity.Informational;
        _hostedModels.Message = models == Onboarding.HostedModels.Available ? Onboarding.AccountStrings.T("Acct_ModelsReady") : _services.Entry.HostedModelsNote ?? "";
    }

    private void UpdateProviders(D1VPalette p)
    {
        _providerList.Children.Clear();
        if (!_providers.IsConnected && !_providers.IsLoaded)
        {
            _providerList.Children.Add(Ui.Text(ViewStrings.T("Providers_AgentNotRunning"), D1VTypography.Caption, p.SecondaryText, wrap: true));
            return;
        }
        if (!_providers.IsLoaded)
        {
            _providerList.Children.Add(Ui.Row(8, new ProgressRing { IsActive = true, Width = 14, Height = 14 }, Ui.Text(ViewStrings.T("Common_Loading"), D1VTypography.Caption, p.SecondaryText)));
            return;
        }
        if (_providers.IsUnsupported)
            _providerList.Children.Add(new InfoBar { Severity = InfoBarSeverity.Warning, IsOpen = true, IsClosable = false, Message = ViewStrings.T("Providers_Unsupported") });
        if (_providers.LoadError is { } error)
            _providerList.Children.Add(new InfoBar { Severity = InfoBarSeverity.Error, IsOpen = true, IsClosable = false, Message = error });
        if (_providers.Providers.Count == 0)
            _providerList.Children.Add(Ui.Text(ViewStrings.T("Providers_None"), D1VTypography.Caption, p.SecondaryText, wrap: true));
        foreach (var row in _providers.Providers) _providerList.Children.Add(ProviderRowView(row, p));
    }

    private FrameworkElement ProviderRowView(ProviderRow row, D1VPalette p)
    {
        var icon = Ui.Icon(row.IsLocal ? "" : row.Provider.Available ? Glyph.Globe : Glyph.Warning, 14, row.Provider.Available ? p.SecondaryText : p.Waiting);
        var chips = Ui.Row(6,
            row.IsDefault ? Ui.Chip(ViewStrings.T("Providers_DefaultBadge"), p.Accent, p.AccentSoft) : null,
            row.IsLocal ? Ui.Chip(ViewStrings.T("Providers_LocalBadge"), p.SecondaryText, p.Fill) : null);
        // The name wraps; the chips keep their own column, so a long name cannot push them out.
        var text = Ui.Column(1, Ui.Text(row.Name, D1VTypography.RowTitle, p.Text, D1VTypography.Medium, wrap: true), Ui.Text(row.Subtitle, D1VTypography.Caption, row.Provider.Available ? p.SecondaryText : p.Waiting, wrap: true));
        var edit = Ui.IconButton(Glyph.Edit, ViewStrings.TF("Providers_EditNamed", row.Name), p, (_, _) => AsyncHandler.Run(() => EditAsync(new ProviderDraft(row.Provider))));
        var remove = Ui.IconButton("\uE74D", ViewStrings.TF("Providers_RemoveNamed", row.Name), p, (_, _) => AsyncHandler.Run(() => ConfirmRemoveAsync(row)));
        icon.VerticalAlignment = VerticalAlignment.Center;
        text.VerticalAlignment = VerticalAlignment.Center;
        var grid = Ui.Columns("24,*,Auto,Auto,Auto", 8, icon, text, chips, edit, remove);
        grid.Padding = new Thickness(0, 4, 0, 4);
        grid.MinHeight = 44;
        if (row.Provider.BaseUrl is { Length: > 0 } url) ToolTipService.SetToolTip(text, url);
        AutomationProperties.SetName(grid, row.Name);
        return grid;
    }

    private async Task ConfirmRemoveAsync(ProviderRow row)
    {
        if (XamlRoot is null) return;
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = ViewStrings.TF("Providers_RemoveTitle", row.Name),
            Content = new TextBlock { Text = ViewStrings.T("Providers_RemoveMessage"), TextWrapping = TextWrapping.Wrap },
            PrimaryButtonText = ViewStrings.T("Common_Remove"),
            CloseButtonText = ViewStrings.T("Common_Cancel"),
            DefaultButton = ContentDialogButton.Close,
            RequestedTheme = ActualTheme,
        };
        if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary)
        {
            await _providers.RemoveAsync(row);
            await LoadCatalogAsync();
            Update();
        }
    }

    /// <summary>The provider editor (ProviderEditorSheet.swift) as a dialog.</summary>
    public async Task EditAsync(ProviderDraft draft)
    {
        if (XamlRoot is null) return;
        var editor = new ProviderEditor(_providers, draft);
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = draft.IsEditing ? ViewStrings.TF("Providers_EditNamed", draft.EffectiveName) : ViewStrings.T("Providers_AddTitle"),
            Content = editor,
            PrimaryButtonText = draft.IsEditing ? ViewStrings.T("Common_Save") : ViewStrings.T("Common_Add"),
            CloseButtonText = ViewStrings.T("Common_Cancel"),
            DefaultButton = ContentDialogButton.Primary,
            RequestedTheme = ActualTheme,
        };
        editor.ValidityChanged += valid => dialog.IsPrimaryButtonEnabled = valid;
        dialog.IsPrimaryButtonEnabled = editor.IsValid;
        dialog.PrimaryButtonClick += (_, args) =>
        {
            var deferral = args.GetDeferral();
            AsyncHandler.Run(async () =>
            {
                try
                {
                    var error = await editor.SaveAsync();
                    if (error is not null) args.Cancel = true;
                }
                catch (Exception)
                {
                    // The dialog stays open; the editor shows what it could.
                    args.Cancel = true;
                    throw;
                }
                finally { deferral.Complete(); }
            });
        };
        if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary)
        {
            await LoadCatalogAsync();
            Update();
        }
    }

    private void UpdateDefaults(D1VPalette p)
    {
        _defaults.Children.Clear();
        // Model
        if (_catalog is null && _catalogError is not null)
        {
            var retry = Ui.Button(ViewStrings.T("Common_Retry"), (_, _) => AsyncHandler.Run(ReloadAsync), glyph: Glyph.Refresh);
            _defaults.Children.Add(Labeled(ViewStrings.T("Settings_DefaultModel"),
                new WrapRow(Ui.Text(_catalogError, D1VTypography.Caption, p.Failure, wrap: true), retry), p));
        }
        var modelButton = new DropDownButton { MinWidth = 220, MaxWidth = 320 };
        AutomationProperties.SetName(modelButton, ViewStrings.T("Settings_DefaultModel"));
        var current = _catalog is { } catalog ? _models.InitialChoice(catalog) : null;
        var currentProvider = current is null ? null : _catalog?.Provider(current.Provider);
        var chosenModel = current is null ? ViewStrings.T(_catalog is null && _catalogError is null ? "NewSession_ModelLoading" : "NewSession_ModelNone")
            : (currentProvider?.Model(current.Model)?.DisplayName ?? current.Model) + (currentProvider is null ? "" : "  ·  " + currentProvider.DisplayName);
        modelButton.Content = new TextBlock { Text = chosenModel, TextTrimming = TextTrimming.CharacterEllipsis };
        ToolTipService.SetToolTip(modelButton, chosenModel);
        modelButton.Flyout = _catalog is null ? null : ModelBrowser.Create(_catalog, current?.Provider, current?.Model, agents: _agents, pick:
            (m, pr) => { _models.Remember(_models.Pick(m, pr, current?.Effort)); Update(); });
        modelButton.IsEnabled = _catalog is not null;
        _defaults.Children.Add(Labeled(ViewStrings.T("Settings_DefaultModel"), modelButton, p));

        // Effort
        if (current is not null && currentProvider?.Model(current.Model)?.SupportsEffort == true)
        {
            var effort = new ComboBox { ItemsSource = LocalEffortTitles.Offered.Select(e => e.Title()).ToList(), MinWidth = 140 };
            effort.SelectedIndex = Math.Max(0, LocalEffortTitles.Offered.ToList().IndexOf(current.Effort ?? LocalEffort.Medium));
            AutomationProperties.SetName(effort, ViewStrings.T("NewSession_Effort"));
            effort.SelectionChanged += (_, _) =>
            {
                if (effort.SelectedIndex >= 0) _models.Remember(current with { Effort = LocalEffortTitles.Offered[effort.SelectedIndex] });
            };
            _defaults.Children.Add(Labeled(ViewStrings.T("NewSession_Effort"), effort, p));
        }

        // Permission mode
        var presets = PermissionPresets.Offered.ToList();
        var preset = new ComboBox { ItemsSource = presets.Select(ComposerOptions.PresetTitle).ToList(), MinWidth = 180, SelectedIndex = presets.IndexOf(_presets.DefaultPreset) };
        AutomationProperties.SetName(preset, ViewStrings.T("NewSession_Permissions"));
        var updating = false;
        preset.SelectionChanged += (_, _) =>
        {
            if (updating || preset.SelectedIndex < 0) return;
            var chosen = presets[preset.SelectedIndex];
            if (!_presets.Choose(chosen, forNewSession: true).NeedsConfirmation) return;
            AsyncHandler.Run(async () =>
            {
                try
                {
                    if (await ConfirmBypassAsync()) _presets.ConfirmBypass();
                }
                finally
                {
                    updating = true;
                    preset.SelectedIndex = presets.IndexOf(_presets.DefaultPreset);
                    updating = false;
                }
            });
        };
        _defaults.Children.Add(Labeled(ViewStrings.T("Settings_DefaultPermissions"), preset, p));
    }

    /// <summary>What Bypass Permissions is confirmed with (Windows Hello, else a dialog), as in the composer.</summary>
    public Composer.ComposerServices? BypassServices { get; init; }

    private Task<bool> ConfirmBypassAsync() =>
        Composer.BypassConfirmation.ConfirmAsync(BypassServices ?? new Composer.ComposerServices(), XamlRoot, ActualTheme);

    /// <summary>
    /// A settings row: the label on the left, the control at the right edge at a common minimum width
    /// (as the Settings window's rows), so the controls of a card line up.
    /// </summary>
    private static FrameworkElement Labeled(string label, UIElement control, D1VPalette p)
    {
        if (control is FrameworkElement element)
        {
            element.MinWidth = Math.Max(element.MinWidth, 200);
            element.HorizontalAlignment = HorizontalAlignment.Right;
            element.VerticalAlignment = VerticalAlignment.Center;
        }
        var name = Ui.Text(label, D1VTypography.RowTitle, p.Text, wrap: true);
        name.VerticalAlignment = VerticalAlignment.Center;
        return Ui.Columns("*,Auto", 12, name, control);
    }

    private void UpdateGrants(D1VPalette p)
    {
        _grantList.Children.Clear();
        if (_grants.Error is { } error)
        {
            _grantList.Children.Add(Ui.Text(error, D1VTypography.Caption, p.Failure, wrap: true));
            return;
        }
        if (_grants.Grants.Count == 0)
        {
            _grantList.Children.Add(Ui.Text(ViewStrings.T(_grants.IsLoaded ? "Grants_None" : "Common_Loading"), D1VTypography.Caption, p.SecondaryText));
            return;
        }
        foreach (var row in _grants.Grants)
        {
            var text = Ui.Column(1, Ui.Text(GrantsModel.Describe(row.Grant), D1VTypography.RowTitle, p.Text, mono: true, wrap: true),
                Ui.Text(row.Scope + " · " + row.Folder, D1VTypography.Caption, p.SecondaryText, wrap: true));
            var revoke = Ui.Button(ViewStrings.T("Grants_Revoke"), (_, _) => AsyncHandler.Run(() => _grants.RevokeAsync(row)));
            AutomationProperties.SetName(revoke, ViewStrings.TF("Grants_RevokeNamed", GrantsModel.Describe(row.Grant)));
            var grid = Ui.Columns("*,Auto", 8, text, revoke);
            grid.Padding = new Thickness(4, 6, 0, 6);
            _grantList.Children.Add(grid);
        }
    }
}

/// <summary>The fields of the provider editor: address with suggestions, key, name, default toggle, protocol and models, Test Connection.</summary>
internal sealed partial class ProviderEditor : UserControl
{
    private readonly ProvidersModel _providers;
    private readonly ProviderDraft _draft;
    private readonly AutoSuggestBox _address;
    private readonly TextBlock _addressFooter;
    private readonly PasswordBox _key;
    private readonly TextBlock _keyFooter;
    private readonly TextBox _name;
    private readonly ToggleSwitch _default;
    private readonly ComboBox _protocol;
    private readonly TextBox _models;
    private readonly Button _test;
    private readonly InfoBar _testResult;
    private readonly InfoBar _error;
    private readonly ProgressRing _testing;
    private readonly TextBlock _testingText;
    /// <summary>Counts edits, so a test result for fields that changed meanwhile is not shown.</summary>
    private int _edition;

    public ProviderEditor(ProvidersModel providers, ProviderDraft draft)
    {
        _providers = providers;
        _draft = draft;
        var p = Ui.Palette;
        _name = new TextBox { Header = ViewStrings.T("Providers_Name"), Text = draft.Name };
        _name.TextChanged += (_, _) => { if (_name.Text != _draft.Name) { _draft.Name = _name.Text; _draft.NameEdited = true; } };
        _address = new AutoSuggestBox { Header = ViewStrings.T("Providers_Address"), Text = draft.Address, PlaceholderText = "https://api.example.com/v1" };
        _address.TextChanged += (sender, args) =>
        {
            var changed = _draft.Address != _address.Text;
            _draft.Address = _address.Text;
            _draft.AddressChanged();
            if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
                _address.ItemsSource = KnownProvider.Suggestions(_address.Text).Select(k => k.Name + " — " + k.BaseUrl).ToList();
            if (changed) Stale();
            Update();
        };
        _address.SuggestionChosen += (_, args) =>
        {
            var chosen = KnownProvider.Suggestions(_address.Text).FirstOrDefault(k => args.SelectedItem as string == k.Name + " — " + k.BaseUrl);
            if (chosen is not null)
            {
                _draft.Apply(chosen);
                _address.Text = _draft.Address;
                _name.Text = _draft.Name;
            }
            Update();
        };
        _addressFooter = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _key = new PasswordBox { Header = ViewStrings.T("Providers_Key") };
        _key.PasswordChanged += (_, _) => { _draft.Key = _key.Password; Stale(); Update(); };
        _keyFooter = Ui.Text("", D1VTypography.Caption, p.Failure, wrap: true);
        _default = new ToggleSwitch { Header = ViewStrings.T("Providers_UseAsDefault"), IsOn = draft.MakeDefault };
        _default.Toggled += (_, _) => _draft.MakeDefault = _default.IsOn;
        var protocols = new[] { LocalProviderProtocolChoice.Auto, LocalProviderProtocolChoice.Chat, LocalProviderProtocolChoice.Responses, LocalProviderProtocolChoice.Anthropic };
        _protocol = new ComboBox { Header = ViewStrings.T("Providers_Protocol"), HorizontalAlignment = HorizontalAlignment.Stretch, ItemsSource = protocols.Select(ProvidersModel.ProtocolTitle).ToList(), SelectedIndex = Array.IndexOf(protocols, draft.Protocol) };
        _protocol.SelectionChanged += (_, _) => { if (_protocol.SelectedIndex >= 0) { _draft.Protocol = protocols[_protocol.SelectedIndex]; Stale(); } };
        _models = new TextBox { Header = ViewStrings.T("Providers_Models"), Text = draft.ModelsText, PlaceholderText = ViewStrings.T("Providers_ModelsPlaceholder"), AcceptsReturn = false };
        _models.TextChanged += (_, _) => _draft.ModelsText = _models.Text;
        var advanced = new Expander
        {
            Header = ViewStrings.T("Providers_Advanced"),
            Content = Ui.Column(12, _protocol, _models),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        _testing = new ProgressRing { IsActive = false, Width = 16, Height = 16, Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
        _testingText = Ui.Text(ViewStrings.T("Providers_Testing"), D1VTypography.Caption, p.SecondaryText);
        _testingText.VerticalAlignment = VerticalAlignment.Center;
        _testingText.Visibility = Visibility.Collapsed;
        _testResult = new InfoBar { IsClosable = false, IsOpen = false, Visibility = Visibility.Collapsed };
        _test = Ui.Button(ViewStrings.T("Providers_Test"), (_, _) => AsyncHandler.Run(TestAsync), glyph: "\uE9D9");
        _error = new InfoBar { IsClosable = false, IsOpen = false, Visibility = Visibility.Collapsed, Severity = InfoBarSeverity.Error };
        var form = Ui.Column(12,
            Ui.Column(4, _address, _addressFooter),
            Ui.Column(4, _key, _keyFooter),
            _name, _default, advanced, new WrapRow(_test, _testing, _testingText), _testResult, _error);
        // Room for the scroll bar beside the fields.
        form.Padding = new Thickness(0, 0, 12, 0);
        Content = new ScrollViewer { Content = form, MinWidth = 420 };
        Update();
    }

    public event Action<bool>? ValidityChanged;

    public bool IsValid => _draft.Problem is null;

    private static void Show(InfoBar bar, bool shown)
    {
        bar.IsOpen = shown;
        bar.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>A result or a failure belongs to the fields it was made with.</summary>
    private void Stale()
    {
        _edition++;
        Show(_testResult, false);
        Show(_error, false);
    }

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        _key.PlaceholderText = ProvidersModel.KeyPrompt(_draft);
        _addressFooter.Text = _draft.Problem switch
        {
            ProviderDraftProblem.BadAddress => ViewStrings.T("Providers_BadAddress"),
            ProviderDraftProblem.KeyNeededForNewHost => "",
            _ when _draft.Known is { } known => ViewStrings.TF("Providers_Matches", known.Name),
            _ when _draft.IsOnLocalNetwork => ViewStrings.T("Providers_OnLan"),
            _ when _draft.IsThirdParty => ViewStrings.T("Providers_ThirdParty"),
            _ => "",
        };
        _addressFooter.Foreground = _draft.Problem is ProviderDraftProblem.BadAddress ? p.Failure : p.SecondaryText;
        // What is wrong with the key is said under the key.
        _keyFooter.Text = _draft.Problem is ProviderDraftProblem.KeyNeededForNewHost ? ViewStrings.T("Providers_KeyNeededNewHost") : "";
        foreach (var footer in new[] { _addressFooter, _keyFooter })
            footer.Visibility = footer.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (!_draft.NameEdited && _name.Text != _draft.Name) _name.Text = _draft.Name;
        ValidityChanged?.Invoke(IsValid);
    }

    private async Task TestAsync()
    {
        var edition = _edition;
        Show(_testResult, false);
        _test.IsEnabled = false;
        _testing.Visibility = _testingText.Visibility = Visibility.Visible;
        _testing.IsActive = true;
        try
        {
            var result = await _providers.TestAsync(_draft);
            if (edition != _edition) return;
            _testResult.Severity = result.Ok ? InfoBarSeverity.Success : InfoBarSeverity.Error;
            _testResult.Title = ProvidersModel.TestSummary(result);
            _testResult.Message = result.Ok && !result.Models.IsEmpty ? ProvidersModel.TestModels(result) : "";
            Show(_testResult, true);
            _testResult.StartBringIntoView();
        }
        finally
        {
            _testing.IsActive = false;
            _testing.Visibility = _testingText.Visibility = Visibility.Collapsed;
            _test.IsEnabled = true;
        }
    }

    /// <summary>Saves; null on success, else the error shown under the fields.</summary>
    public async Task<string?> SaveAsync()
    {
        Show(_error, false);
        var error = await _providers.SaveAsync(_draft);
        if (error is not null)
        {
            _error.Message = error;
            Show(_error, true);
            _error.StartBringIntoView();
        }
        return error;
    }
}
