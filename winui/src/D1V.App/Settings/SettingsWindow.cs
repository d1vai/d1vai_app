using D1V.App.Hosting;
using D1V.App.Services;
using D1V.App.Shell;
using D1V.Platform.Daemon;
using D1V.Platform.Notifications;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.SystemServices;
using D1V.Platform.Tray;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;

namespace D1V.App.Settings;

/// <summary>
/// Settings: General, Appearance, Notifications, Model Providers, Integrations, About. Changes
/// apply as they are made (no Save button), like Windows Settings.
/// </summary>
public sealed partial class SettingsWindow : Window
{
    public static readonly string[] Pages = ["account", "general", "appearance", "notifications", "providers", "integrations", "about"];

    private readonly IAppSettingsStore _settings = AppServices.Get<IAppSettingsStore>();
    private readonly NavigationView _nav;
    private readonly Grid _root;
    private readonly Grid _titleBar;

    public SettingsWindow()
    {
        Title = Loc.Get("Settings_Title");
        ExtendsContentIntoTitleBar = true;
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "D1V.ico"));

        _titleBar = new Grid { Height = 48, Padding = new Thickness(16, 0, 0, 0) };
        _titleBar.Children.Add(new TextBlock { Text = Loc.Get("Settings_Title"), VerticalAlignment = VerticalAlignment.Center, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] });

        _nav = new NavigationView
        {
            PaneDisplayMode = NavigationViewPaneDisplayMode.Left,
            IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
            IsSettingsVisible = false,
            IsPaneToggleButtonVisible = false,
            OpenPaneLength = 240,
        };
        AddItem("account", "\uE77B");
        AddItem("general", "");
        AddItem("appearance", "");
        AddItem("notifications", "");
        AddItem("providers", "");
        AddItem("integrations", "");
        AddItem("about", "");
        _nav.SelectionChanged += (_, e) => { if (e.SelectedItem is NavigationViewItem { Tag: string page }) Show(page); };

        _root = new Grid();
        _root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        _root.RowDefinitions.Add(new RowDefinition());
        _root.Children.Add(_titleBar);
        Grid.SetRow(_nav, 1);
        _root.Children.Add(_nav);
        if (Loc.IsRightToLeft) _root.FlowDirection = FlowDirection.RightToLeft;
        Content = _root;
        SetTitleBar(_titleBar);
        ApplyAppearance();
        // Back from Windows Settings: the notifications page says what changed.
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) return;
            try { _refreshNotificationStatus?.Invoke(); } catch (Exception error) { Diagnostics.Log($"notification status: {error.Message}"); }
        };
        _root.ActualThemeChanged += (_, _) =>
        {
            try
            {
                WindowChrome.StyleCaptionButtons(AppWindow, _root.ActualTheme);
                // Pages built here look some brushes up once; build the shown one again in the new theme.
                if (_nav.SelectedItem is NavigationViewItem { Tag: string page }) Show(page);
            }
            catch (Exception e) { Diagnostics.Log($"settings theme: {e.Message}"); }
        };

        FitToWorkArea();
        Navigate(null);
    }

    // The Settings window's size in DIPs: what it opens at (when the screen has room) and the least it may be dragged to.
    private const double DefaultWidth = 960, DefaultHeight = 700, SmallestWidth = 640, SmallestHeight = 480;

    /// <summary>
    /// Sizes the window for the monitor it opens on (the main window's, else its own): the default
    /// size scaled for that monitor's DPI, but never taller or wider than the work area (the screen
    /// without the taskbar), centred in it, with a minimum size that also fits.
    /// </summary>
    private void FitToWorkArea()
    {
        try
        {
            var anchor = App.Current?.MainWindow?.AppWindow.Id ?? AppWindow.Id;
            var display = DisplayArea.GetFromWindowId(anchor, DisplayAreaFallback.Nearest);
            var area = display.WorkArea;
            var workArea = new PixelRect(area.X, area.Y, area.Width, area.Height);
            var hwnd = App.Current?.MainWindow?.WindowHandle ?? WinRT.Interop.WindowNative.GetWindowHandle(this);
            var scale = Platform.Native.Win32Public.DpiForWindow(hwnd) / 96.0;
            var frame = WindowGeometry.FitToWorkArea(DefaultWidth, DefaultHeight, SmallestWidth, SmallestHeight, scale, workArea);
            AppWindow.MoveAndResize(new RectInt32(frame.X, frame.Y, frame.Width, frame.Height));
            if (AppWindow.Presenter is OverlappedPresenter presenter)
            {
                var (minWidth, minHeight) = WindowGeometry.MinimumSize(SmallestWidth, SmallestHeight, scale, workArea);
                presenter.PreferredMinimumWidth = minWidth;
                presenter.PreferredMinimumHeight = minHeight;
            }
        }
        catch (Exception e)
        {
            Diagnostics.Log($"settings window size: {e.Message}");
        }
    }

    public FrameworkElement RootElement => _root;

    public void ApplyAppearance() => WindowChrome.ApplyAppearance(this, _root, _settings.Current);

    private void AddItem(string page, string glyph)
    {
        var item = new NavigationViewItem { Content = Loc.Get("SettingsPage_" + page), Tag = page, Icon = new FontIcon { Glyph = glyph } };
        _nav.MenuItems.Add(item);
    }

    public void Navigate(string? page)
    {
        page = Pages.Contains(page ?? "", StringComparer.OrdinalIgnoreCase) ? page!.ToLowerInvariant() : "general";
        var item = _nav.MenuItems.OfType<NavigationViewItem>().First(i => (string)i.Tag == page);
        if (!ReferenceEquals(_nav.SelectedItem, item)) _nav.SelectedItem = item;
        else Show(page);
        // The keyboard starts on the page shown, not on the first row of the list.
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => item.Focus(FocusState.Programmatic));
    }

    private void Show(string page)
    {
        // The workbench's own pages (Model Providers) bring their title and scrolling.
        if (AppServices.Get<IWorkbenchHost>().CreateSettingsPage(page) is { } workbenchPage)
        {
            _nav.Content = workbenchPage;
            return;
        }
        UIElement content = page switch
        {
            "appearance" => Appearance(),
            "notifications" => Notifications(),
            "integrations" => Integrations(),
            "about" => About(),
            _ => General(),
        };
        var stack = new StackPanel { Spacing = 4, Padding = new Thickness(32, 8, 32, 32) };
        stack.Children.Add(new TextBlock { Text = Loc.Get("SettingsPage_" + page), Style = (Style)Application.Current.Resources["WorkbenchPageTitleTextStyle"], Margin = new Thickness(0, 0, 0, 16) });
        stack.Children.Add(content);
        // As wide as the window allows up to 860, not as wide as the longest line of this page.
        var column = new Grid();
        column.ColumnDefinitions.Add(new ColumnDefinition { MaxWidth = 860 });
        column.Children.Add(stack);
        _nav.Content = new ScrollViewer { Content = column, HorizontalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    // MARK: - Building blocks

    private static StackPanel Group(params UIElement[] cards)
    {
        var panel = new StackPanel { Spacing = 4 };
        foreach (var card in cards) panel.Children.Add(card);
        return panel;
    }

    private static TextBlock Section(string key) => new()
    {
        Text = Loc.Get(key), Style = (Style)Application.Current.Resources["WorkbenchSectionTextStyle"], Margin = new Thickness(0, 20, 0, 6),
    };

    /// <summary>A Windows-Settings-like card: title and description on the left, a control on the right.</summary>
    private Grid Card(string titleKey, string? descriptionKey, FrameworkElement? control, string? glyph = null)
    {
        var card = new Grid { Style = (Style)Application.Current.Resources["SettingsCardStyle"], ColumnSpacing = 16 };
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        card.ColumnDefinitions.Add(new ColumnDefinition());
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (glyph is not null) card.Children.Add(new FontIcon { Glyph = glyph, FontSize = 18, VerticalAlignment = VerticalAlignment.Center });
        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        text.Children.Add(new TextBlock { Text = Loc.Get(titleKey), TextWrapping = TextWrapping.Wrap });
        if (descriptionKey is not null)
            text.Children.Add(new TextBlock
            {
                Text = Loc.Get(descriptionKey), TextWrapping = TextWrapping.Wrap,
                Style = (Style)Application.Current.Resources["WorkbenchCaptionTextStyle"],
            });
        Grid.SetColumn(text, 1);
        card.Children.Add(text);
        if (control is not null)
        {
            control.VerticalAlignment = VerticalAlignment.Center;
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(control, Loc.Get(titleKey));
            Grid.SetColumn(control, 2);
            card.Children.Add(control);
        }
        return card;
    }

    private ToggleSwitch Toggle(Func<AppSettings, bool> get, Action<AppSettings, bool> set)
    {
        var toggle = new ToggleSwitch { IsOn = get(_settings.Current), OnContent = Loc.Get("Common_On"), OffContent = Loc.Get("Common_Off"), MinWidth = 0 };
        toggle.Toggled += (_, _) => _settings.Update(s => set(s, toggle.IsOn));
        return toggle;
    }

    private ComboBox Choice<T>(IEnumerable<(T Value, string Key)> options, T current, Action<T> set)
    {
        var combo = new ComboBox { MinWidth = 200 };
        foreach (var (value, key) in options)
        {
            var item = new ComboBoxItem { Content = Loc.Get(key), Tag = value };
            combo.Items.Add(item);
            if (EqualityComparer<T>.Default.Equals(value, current)) combo.SelectedItem = item;
        }
        combo.SelectionChanged += (_, _) => { if (combo.SelectedItem is ComboBoxItem { Tag: T value }) set(value); };
        return combo;
    }

    private static Button LinkButton(string key, Action action)
    {
        var button = new Button { Content = Loc.Get(key) };
        button.Click += (_, _) => action();
        return button;
    }

    /// <summary>A button whose work is asynchronous: a failure is reported, not thrown into the dispatcher.</summary>
    private static Button LinkButton(string key, Func<Task> action)
    {
        var button = new Button { Content = Loc.Get(key) };
        button.Click += (_, _) => D1V.Controls.AsyncHandler.Run(action);
        return button;
    }

    // MARK: - Pages

    private UIElement General()
    {
        var language = Choice(new[] { ("", "Language_System"), ("en-US", "Language_English"), ("zh-Hans", "Language_Chinese") },
            _settings.Current.Language, value => _settings.Update(s => s.Language = value));
        var restartNote = new InfoBar { IsOpen = false, Severity = InfoBarSeverity.Informational, Message = Loc.Get("Language_RestartNote"), IsClosable = true };
        language.SelectionChanged += (_, _) => restartNote.IsOpen = true;

        var shell = new TextBox { MinWidth = 240, PlaceholderText = Loc.Get("Terminal_ShellAuto"), Text = _settings.Current.TerminalShell ?? "" };
        shell.LostFocus += (_, _) =>
        {
            var value = string.IsNullOrWhiteSpace(shell.Text) ? null : shell.Text.Trim();
            // The shell the user typed here is approved (sealed); one written into the file by anything else is not used.
            var secrets = AppServices.Get<D1V.Platform.Security.ISecretStore>();
            if (value is null) secrets.Delete("terminal-shell-approval");
            else secrets.Set("terminal-shell-approval", D1V.Workbench.NewSession.TerminalShellPolicy.Approve(value, AppServices.Get<D1V.Workbench.NewSession.SettingsSeal>()));
            _settings.Update(s => s.TerminalShell = value);
        };

        return Group(
            Card("Language_Title", "Language_Description", language, ""),
            restartNote,
            Card("KeepAwake_Title", "KeepAwake_Description", Toggle(s => s.KeepAwakeWhileRunning, (s, v) => s.KeepAwakeWhileRunning = v), ""),
            Section("Settings_TerminalSection"),
            Card("Terminal_ShellTitle", "Terminal_ShellDescription", shell, ""),
            Section("Settings_FoldersSection"),
            Card("FolderHints_Title", D1V.Platform.Storage.FolderAdvisor.LongPathsEnabled()
                ? "FolderHints_LongPathsOn" : "FolderHints_LongPathsOff", null, ""));
    }

    private UIElement Appearance()
    {
        var theme = Choice(new[] { (AppTheme.System, "Theme_System"), (AppTheme.Light, "Theme_Light"), (AppTheme.Dark, "Theme_Dark") },
            _settings.Current.Theme, value => _settings.Update(s => s.Theme = value));
        var backdrop = Choice(new[] { (BackdropKind.Mica, "Backdrop_Mica"), (BackdropKind.MicaAlt, "Backdrop_MicaAlt"), (BackdropKind.Acrylic, "Backdrop_Acrylic"), (BackdropKind.None, "Backdrop_None") },
            _settings.Current.Backdrop, value => _settings.Update(s => s.Backdrop = value));
        var fontSize = new NumberBox { Minimum = 8, Maximum = 32, Value = _settings.Current.TerminalFontSize, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, MinWidth = 140 };
        fontSize.ValueChanged += (_, e) => { if (!double.IsNaN(e.NewValue)) _settings.Update(s => s.TerminalFontSize = e.NewValue); };
        var font = new TextBox { Text = _settings.Current.TerminalFontFamily, MinWidth = 240 };
        font.LostFocus += (_, _) => _settings.Update(s => s.TerminalFontFamily = string.IsNullOrWhiteSpace(font.Text) ? "Cascadia Mono, Consolas" : font.Text.Trim());
        return Group(
            Card("Theme_Title", "Theme_Description", theme, ""),
            Card("Backdrop_Title", "Backdrop_Description", backdrop, ""),
            Section("Settings_TerminalSection"),
            Card("TerminalFont_Title", null, font, ""),
            Card("TerminalFontSize_Title", null, fontSize, ""));
    }

    private UIElement Notifications()
    {
        var notifications = AppServices.Notifications;
        // What Windows allows, read each time the page is shown (and when the window comes back to
        // the front, after the user changed it in Windows Settings).
        var status = new InfoBar { IsClosable = false, Margin = new Thickness(0, 0, 0, 12) };
        var openSystem = new Button { Content = Loc.Get("Notifications_OpenSystem") };
        openSystem.Click += (_, _) => AppServices.Get<IShellLauncher>().Open("ms-settings:notifications");
        var touchesSystem = AppServices.Get<D1V.Platform.Activation.LaunchOptions>().TouchesSystem;
        void UpdateStatus()
        {
            // Read whether or not this run registered, so "turned off" shows as soon as the page opens.
            var state = NotificationStatus.Decide(touchesSystem, notifications.IsRegistered, notifications.Permission);
            if (!state.IsShown) { status.IsOpen = false; return; }
            status.Title = Loc.Get(state.Kind == NotificationStatusKind.IsolatedRun ? "Notifications_IsolatedTitle" : "Notifications_OffTitle");
            status.Message = state.Kind switch
            {
                NotificationStatusKind.IsolatedRun => Loc.Get("Notifications_Isolated"),
                NotificationStatusKind.NotRegistered => Loc.Get("Notifications_NotRegistered"),
                NotificationStatusKind.TurnedOff => state.Permission switch
                {
                    NotificationPermission.DisabledForApp => Loc.Get("Notifications_OffForApp"),
                    NotificationPermission.DisabledForUser => Loc.Get("Notifications_OffForUser"),
                    _ => Loc.Get("Notifications_OffByPolicy"),
                },
                _ => Loc.Get("Notifications_Unavailable"),
            };
            status.Severity = state.Kind == NotificationStatusKind.IsolatedRun ? InfoBarSeverity.Informational : InfoBarSeverity.Warning;
            status.ActionButton = state.OffersSystemSettings ? openSystem : null;
            status.IsOpen = true;
        }
        UpdateStatus();
        _refreshNotificationStatus = UpdateStatus;
        status.Unloaded += (_, _) => { if (_refreshNotificationStatus == UpdateStatus) _refreshNotificationStatus = null; };

        var result = new TextBlock { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 4, 0, 0),
            Style = (Style)Application.Current.Resources["WorkbenchCaptionTextStyle"] };
        var test = LinkButton("Notifications_Test", () =>
        {
            // Works without any session (a fresh install has none): the toast then opens D1V.
            var catalog = AppServices.Get<IWorkbenchHost>().Catalog;
            var session = catalog.Sessions.FirstOrDefault();
            var title = session is null ? Loc.Get("Notifications_TestSession") : $"{session.Emoji} {session.Title}".Trim();
            AppServices.Get<INotificationService>().Show(new SessionNotification(session?.Id ?? "", AttentionKind.TurnFinished,
                title, Loc.Get("Toast_TurnFinished")));
            UpdateStatus();
            result.Text = notifications.LastProblem is { } problem ? Loc.Format("Notifications_TestFailed", problem) : Loc.Get("Notifications_TestSent");
            result.Visibility = Visibility.Visible;
        });
        var testColumn = new StackPanel { HorizontalAlignment = HorizontalAlignment.Right };
        testColumn.Children.Add(test);
        return Group(
            status,
            Card("Notify_TurnFinished", "Notify_TurnFinishedDescription", Toggle(s => s.NotifyTurnFinished, (s, v) => s.NotifyTurnFinished = v), ""),
            Card("Notify_NeedsApproval", "Notify_NeedsApprovalDescription", Toggle(s => s.NotifyNeedsApproval, (s, v) => s.NotifyNeedsApproval = v), ""),
            Card("Notify_OnlyInactive", "Notify_OnlyInactiveDescription", Toggle(s => s.NotifyOnlyWhenInactive, (s, v) => s.NotifyOnlyWhenInactive = v), ""),
            Section("Settings_TaskbarSection"),
            Card("Taskbar_Badge", "Taskbar_BadgeDescription", Toggle(s => s.TaskbarBadge, (s, v) => s.TaskbarBadge = v), ""),
            Card("Taskbar_Progress", "Taskbar_ProgressDescription", Toggle(s => s.TaskbarProgress, (s, v) => s.TaskbarProgress = v), ""),
            Card("Taskbar_Flash", "Taskbar_FlashDescription", Toggle(s => s.FlashOnAttention, (s, v) => s.FlashOnAttention = v), ""),
            Section("Settings_TrySection"),
            Card("Notifications_TestTitle", null, testColumn, ""),
            result,
            Card("Notifications_System", null, LinkButton("Common_Open", () => AppServices.Get<IShellLauncher>().Open("ms-settings:notifications")), ""));
    }

    private Action? _refreshNotificationStatus;

    private UIElement Integrations()
    {
        var hotkey = new TextBox { Text = _settings.Current.GlobalHotkey, MinWidth = 160 };
        var hotkeyError = new TextBlock { Foreground = WindowChrome.ThemeResource<Brush>(_root, "StatusFailureBrush"), Visibility = Visibility.Collapsed, Text = Loc.Get("Hotkey_Invalid") };
        hotkey.LostFocus += (_, _) =>
        {
            var gesture = HotkeyGesture.Parse(hotkey.Text);
            hotkeyError.Visibility = gesture is null ? Visibility.Visible : Visibility.Collapsed;
            if (gesture is not null) { hotkey.Text = gesture.ToString(); _settings.Update(s => s.GlobalHotkey = gesture.ToString()); }
        };
        var hotkeyRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        // Card names the row; the box and the switch inside it need names of their own (the switch
        // would otherwise be read as its "On"/"Off" text).
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(hotkey, Loc.Get("Hotkey_InputName"));
        hotkeyRow.Children.Add(hotkey);
        var hotkeyToggle = Toggle(s => s.GlobalHotkeyEnabled, (s, v) => s.GlobalHotkeyEnabled = v);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(hotkeyToggle, Loc.Get("Hotkey_EnabledName"));
        hotkeyRow.Children.Add(hotkeyToggle);

        var identity = AppServices.Get<IAppIdentity>();
        var hello = LinkButton("Bypass_Try", async () =>
        {
            var services = new D1V.Workbench.Composer.ComposerServices
            {
                Consent = AppServices.Get<D1V.Platform.Security.IUserConsentService>(),
                WindowHandle = () => WinRT.Interop.WindowNative.GetWindowHandle(this),
            };
            var ok = await D1V.Workbench.Composer.BypassConfirmation.ConfirmAsync(services, _root.XamlRoot, _root.ActualTheme);
            await D1V.Controls.UI.ShowDialogAsync(new ContentDialog
            {
                XamlRoot = _root.XamlRoot, RequestedTheme = _root.ActualTheme, Title = Loc.Get(ok ? "Bypass_Confirmed" : "Bypass_NotConfirmed"),
                CloseButtonText = Loc.Get("Common_OK"),
            });
        });

        return Group(
            Card("Explorer_Title", identity.IsPackaged ? "Explorer_DescriptionPackaged" : "Explorer_Description",
                Toggle(s => s.ExplorerContextMenu, (s, v) => s.ExplorerContextMenu = v), ""),
            Card("Startup_Title", "Startup_Description", Toggle(s => s.StartAtLogin, (s, v) => s.StartAtLogin = v), ""),
            Card("Tray_Title", "Tray_Description", Toggle(s => s.TrayIcon, (s, v) => s.TrayIcon = v), ""),
            Card("Background_Title", "Background_Description", Toggle(s => s.KeepRunningInBackground, (s, v) => s.KeepRunningInBackground = v), ""),
            Card("Hotkey_Title", "Hotkey_Description", hotkeyRow, ""),
            hotkeyError,
            Section("Settings_SecuritySection"),
            Card("Bypass_SettingTitle", "Bypass_SettingDescription", hello, ""));
    }

    private UIElement About() => ReleaseAbout();
}
