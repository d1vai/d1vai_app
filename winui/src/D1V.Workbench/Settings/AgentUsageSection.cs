using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Agents;
using D1V.Core.Protocol;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Settings;

/// <summary>
/// Settings &gt; Model Providers: the usage of each agent, with its account or a way to install it
/// and sign in, and the terminal of the sign-in in progress (AgentUsageSection, ProviderLoginTerminal).
/// </summary>
internal sealed partial class AgentUsageSection : UserControl
{
    private readonly AgentUsageCenter _center;
    private readonly Func<IAgentTerminal, FrameworkElement>? _createView;
    private readonly StackPanel _header = Ui.Column(6);
    private readonly Border _terminalHost = new() { Height = 260 };
    private readonly StackPanel _signIn;
    private readonly StackPanel _rows = Ui.Column(8);
    private IAgentTerminal? _shown;

    public AgentUsageSection(AgentUsageCenter center, Func<IAgentTerminal, FrameworkElement>? createView, UIElement? extra)
    {
        _center = center;
        _createView = createView;
        _signIn = Ui.Column(8, _header, _terminalHost);
        Content = Ui.Column(12, _signIn, _rows, extra);
        Action changed = Update;
        Loaded += (_, _) =>
        {
            _center.Changed += changed;
            Update();
        };
        Unloaded += (_, _) =>
        {
            _center.Changed -= changed;
            // The process stays with the center; only its view goes.
            Release();
        };
        ActualThemeChanged += (_, _) => Update();
        WindowReturn.Watch(this, () =>
        {
            if (_center.Login is not null) AsyncHandler.Run(() => _center.RefreshAsync());
            else AsyncHandler.Run(() => _center.RefreshIfOlderAsync(TimeSpan.FromSeconds(45)));
        });
    }

