using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Store;
using D1V.Workbench.Common;
using D1V.Workbench.Onboarding;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace D1V.Workbench.Sidebar;

/// <summary>
/// The whole sidebar for a host without its own chrome (the demo host): search, "New Session"
/// (right-click: New Session in Folder…), "Background Tasks" with the running count, the session
/// list, cloud items dimmed while unavailable, and the account row (local-only, with Sign In).
/// The shell keeps its own chrome and hosts only <see cref="SessionListView"/>.
/// </summary>
public sealed partial class SessionSidebar : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly IWorkbenchNavigator _navigator;
    private readonly SessionListView _list;
    private readonly AutoSuggestBox _search;
    private readonly TextBlock _taskBadge;
    private readonly Border _taskBadgeBorder;
    private readonly List<RequiresOnline> _gated = [];
    private readonly FrameCoalescer _counts;
    private readonly List<Button> _cloudButtons = [];

    public SessionSidebar(WorkbenchServices services, IWorkbenchNavigator navigator)
    {
        _services = services;
        _navigator = navigator;
        _list = new SessionListView(services, navigator);
        var p = Ui.Palette;

        _search = new AutoSuggestBox
        {
            PlaceholderText = ViewStrings.T("Sidebar_Search"),
            QueryIcon = new SymbolIcon(Symbol.Find),
            Margin = new Thickness(8, 8, 8, 4),
        };
        AutomationProperties.SetName(_search, ViewStrings.T("Sidebar_Search"));
        _search.TextChanged += (_, _) => _list.Query = _search.Text;
        _search.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape) { _search.Text = ""; _list.Focus(FocusState.Keyboard); e.Handled = true; }
            else if (e.Key == VirtualKey.Down) { _list.Focus(FocusState.Keyboard); e.Handled = true; }
        };
        _list.TypeToSearch += text =>
        {
            _search.Text += text;
            _search.Focus(FocusState.Keyboard);
        };

        var newSession = NavButton(Glyph.Add, ViewStrings.T("Sidebar_NewSession"), (_, _) => _navigator.ShowNewSession(null));
        var newMenu = new MenuFlyout();
        newMenu.Items.Add(Ui.MenuItem(ViewStrings.T("Sidebar_NewSessionInFolderPick"), Glyph.FolderOpen, PickFolderForNewSession));
        newMenu.Items.Add(Ui.MenuItem(D1V.Core.Localization.L.T("Import Sessions"), Glyph.Download, () => D1V.Controls.AsyncHandler.Run(() =>
            SessionImportDialog.ShowAsync(_services, _navigator.ShowSession, XamlRoot, ActualTheme))));
        newSession.ContextFlyout = newMenu;
        Ui.Help(newSession, ViewStrings.T("Sidebar_NewSessionHelp"));

        _taskBadge = Ui.Text("", D1VTypography.Chip, p.OnAccent, D1VTypography.SemiBold);
        _taskBadgeBorder = new Border
        {
            Child = _taskBadge, Background = p.Accent, CornerRadius = new CornerRadius(8), Padding = new Thickness(6, 0, 6, 1),
            VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed,
        };
        var tasks = NavButton(Glyph.Tasks, ViewStrings.T("Sidebar_BackgroundTasks"), (_, _) => _navigator.ShowBackgroundTasks(), _taskBadgeBorder);

        // Cloud pages stay clickable: their placeholder says why they are unavailable. Dimmed while blocked.
        _cloudButtons.Add(NavButton(Glyph.Apps, ViewStrings.T("Cloud_Projects"), (_, _) => _navigator.ShowCloudPage(CloudPage.Projects)));
        _cloudButtons.Add(NavButton(Glyph.Globe, ViewStrings.T("Cloud_Community"), (_, _) => _navigator.ShowCloudPage(CloudPage.Community)));
        var cloud = Ui.Column(0, _cloudButtons.ToArray());
        UpdateCloudButtons();

        var header = Ui.Column(2, _search, newSession, tasks, cloud,
            new Border { Height = 1, Background = p.Divider, Margin = new Thickness(10, 6, 10, 4) });

        var root = Ui.Rows("Auto,*,Auto", header, _list, AccountRow());
        Content = root;

        _counts = new FrameCoalescer(UpdateCounts);
        services.Store.PropertyChanged += OnStoreChanged;
        services.Online.Changed += OnOnlineChanged;
        services.Entry.PropertyChanged += OnEntryChanged;
        Loaded += (_, _) => UpdateCounts();
        Unloaded += (_, _) =>
        {
            services.Store.PropertyChanged -= OnStoreChanged;
            services.Online.Changed -= OnOnlineChanged;
            services.Entry.PropertyChanged -= OnEntryChanged;
            _counts.Cancel();
        };
    }

    public SessionListView List => _list;

    public void FocusSearch() => _search.Focus(FocusState.Keyboard);

    private void UpdateCloudButtons()
    {
        var gate = _services.Entry.Gate();
        foreach (var button in _cloudButtons)
        {
            button.Opacity = gate.IsBlocked() ? OnlineGates.DimmedOpacity : 1;
            ToolTipService.SetToolTip(button, gate.Message());
        }
    }

    private static Button NavButton(string glyph, string text, RoutedEventHandler? click, UIElement? trailing = null)
    {
        var content = Ui.Columns("20,*,Auto", 8, new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = 14 },
            new TextBlock { Text = text, FontSize = D1VTypography.RowTitle, VerticalAlignment = VerticalAlignment.Center }, trailing);
        var button = new Button
        {
            Content = content,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(6, 0, 6, 0),
            Padding = new Thickness(8, 6, 8, 6),
            BorderThickness = new Thickness(0),
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        AutomationProperties.SetName(button, text);
        if (click is not null) button.Click += click;
        return button;
    }

    private async void PickFolderForNewSession()
    {
        try
        {
            if (await _services.Picker.PickFolderAsync(_navigator.WindowHandle) is { } folder) _navigator.ShowNewSession(folder);
        }
        catch (Exception error) { D1V.Controls.AsyncHandler.Report(error); }
    }

    /// <summary>"Not signed in · Local and LAN models only" with Sign In (which needs the connection), and the plan badge.</summary>
    private FrameworkElement AccountRow()
    {
        var p = Ui.Palette;
        var signIn = new Button { Content = ViewStrings.T("Entry_SignIn"), Padding = new Thickness(10, 3, 10, 4), VerticalAlignment = VerticalAlignment.Center };
        signIn.Click += (_, _) => _services.Entry.LeaveLocalOnly();
        var gated = new RequiresOnline(signIn, () => _services.Entry.SignInGate);
        _gated.Add(gated);
        var badge = Ui.Chip(ViewStrings.T("Account_PlanLocal"), p.SecondaryText, p.Fill);
        var text = Ui.Column(1,
            Ui.Row(6, Ui.Text(ViewStrings.T("Account_NotSignedIn"), D1VTypography.Caption + 1, p.Text), badge),
            Ui.Text(ViewStrings.T("Account_LocalModelsOnly"), D1VTypography.Chip + 1, p.SecondaryText, wrap: true));
        gated.HorizontalAlignment = HorizontalAlignment.Left;
        gated.Margin = new Thickness(0, 6, 0, 0);
        text.Children.Add(gated);
        var settings = Ui.IconButton(Glyph.Settings, ViewStrings.T("Settings_Title"), p, (_, _) => _navigator.ShowSettings());
        settings.VerticalAlignment = VerticalAlignment.Top;
        var icon = Ui.Icon("\uE7F8", 16, p.SecondaryText);
        icon.VerticalAlignment = VerticalAlignment.Top;
        icon.Margin = new Thickness(0, 2, 0, 0);
        var row = Ui.Columns("28,*,Auto", 8, icon, text, settings);
        row.Padding = new Thickness(12, 10, 10, 12);
        return Ui.Column(0, new Border { Height = 1, Background = p.Divider }, row);
    }

    private void OnStoreChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(LocalAgentStore.ActiveTaskCount) or null) _counts.Request();
    }

    private void UpdateCounts()
    {
        var count = _services.Store.ActiveTaskCount;
        _taskBadge.Text = count.ToString(System.Globalization.CultureInfo.CurrentCulture);
        _taskBadgeBorder.Visibility = count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnOnlineChanged(bool online)
    {
        foreach (var gated in _gated) gated.Update();
        UpdateCloudButtons();
    }

    private void OnEntryChanged(object? sender, PropertyChangedEventArgs e)
    {
        foreach (var gated in _gated) gated.Update();
        UpdateCloudButtons();
    }
}
