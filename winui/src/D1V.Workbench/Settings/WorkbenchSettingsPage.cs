using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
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
    private readonly StackPanel _usage = Ui.Column(10);
    private bool _readingUsage;
    private readonly StackPanel _grantList;
    private readonly StackPanel _defaults;
    private readonly TextBlock _offlineFooter;
    /// <summary>Whether D1V's own models are there, and why not (signed out, expired, offline).</summary>
    private readonly InfoBar _hostedModels;
    private readonly FrameCoalescer _refresh;
    private LocalModelsListResult? _catalog;

    public WorkbenchSettingsPage(WorkbenchServices services)
    {
        _services = services;
        _providers = new ProvidersModel(services.Store);
        _grants = new GrantsModel(services.Store);
        _models = new ModelChoiceMemory(services.Settings);
        _presets = new PermissionPresetMemory(services.Settings);
        var p = Ui.Palette;

        _providerList = Ui.Column(2);
        _grantList = Ui.Column(2);
        _defaults = Ui.Column(10);
        _offlineFooter = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        _hostedModels = new InfoBar { IsClosable = false, IsOpen = true, Title = "D1V PAI" };

        var addProvider = Ui.Button(ViewStrings.T("Providers_Add"), (_, _) => AsyncHandler.Run(() => EditAsync(new ProviderDraft())), glyph: Glyph.Add);
        var local = Ui.Row(8,
            Ui.Button("Ollama", (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(ProvidersModel.OnThisPc.First(k => k.Id == "ollama"))))),
            Ui.Button("LM Studio", (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(ProvidersModel.OnThisPc.First(k => k.Id == "lmstudio"))))),
            Ui.Button(ViewStrings.T("Providers_LanServer"), (_, _) => AsyncHandler.Run(() => EditAsync(ProvidersModel.DraftFor(null))), glyph: ""));

        var offlineToggle = new ToggleSwitch
        {
            IsOn = services.Settings.Get(NewSessionModel.OfflinePrefersLocalKey) != "false",
            OnContent = ViewStrings.T("Settings_OfflinePrefersLocal"),
            OffContent = ViewStrings.T("Settings_OfflinePrefersLocal"),
        };
        offlineToggle.Toggled += (_, _) => services.Settings.Set(NewSessionModel.OfflinePrefersLocalKey, offlineToggle.IsOn ? "true" : "false");

        var column = Ui.Column(22,
            Ui.Text(ViewStrings.T("Settings_Title"), D1VTypography.PageTitle, p.Text, D1VTypography.SemiBold),
            _hostedModels,
            Group(ViewStrings.T("AgentUsage"), ViewStrings.T("AgentDetail"), p, _usage,
                Ui.Button(ViewStrings.T("AgentRefresh"), (_, _) => AsyncHandler.Run(() => RefreshUsageAsync()))),
            Group(ViewStrings.T("Providers_Yours"), ViewStrings.T("Providers_YoursDetail"), p, _providerList, addProvider),
            Group(ViewStrings.T("Providers_LocalAndLan"), ViewStrings.T("Providers_LocalAndLanDetail"), p, local, _offlineFooter),
            Group(ViewStrings.T("Settings_Defaults"), ViewStrings.T("Settings_DefaultsDetail"), p, _defaults),
            Group(ViewStrings.T("Grants_Title"), ViewStrings.T("Grants_Detail"), p, _grantList),
            Group(ViewStrings.T("Settings_Offline"), ViewStrings.T("Settings_OfflineDetail"), p, offlineToggle));
        column.MaxWidth = 760;
        column.HorizontalAlignment = HorizontalAlignment.Left;
        column.Padding = new Thickness(28, 24, 28, 28);
        Content = Ui.PageScroller(column);

        _refresh = new FrameCoalescer(Update);
        PropertyChangedEventHandler changed = (_, _) => _refresh.Request();
        PropertyChangedEventHandler storeChanged = (_, e) =>
        {
            if (e.PropertyName is nameof(Core.Store.LocalAgentStore.Connection) && services.Store.Connection.IsConnected && !_providers.IsLoaded) AsyncHandler.Run(ReloadAsync);
        };
        Action<bool> online = _ => _refresh.Request();
        Loaded += (_, _) =>
        {
            _providers.PropertyChanged += changed;
            _grants.PropertyChanged += changed;
            services.Store.PropertyChanged += storeChanged;
            services.Online.Changed += online;
            services.Entry.PropertyChanged += changed;
            Update();
            AsyncHandler.Run(ReloadAsync);
        };
        Unloaded += (_, _) =>
        {
            _providers.PropertyChanged -= changed;
            _grants.PropertyChanged -= changed;
            services.Store.PropertyChanged -= storeChanged;
            services.Online.Changed -= online;
            services.Entry.PropertyChanged -= changed;
            _refresh.Cancel();
        };
    }

    public Func<Task<LocalAgentUsage.Provider?>>? ReadAntigravityUsage { get; init; }
    public Func<LocalAgentUsage.Provider?>? CachedAntigravityUsage { get; init; }
    public Func<XamlRoot, UsageTerminalCommand, Task>? OpenUsageTerminal { get; init; }

    public ProvidersModel Providers => _providers;
    public GrantsModel Grants => _grants;

    /// <summary>Reads providers, the default catalogue and grants again.</summary>
    public async Task ReloadAsync()
    {
        await Task.WhenAll(RefreshUsageAsync(), _providers.ReloadAsync(), _grants.ReloadAsync(), LoadCatalogAsync());
        Update();
    }

    private async Task RefreshUsageAsync(string? id = null, string? account = null)
    {
        if (_readingUsage) return;
        if (!_services.Store.Connection.IsConnected)
        {
            _usage.Children.Clear();
            AddCliChannels();
            return;
        }
        _readingUsage = true;
        var p = Ui.Palette;
        _usage.Children.Clear();
        _usage.Children.Add(new ProgressRing { IsActive = true, Width = 16, Height = 16 });
        try
        {
            if (id != null && account != null) await _services.Store.SwitchAgentAccountAsync(id, account);
            var snapshot = await _services.Store.UsageAsync();
            _usage.Children.Clear();
            foreach (var row in snapshot.Providers)
            {
                var title = Ui.Column(2, Ui.Text(row.Name, D1VTypography.RowTitle, p.Text));
                if (row.Accounts.Length > 1)
                {
                    var picker = new ComboBox { ItemsSource = row.Accounts, SelectedItem = row.Account };
                    picker.SelectionChanged += (_, _) =>
                    {
                        if (picker.SelectedItem is string selected && selected != row.Account)
                            AsyncHandler.Run(() => RefreshUsageAsync(row.Id, selected));
                    };
                    title.Children.Add(picker);
                }
                else title.Children.Add(Ui.Text(ViewStrings.T("AgentDefault"), D1VTypography.Caption, p.SecondaryText));
                var values = Ui.Column(4);
                if (row.Windows.Length == 0)
                {
                    var key = row.Status switch
                    {
                        "denied" => "AgentDenied", "not_installed" => "AgentMissing",
                        "no_credentials" => "AgentAuth", _ => "AgentUnavailable"
                    };
                    values.Children.Add(Ui.Text(ViewStrings.T(key), D1VTypography.Caption, p.SecondaryText, wrap: true));
                    if (LoginCommand(row.Id) is { } command)
                        values.Children.Add(TerminalButton("Usage_Login", command));
                }
                foreach (var window in row.Windows)
                    values.Children.Add(Ui.Columns("46,*,48", 6, Ui.Text(window.Label, D1VTypography.Caption, p.SecondaryText),
                        new ProgressBar { Maximum = 100, Value = window.Used },
                        Ui.Text($"{window.Used:0}%", D1VTypography.Caption, p.Text)));
                _usage.Children.Add(Ui.Columns("180,*", 12, title, values));
            }
        }
        catch (Exception)
        {
            _usage.Children.Clear();
            _usage.Children.Add(Ui.Text(ViewStrings.T("AgentUnavailable"), D1VTypography.Caption, p.SecondaryText));
        }
        finally
        {
            AddCliChannels();
            _readingUsage = false;
        }
    }

    private void AddCliChannels()
    {
        if (OpenUsageTerminal is null) return;
        var p = Ui.PaletteOf(this);
        var metrics = Ui.Column(4);
        var refresh = new Button { Content = ViewStrings.T("Usage_CheckQuota") };
        void ShowAntigravity(LocalAgentUsage.Provider? provider)
        {
            metrics.Children.Clear();
            if (provider is null)
            {
                metrics.Children.Add(Ui.Text(ViewStrings.T("Usage_AgyUnavailable"), D1VTypography.Caption, p.SecondaryText, wrap: true));
                metrics.Children.Add(TerminalButton("Usage_Login", UsageTerminalCommand.AntigravityLogin));
                return;
            }
            foreach (var window in provider.Windows)
                metrics.Children.Add(Ui.Columns("46,*,48", 6, Ui.Text(window.Label, D1VTypography.Caption, p.SecondaryText),
                    new ProgressBar { Maximum = 100, Value = window.Used },
                    Ui.Text($"{window.Used:0}%", D1VTypography.Caption, p.Text)));
        }
        refresh.Click += (_, _) => AsyncHandler.Run(async () =>
        {
            if (ReadAntigravityUsage is not { } read) return;
            refresh.IsEnabled = false;
            try { ShowAntigravity(await read()); }
            finally { refresh.IsEnabled = true; }
        });
        ShowAntigravity(CachedAntigravityUsage?.Invoke());
        _usage.Children.Add(Ui.Columns("180,*", 12, Ui.Text(ViewStrings.T("Usage_Antigravity"), D1VTypography.RowTitle, p.Text),
            Ui.Column(4, metrics, refresh)));
        _usage.Children.Add(Ui.Columns("180,*", 12, Ui.Text(ViewStrings.T("Usage_Cursor"), D1VTypography.RowTitle, p.Text),
            TerminalButton("Usage_Login", UsageTerminalCommand.CursorLogin)));
    }

    private Button TerminalButton(string label, UsageTerminalCommand command) =>
        Ui.Button(ViewStrings.T(label) + " ↗", (_, _) =>
        {
            if (OpenUsageTerminal is { } open && XamlRoot is { } root)
                AsyncHandler.Run(async () =>
                {
                    await open(root, command);
                    if (IsLoaded) await RefreshUsageAsync();
                });
        });

    private static UsageTerminalCommand? LoginCommand(string id) => id switch
    {
        "codex" => UsageTerminalCommand.CodexLogin,
        "claude" => UsageTerminalCommand.ClaudeLogin,
        "copilot" => UsageTerminalCommand.CopilotLogin,
        "opencode" => UsageTerminalCommand.OpenCodeLogin,
        _ => null
    };

    private async Task LoadCatalogAsync()
    {
        if (!_services.Store.Connection.IsConnected) return;
        try { _catalog = await _services.Store.LoadCatalogAsync(null, force: true); }
        catch (Exception) { _catalog = null; }
    }

    private static FrameworkElement Group(string title, string? detail, D1VPalette p, params UIElement?[] content)
    {
        var body = Ui.Column(8, content);
        var card = Ui.Card(body, p);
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
        var title = Ui.Row(6, Ui.Text(row.Name, D1VTypography.RowTitle, p.Text, D1VTypography.Medium),
            row.IsDefault ? Ui.Chip(ViewStrings.T("Providers_DefaultBadge"), p.Accent, p.AccentSoft) : null,
            row.IsLocal ? Ui.Chip(ViewStrings.T("Providers_LocalBadge"), p.SecondaryText, p.Fill) : null);
        var text = Ui.Column(1, title, Ui.Text(row.Subtitle, D1VTypography.Caption, row.Provider.Available ? p.SecondaryText : p.Waiting, wrap: true));
        var edit = Ui.IconButton(Glyph.Edit, ViewStrings.TF("Providers_EditNamed", row.Name), p, (_, _) => AsyncHandler.Run(() => EditAsync(new ProviderDraft(row.Provider))));
        var remove = Ui.IconButton("\uE74D", ViewStrings.TF("Providers_RemoveNamed", row.Name), p, (_, _) => AsyncHandler.Run(() => ConfirmRemoveAsync(row)));
        var grid = Ui.Columns("24,*,Auto,Auto", 8, icon, text, edit, remove);
        grid.Padding = new Thickness(4, 6, 0, 6);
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
        var modelButton = new DropDownButton { MinWidth = 220 };
        AutomationProperties.SetName(modelButton, ViewStrings.T("Settings_DefaultModel"));
        var current = _catalog is { } catalog ? _models.InitialChoice(catalog) : null;
        var currentProvider = current is null ? null : _catalog?.Provider(current.Provider);
        modelButton.Content = current is null ? ViewStrings.T(_catalog is null ? "NewSession_ModelLoading" : "NewSession_ModelNone")
            : (currentProvider?.Model(current.Model)?.DisplayName ?? current.Model) + (currentProvider is null ? "" : "  ·  " + currentProvider.DisplayName);
        modelButton.Flyout = _catalog is null ? null : ModelBrowser.Create(_catalog, current?.Provider, current?.Model,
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

    private static FrameworkElement Labeled(string label, UIElement control, D1VPalette p)
    {
        var grid = Ui.Columns("180,*", 12, Ui.Text(label, D1VTypography.RowTitle, p.Text), control);
        return grid;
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
            var text = Ui.Column(1, Ui.Text(GrantsModel.Describe(row.Grant), D1VTypography.RowTitle, p.Text, mono: true),
                Ui.Text(row.Scope + " · " + row.Folder, D1VTypography.Caption, p.SecondaryText));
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
    private readonly TextBox _name;
    private readonly ToggleSwitch _default;
    private readonly ComboBox _protocol;
    private readonly TextBox _models;
    private readonly TextBlock _testResult;
    private readonly TextBlock _error;
    private readonly ProgressRing _testing;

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
            _draft.Address = _address.Text;
            _draft.AddressChanged();
            if (args.Reason == AutoSuggestionBoxTextChangeReason.UserInput)
                _address.ItemsSource = KnownProvider.Suggestions(_address.Text).Select(k => k.Name + " — " + k.BaseUrl).ToList();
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
        _key.PasswordChanged += (_, _) => { _draft.Key = _key.Password; Update(); };
        _default = new ToggleSwitch { Header = ViewStrings.T("Providers_UseAsDefault"), IsOn = draft.MakeDefault };
        _default.Toggled += (_, _) => _draft.MakeDefault = _default.IsOn;
        var protocols = new[] { LocalProviderProtocolChoice.Auto, LocalProviderProtocolChoice.Chat, LocalProviderProtocolChoice.Responses, LocalProviderProtocolChoice.Anthropic };
        _protocol = new ComboBox { Header = ViewStrings.T("Providers_Protocol"), ItemsSource = protocols.Select(ProvidersModel.ProtocolTitle).ToList(), SelectedIndex = Array.IndexOf(protocols, draft.Protocol) };
        _protocol.SelectionChanged += (_, _) => { if (_protocol.SelectedIndex >= 0) _draft.Protocol = protocols[_protocol.SelectedIndex]; };
        _models = new TextBox { Header = ViewStrings.T("Providers_Models"), Text = draft.ModelsText, PlaceholderText = ViewStrings.T("Providers_ModelsPlaceholder"), AcceptsReturn = false };
        _models.TextChanged += (_, _) => _draft.ModelsText = _models.Text;
        var advanced = new Expander
        {
            Header = ViewStrings.T("Providers_Advanced"),
            Content = Ui.Column(10, _protocol, _models),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        _testing = new ProgressRing { IsActive = false, Width = 14, Height = 14, Visibility = Visibility.Collapsed };
        _testResult = Ui.Text("", D1VTypography.Caption, p.SecondaryText, wrap: true);
        var test = Ui.Button(ViewStrings.T("Providers_Test"), (_, _) => AsyncHandler.Run(TestAsync), glyph: "");
        _error = Ui.Text("", D1VTypography.Caption, p.Failure, wrap: true);
        Content = new ScrollViewer
        {
            Content = Ui.Column(12, _address, _addressFooter, _key, _name, _default, advanced, Ui.Row(8, test, _testing), _testResult, _error),
            MinWidth = 420,
        };
        Update();
    }

    public event Action<bool>? ValidityChanged;

    public bool IsValid => _draft.Problem is null;

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        _key.PlaceholderText = ProvidersModel.KeyPrompt(_draft);
        _addressFooter.Text = _draft.Problem switch
        {
            ProviderDraftProblem.BadAddress => ViewStrings.T("Providers_BadAddress"),
            ProviderDraftProblem.KeyNeededForNewHost => ViewStrings.T("Providers_KeyNeededNewHost"),
            _ when _draft.Known is { } known => ViewStrings.TF("Providers_Matches", known.Name),
            _ when _draft.IsOnLocalNetwork => ViewStrings.T("Providers_OnLan"),
            _ when _draft.IsThirdParty => ViewStrings.T("Providers_ThirdParty"),
            _ => "",
        };
        _addressFooter.Foreground = _draft.Problem is ProviderDraftProblem.BadAddress or ProviderDraftProblem.KeyNeededForNewHost ? p.Waiting : p.SecondaryText;
        if (!_draft.NameEdited && _name.Text != _draft.Name) _name.Text = _draft.Name;
        ValidityChanged?.Invoke(IsValid);
    }

    private async Task TestAsync()
    {
        _testing.Visibility = Visibility.Visible;
        _testing.IsActive = true;
        _testResult.Text = ViewStrings.T("Providers_Testing");
        var result = await _providers.TestAsync(_draft);
        _testing.IsActive = false;
        _testing.Visibility = Visibility.Collapsed;
        var p = Ui.PaletteOf(this);
        _testResult.Foreground = result.Ok ? p.Success : p.Failure;
        _testResult.Text = ProvidersModel.TestSummary(result) + (result.Ok && !result.Models.IsEmpty ? "\n" + ProvidersModel.TestModels(result) : "");
    }

    /// <summary>Saves; null on success, else the error shown under the fields.</summary>
    public async Task<string?> SaveAsync()
    {
        _error.Text = "";
        var error = await _providers.SaveAsync(_draft);
        if (error is not null) _error.Text = error;
        return error;
    }
}