    private void Release()
    {
        (_terminalHost.Child as IDisposable)?.Dispose();
        _terminalHost.Child = null;
        _shown = null;
    }

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        UpdateSignIn(p);
        _rows.Children.Clear();
        if (_center.IsLoading) _rows.Children.Add(new ProgressRing { IsActive = true, Width = 16, Height = 16, HorizontalAlignment = HorizontalAlignment.Left });
        if (_center.Failed || (_center.Providers.Count == 0 && !_center.IsLoading))
            _rows.Children.Add(Ui.Text(ViewStrings.T("AgentUnavailable"), D1VTypography.Caption, p.SecondaryText));
        foreach (var agent in _center.Providers) _rows.Children.Add(Row(agent, p));
    }

    private void UpdateSignIn(D1VPalette p)
    {
        var terminal = _center.Terminal;
        _signIn.Visibility = terminal is null ? Visibility.Collapsed : Visibility.Visible;
        _header.Children.Clear();
        if (terminal is null || _center.Login is not { } login)
        {
            Release();
            return;
        }
        var id = login.Id();
        var name = _center.Providers.FirstOrDefault(a => a.Id == id)?.Name ?? id;
        var buttons = Ui.Row(6);
        if (terminal.HasExited)
            buttons.Children.Add(Ui.Button(ViewStrings.T(login == AgentLogin.CodeBuddy ? "Agent_InstallSignIn" : "Agent_TryAgain"),
                (_, _) => _center.SignIn(login, installing: true)));
        buttons.Children.Add(Ui.IconButton(Glyph.Close, ViewStrings.T("Usage_Close"), p, (_, _) => _center.EndSignIn()));
        _header.Children.Add(Ui.Columns("Auto,*,Auto", 8, AgentIcon.Create(id, 16),
            Ui.Text(ViewStrings.TF("Agent_SignInTo", name), D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold), buttons));
        if (_center.Repairing && !terminal.HasExited) _header.Children.Add(Note(ViewStrings.T("Agent_Repairing"), p));
        if (login == AgentLogin.Antigravity) _header.Children.Add(Note(ViewStrings.T("Usage_AgyCode"), p));
        if (login.UsesSlashLogin() && !terminal.HasExited)
            _header.Children.Add(Ui.Columns("*,Auto", 8, Note(ViewStrings.T("Agent_SlashHint"), p), Ui.Button(AgentLogins.SlashCommand, (_, _) => terminal.Send(AgentLogins.SlashCommand))));
        if (ReferenceEquals(_shown, terminal)) return;
        Release();
        _shown = terminal;
        _terminalHost.Child = _createView?.Invoke(terminal);
    }

    private static TextBlock Note(string text, D1VPalette p) => Ui.Text(text, D1VTypography.Caption, p.SecondaryText, wrap: true);

    /// <summary>Under this width the limits go under the agent's name.</summary>
    private const double NarrowRow = SettingsKit.NarrowAgentRow;
    private const double NameWidth = SettingsKit.AgentNameWidth;

    private Grid Row(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var track = p.TertiaryText is Microsoft.UI.Xaml.Media.SolidColorBrush brush ? brush.Color : Microsoft.UI.Colors.Gray;
        var title = Ui.Column(2, Ui.Text(agent.Name, D1VTypography.RowTitle, p.Text, wrap: true));
        if (agent.Windows.Length == 0) title.Children.Add(Note(AgentText.Detail(agent), p));
        else if (agent.Accounts.Length > 1) title.Children.Add(AccountPicker(agent, p));
        else title.Children.Add(Note(agent.IsStale ? ViewStrings.T("Agent_Stale")
            : AgentText.CreditsLeft(agent.Windows[0]) ?? UsageText.Account("default"), p));

        var busy = _center.Login is { } current && current.Id() == agent.Id && _center.Terminal is { HasExited: false };
        FrameworkElement value;
        if (agent.Login is { } login)
        {
            var button = Ui.Button(AgentText.SignInTitle(agent), (_, _) => _center.SignIn(login, installing: !agent.IsInstalled));
            button.IsEnabled = !busy;
            button.HorizontalAlignment = HorizontalAlignment.Right;
            AutomationProperties.SetName(button, AgentText.SignInTitle(agent) + " " + agent.Name);
            if (!agent.IsInstalled) ToolTipService.SetToolTip(button, ViewStrings.TF("Agent_RunsInstaller", login.Installer()));
            value = button;
        }
        else if (agent.IsSignedIn)
        {
            var week = agent.Week is { } used ? Note(AgentText.Week(used), p) : null;
            if (week is not null) week.HorizontalTextAlignment = TextAlignment.Right;
            Button? add = null;
            if (AgentLogins.Parse(agent.Id) is { } more)
            {
                add = Ui.Button(ViewStrings.T("Agent_AddSignIn"), (_, _) => _center.SignIn(more));
                add.IsEnabled = !busy;
                AutomationProperties.SetName(add, ViewStrings.T("Agent_AddSignIn") + " " + agent.Name);
            }
            var cell = new Grid { ColumnSpacing = 12 };
            cell.ColumnDefinitions.Add(new ColumnDefinition());
            cell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            if (week is not null)
            {
                week.VerticalAlignment = VerticalAlignment.Center;
                cell.Children.Add(week);
            }
            if (add is not null)
            {
                Grid.SetColumn(add, 1);
                cell.Children.Add(add);
            }
            value = cell;
        }
        else
        {
            var meters = Ui.Column(4);
            var tint = new Microsoft.UI.Xaml.Media.SolidColorBrush(AgentIcon.Tint(agent.Id, ActualTheme));
            foreach (var window in agent.Windows)
            {
                var name = UsageText.Window(window);
                var bar = SettingsKit.Meter(window.Fraction ?? 0, tint, p, $"{agent.Name} {name} {window.Percent}");
                var percent = Ui.Text(window.Percent, D1VTypography.Caption, p.Text);
                percent.HorizontalTextAlignment = TextAlignment.Right;
                meters.Children.Add(Ui.Columns("148,*,40", 8, Note(name, p), bar, percent));
            }
            value = meters;
        }
        return SettingsKit.AdaptiveRow(UsageRings.Gauge(agent, 38, ActualTheme, track), title, value, NameWidth, NarrowRow);
    }

    /// <summary>The account of an agent with several, as quiet as the line it stands in for.</summary>
    private Button AccountPicker(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var menu = new MenuFlyout();
        foreach (var account in agent.Accounts)
        {
            var item = new RadioMenuFlyoutItem { Text = UsageText.Account(account), IsChecked = account == agent.Account, GroupName = "account-" + agent.Id };
            item.Click += (_, _) =>
            {
                if (account != agent.Account) AsyncHandler.Run(() => _center.RefreshAsync(agent.Id, account));
            };
            menu.Items.Add(item);
        }
        var label = Note(UsageText.Account(agent.Account), p);
        label.TextWrapping = TextWrapping.NoWrap;
        label.TextTrimming = TextTrimming.CharacterEllipsis;
        label.MaxWidth = 140;
        var picker = SettingsKit.Quiet(Ui.Row(4, label, Ui.Icon("\uE70D", D1VTypography.Chevron, p.SecondaryText)), p);
        picker.Padding = new Thickness(4, 0, 4, 1);
        picker.MinHeight = 0;
        picker.Margin = new Thickness(-4, 0, 0, 0);
        picker.Flyout = menu;
        AutomationProperties.SetName(picker, ViewStrings.TF("Agent_AccountOf", agent.Name) + ", " + UsageText.Account(agent.Account));
        return picker;
    }
}
