using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Workbench.Common;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Onboarding;

/// <summary>
/// The sign-in screen (LoginView.swift): D1V's welcome, "Sign in to D1V" (which says sign-in is
/// coming in this build, and needs the connection), and the local-only offer: use the local
/// workbench without an account, online or offline. Choosing it is remembered.
/// </summary>
public sealed partial class EntryView : UserControl
{
    private readonly EntryModel _model;
    private readonly TextBlock _offerDetail;
    private readonly TextBlock _notice;
    private readonly RequiresOnline _signIn;
    private readonly InfoBar _offline;

    public EntryView(EntryModel model)
    {
        _model = model;
        var p = Ui.Palette;
        var title = new TextBlock { Text = ViewStrings.T("Entry_Title"), FontSize = 28, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, FontFamily = D1VTypography.Display };
        var tagline = new TextBlock { Text = ViewStrings.T("Entry_Tagline"), FontSize = 15, Foreground = p.SecondaryText, HorizontalAlignment = HorizontalAlignment.Center };

        var signInButton = new Button { Content = ViewStrings.T("Entry_SignInToD1V"), HorizontalAlignment = HorizontalAlignment.Stretch, MinHeight = 40 };
        if (Application.Current?.Resources.TryGetValue("AccentButtonStyle", out var accent) == true) signInButton.Style = (Style)accent;
        signInButton.Click += (_, _) => _notice!.Text = _model.SignInUnavailableMessage;
        _signIn = new RequiresOnline(signInButton, () => _model.SignInGate) { HorizontalAlignment = HorizontalAlignment.Stretch };

        var localButton = new Button
        {
            Content = Ui.Row(8, new FontIcon { Glyph = "", FontFamily = D1VTypography.Icons, FontSize = 14 }, new TextBlock { Text = ViewStrings.T("Entry_UseLocal") }),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            MinHeight = 40,
        };
        AutomationProperties.SetName(localButton, ViewStrings.T("Entry_UseLocal"));
        localButton.Click += (_, _) => _model.ChooseLocalOnly();
        _offerDetail = new TextBlock { FontSize = 12, Foreground = p.SecondaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        _notice = new TextBlock { FontSize = 12, Foreground = p.SecondaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        _offline = new InfoBar { Severity = InfoBarSeverity.Warning, IsClosable = false, Message = ViewStrings.T("Entry_Offline") };

        var terms = new TextBlock { Text = ViewStrings.T("Entry_Terms"), FontSize = 11, Foreground = p.TertiaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        var column = Ui.Column(14, title, tagline, new Border { Height = 10 }, _offline, _signIn, _notice,
            new Border { Height = 1, Background = p.Divider, Margin = new Thickness(0, 6, 0, 6) }, localButton, _offerDetail, new Border { Height = 8 }, terms);
        column.MaxWidth = 380;
        column.HorizontalAlignment = HorizontalAlignment.Center;
        column.VerticalAlignment = VerticalAlignment.Center;
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(24) };
        _model.PropertyChanged += OnChanged;
        Unloaded += (_, _) => _model.PropertyChanged -= OnChanged;
        Update();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e) => Update();

    private void Update()
    {
        _offerDetail.Text = _model.OfferDetail;
        _offline.IsOpen = !_model.IsOnline;
        _signIn.Update();
    }
}

/// <summary>A cloud page of the macOS app (projects, community, a project's chat): says why it is not here.</summary>
public sealed partial class CloudPlaceholderPage : UserControl
{
    public CloudPlaceholderPage(CloudPage page, EntryModel entry)
    {
        var p = Ui.Palette;
        var gate = entry.Gate();
        var reason = gate switch
        {
            OnlineGate.Offline => ViewStrings.T("Cloud_ReasonOffline"),
            OnlineGate.NeedsAccount => ViewStrings.T("Cloud_ReasonAccount"),
            _ => ViewStrings.T("Cloud_ReasonComing"),
        };
        Content = Ui.EmptyState(gate == OnlineGate.Offline ? "" : "", CloudPages.Title(page), CloudPages.Detail(page) + "\n\n" + reason, p);
        AutomationProperties.SetName(this, CloudPages.Title(page));
    }
}

/// <summary>
/// What a page shows while the local agent is not connected (LocalAgentConnectingView): a quiet
/// "Starting the local agent…" after a short delay (a fast start shows nothing), "restarting",
/// "too old", or why it could not start with Try Again.
/// </summary>
public sealed partial class AgentStatusView : UserControl
{
    private readonly EntryModel _model;
    private readonly DispatcherTimer _delay;
    private bool _visible;

    public AgentStatusView(EntryModel model)
    {
        _model = model;
        _delay = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) };
        _delay.Tick += (_, _) => { _delay.Stop(); _visible = true; Update(); };
        _model.PropertyChanged += OnChanged;
        Loaded += (_, _) => { _delay.Start(); Update(); };
        Unloaded += (_, _) => { _delay.Stop(); _model.PropertyChanged -= OnChanged; };
    }

    /// <summary>Shows at once (screenshots).</summary>
    public void ShowNow()
    {
        _visible = true;
        Update();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e) => Update();

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        if (_model.AgentMessage is not { } message)
        {
            Content = null;
            return;
        }
        Content = _model.AgentStatus switch
        {
            AgentStatus.CouldNotStart or AgentStatus.TooOld => Ui.EmptyState(Glyph.Warning, message.Title, message.Detail, p, ViewStrings.T("Agent_TryAgain"), (_, _) => _model.RetryAgent()),
            _ when !_visible => null,
            _ => Ui.EmptyState("", message.Title, message.Detail, p, spinner: true),
        };
    }
}
