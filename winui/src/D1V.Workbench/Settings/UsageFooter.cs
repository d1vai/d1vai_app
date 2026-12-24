using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Agents;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Settings;

/// <summary>
/// The sidebar's usage button: the average of the agents' limits as rings, and a card with the
/// installed agents (LocalUsageRings and LocalUsageCard in AgentUsage.swift).
/// </summary>
public sealed partial class UsageFooter : UserControl
{
    private static readonly TimeSpan Age = TimeSpan.FromSeconds(45);
    private readonly AgentUsageCenter _center;
    private readonly Button _button;
    private readonly Flyout _flyout = new() { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.TopEdgeAlignedRight };
    private readonly StackPanel _card = new() { Spacing = 12, Width = 340 };
    private readonly Action _openSettings;
    private bool _open;

    public UsageFooter(LocalAgentStore store, Action openSettings)
    {
        _center = AgentUsageCenter.For(store);
        _openSettings = openSettings;
        // Quiet at rest, like the account button beside it.
        _button = new Button { Width = 32, Height = 32, Padding = new Thickness(0), Style = (Style)Application.Current.Resources["SubtleButtonStyle"] };
        AutomationProperties.SetName(_button, ViewStrings.T("Usage_Title"));
        ToolTipService.SetToolTip(_button, ViewStrings.T("Usage_Title"));
        _flyout.Content = new ScrollViewer { Content = _card, MaxHeight = 560, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        _flyout.Opening += (_, _) =>
        {
            _open = true;
            RenderCard();
            AsyncHandler.Run(() => _center.RefreshIfOlderAsync(Age));
        };
        _flyout.Closed += (_, _) => _open = false;
        _button.Flyout = _flyout;
        Content = _button;

        System.ComponentModel.PropertyChangedEventHandler connection = (_, e) =>
        {
            if (e.PropertyName == nameof(LocalAgentStore.Connection)) AsyncHandler.Run(() => _center.RefreshIfOlderAsync(Age));
        };
        Action changed = () =>
        {
            RenderButton();
            if (_open) RenderCard();
        };
        Loaded += (_, _) =>
        {
            store.PropertyChanged += connection;
            _center.Changed += changed;
            RenderButton();
            AsyncHandler.Run(() => _center.RefreshIfOlderAsync(Age));
        };
        Unloaded += (_, _) =>
        {
            store.PropertyChanged -= connection;
            _center.Changed -= changed;
        };
        ActualThemeChanged += (_, _) => RenderButton();
        WindowReturn.Watch(this, () => AsyncHandler.Run(() => _center.RefreshIfOlderAsync(Age)));
        RenderButton();
    }

    private void RenderButton()
    {
        var p = Ui.PaletteOf(this);
        var (five, week) = UsageWindows.Average(_center.Providers);
        _button.Content = UsageRings.Create([week / 100, five / 100], Windows.UI.Color.FromArgb(255, 31, 150, 240), Track(p), 20, 2);
        AutomationProperties.SetHelpText(_button, ViewStrings.TF("Agent_Average", LocalAgentUsage.PercentText(five / 100), LocalAgentUsage.PercentText(week / 100)));
    }

    private static Windows.UI.Color Track(D1VPalette p) =>
        p.TertiaryText is Microsoft.UI.Xaml.Media.SolidColorBrush brush ? brush.Color : Microsoft.UI.Colors.Gray;

    private void RenderCard()
    {
        var p = Ui.PaletteOf(this);
        var providers = _center.Providers;
        var (five, week) = UsageWindows.Average(providers);
        var tiles = LocalAgentUsage.Tiles(providers);
        var rows = LocalAgentUsage.Rows(providers);
        _card.Children.Clear();

        var heading = Ui.Column(2, Ui.Text(ViewStrings.T("Usage_Title"), D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold),
            five is null && week is null ? null : Ui.Text(ViewStrings.TF("Agent_Average", LocalAgentUsage.PercentText(five / 100), LocalAgentUsage.PercentText(week / 100)), D1VTypography.Caption, p.SecondaryText));
        var seeAll = Ui.Button(ViewStrings.T("Usage_SeeAll") + " \u2192", (_, _) => { _flyout.Hide(); _openSettings(); });
        _card.Children.Add(Ui.Columns("*,Auto,Auto", 8, heading,
            new ProgressRing { IsActive = _center.IsLoading, Width = 14, Height = 14 }, seeAll));

        if (providers.Count == 0)
        {
            if (!_center.IsLoading) _card.Children.Add(Ui.Text(ViewStrings.T("AgentUnavailable"), D1VTypography.Caption, p.SecondaryText));
            return;
        }
        if (tiles.Length == 0 && rows.Length == 0)
        {
            _card.Children.Add(Ui.Text(ViewStrings.T("Agent_NoneInstalled"), D1VTypography.RowTitle, p.SecondaryText, wrap: true));
            return;
        }
        if (tiles.Length == 1) _card.Children.Add(WideTile(tiles[0], p));
        else if (tiles.Length > 1) _card.Children.Add(Ui.Columns("*,*", 10, Tile(tiles[0], p), Tile(tiles[1], p)));
        foreach (var agent in rows) _card.Children.Add(Row(agent, p));
    }

    private Grid Gauge(LocalAgentUsage.Provider agent, double size, D1VPalette p) => UsageRings.Gauge(agent, size, ActualTheme, Track(p));

    /// <summary>The only tile: across the card, instead of half of it beside a gap.</summary>
    private Border WideTile(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var detail = Ui.Column(6, Ui.Text(agent.Name, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold),
            agent.Windows.Length == 0 ? Caption(AgentText.Detail(agent), p) : Limits(agent, p));
        return Ui.Card(Ui.Columns("Auto,*,Auto", 14, Gauge(agent, 64, p), detail, agent.Windows.Length == 0 ? SignInButton(agent) : null), p, 10, 12);
    }

    private Border Tile(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var name = Ui.Text(agent.Name, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold);
        name.HorizontalAlignment = HorizontalAlignment.Center;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var column = Ui.Column(8, Gauge(agent, 76, p), name);
        if (agent.Windows.Length == 0)
        {
            var detail = Caption(AgentText.Detail(agent), p);
            detail.TextAlignment = TextAlignment.Center;
            column.Children.Add(detail);
            if (SignInButton(agent) is { } button)
            {
                button.HorizontalAlignment = HorizontalAlignment.Center;
                column.Children.Add(button);
            }
        }
        else
        {
            var limits = Limits(agent, p);
            limits.HorizontalAlignment = HorizontalAlignment.Center;
            column.Children.Add(limits);
        }
        return Ui.Card(column, p, 10, 10);
    }

    /// <summary>One limit a line: two side by side do not fit a tile in Chinese or with larger text.</summary>
    private StackPanel Limits(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var row = Ui.Column(2);
        for (var i = 0; i < agent.Windows.Length && i < 3; i++)
        {
            var window = agent.Windows[i];
            var dot = Ui.Dot(new Microsoft.UI.Xaml.Media.SolidColorBrush(AgentIcon.Tint(agent.Id, ActualTheme)), 6);
            dot.Opacity = i == 0 ? 1 : 0.55;
            dot.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(Ui.Row(4, dot, Caption(UsageText.Window(window), p),
                Ui.Text(window.Percent, D1VTypography.Caption, p.Text, D1VTypography.Medium)));
        }
        return row;
    }

    private Grid Row(LocalAgentUsage.Provider agent, D1VPalette p)
    {
        var groups = UsageText.GroupLines(agent);
        var detail = groups.Length > 0 ? string.Join("\n", groups)
            : agent.Windows.FirstOrDefault() is { } window ? AgentText.CreditsLeft(window) ?? UsageText.Window(window)
            : agent.IsSignedIn && agent.Week is { } week ? AgentText.Week(week)
            : AgentText.Detail(agent);
        var text = Ui.Column(1, Ui.Text(agent.Name, D1VTypography.RowTitle, p.Text, D1VTypography.Medium), Caption(detail, p));
        FrameworkElement? trailing = agent.IsSignedIn ? Ui.Icon(Glyph.Check, 13, p.SecondaryText)
            : agent.Windows.Length == 0 ? SignInButton(agent)
            : agent.GroupLines.Length == 0 ? Ui.Text(string.Join(" \u00B7 ", agent.Windows.Select(w => w.Percent)), D1VTypography.RowTitle, p.Text, D1VTypography.Medium)
            : null;
        if (agent.IsSignedIn && trailing is not null) ToolTipService.SetToolTip(trailing, AgentText.Detail(agent));
        if (trailing is not null) trailing.VerticalAlignment = VerticalAlignment.Center;
        return Ui.Columns("Auto,*,Auto", 10, Gauge(agent, 34, p), text, trailing);
    }

    private static TextBlock Caption(string text, D1VPalette p) => Ui.Text(text, D1VTypography.Caption, p.SecondaryText, wrap: true);

    private Button? SignInButton(LocalAgentUsage.Provider agent)
    {
        if (agent.Login is not { } login) return null;
        var button = Ui.Button(AgentText.SignInTitle(agent), (_, _) =>
        {
            _flyout.Hide();
            _center.SignInFromElsewhere(login, installing: !agent.IsInstalled);
            _openSettings();
        });
        button.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetName(button, AgentText.SignInTitle(agent) + " " + agent.Name);
        return button;
    }
}
