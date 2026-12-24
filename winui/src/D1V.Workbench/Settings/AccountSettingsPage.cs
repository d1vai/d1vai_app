using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Workbench.Common;
using D1V.Workbench.Onboarding;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Workbench.Settings;

/// <summary>
/// Settings → Account (the account section of the Mac's General settings, with Plan &amp; Usage):
/// who is signed in, the plan badge and where it comes from, projects and cloud workspace hours,
/// whether D1V models are available, Manage on d1v.ai, Plans &amp; Pricing, and Sign Out (asked
/// first). Signed out: "Not signed in · Local and LAN models only" with Sign In.
/// The shell asks for it with the page key "account".
/// </summary>
public sealed partial class AccountSettingsPage : UserControl
{
    private readonly WorkbenchServices _services;
    private readonly AccountSettingsModel _model;
    private readonly StackPanel _body = Ui.Column(SettingsKit.GroupSpacing);

    public AccountSettingsPage(WorkbenchServices services)
    {
        _services = services;
        _model = new AccountSettingsModel(services.Entry);
        _body.Padding = SettingsKit.PagePadding;
        Content = Ui.SettingsScroller(_body, SettingsKit.PageMaxWidth);
        PropertyChangedEventHandler changed = (_, _) => DispatcherQueue?.TryEnqueue(Update);
        Loaded += (_, _) =>
        {
            services.Entry.PropertyChanged += changed;
            Update();
            _ = _model.RefreshAsync();
        };
        Unloaded += (_, _) => services.Entry.PropertyChanged -= changed;
        Update();
    }

    public AccountSettingsModel Model => _model;

    private void Update()
    {
        var p = Ui.PaletteOf(this);
        _body.Children.Clear();
        var title = SettingsKit.Title(AccountStrings.T("Acct_Account"));
        title.Margin = new Thickness(0, 0, 0, SettingsKit.TitleSpacing - SettingsKit.GroupSpacing);
        _body.Children.Add(title);
        var summary = _model.Summary;
        if (!_model.IsSignedIn)
        {
            var signIn = Ui.Button(AccountStrings.T("Acct_SignIn"), (_, _) => _model.SignIn(), accent: true);
            var gated = new RequiresOnline(signIn, () => _services.Entry.SignInGate);
            var identity = SettingsKit.Card(null, summary.Title, summary.Subtitle, gated, leading: Avatar(summary, p));
            var about = SettingsKit.Card("\uE946", "D1V PAI", _model.HostedModelsNote ?? AccountStrings.T("Acct_SignedOutDetail"), null);
            _body.Children.Add(Ui.Column(SettingsKit.CardSpacing, identity, about));
            return;
        }

        var badge = summary.PlanBadge is { } plan ? Ui.Chip(plan, p.OnAccent, p.Accent) : null;
        _body.Children.Add(SettingsKit.Card(null, summary.Title, summary.Subtitle, badge, leading: Avatar(summary, p)));

        var rows = Ui.Column(SettingsKit.CardSpacing,
            SettingsKit.Card("\uE8EC", AccountStrings.T("Acct_Plan"), _model.PlanSource, Value(p, summary.PlanBadge ?? "")));
        foreach (var line in _model.Usage)
        {
            var meter = line.Fraction is { } fraction ? SettingsKit.Meter(fraction, null, p, $"{line.Label} {line.Value}") : null;
            // Projects, or cloud workspace hours.
            var glyph = line.Label == AccountStrings.T("Acct_Projects") ? "\uE8B7" : "\uE823";
            rows.Children.Add(SettingsKit.Card(glyph, line.Label, null, Value(p, line.Value), footer: meter));
        }
        var manage = Ui.Button(AccountStrings.T("Acct_ManageOnWeb"), (_, _) => Open(AccountSettingsModel.ManageUrl), glyph: "\uE8A7");
        var pricing = Ui.Button(AccountStrings.T("Acct_Pricing"), (_, _) => Open(AccountSettingsModel.PricingUrl), glyph: "\uE8A7");
        rows.Children.Add(new WrapRow(Gate(manage), Gate(pricing)));
        _body.Children.Add(Ui.Column(6, Ui.SectionTitle(AccountStrings.T("Acct_PlanUsage"), p), rows));

        if (_model.HostedModelsNote is { } models)
            _body.Children.Add(SettingsKit.Card("\uE946", "D1V PAI", models, null));

        var signOut = Ui.Button(AccountStrings.T("Acct_SignOut"), (_, _) => AsyncHandler.Run(() => ConfirmSignOutAsync()));
        _body.Children.Add(signOut);
    }

    private static TextBlock Value(D1VPalette p, string value) => Ui.Text(value, D1VTypography.RowTitle, p.SecondaryText);

    private async Task ConfirmSignOutAsync()
    {
        if (XamlRoot is null) { _model.SignOut(); return; }
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = AccountStrings.T("Acct_SignOutConfirm"),
            Content = AccountStrings.T("Acct_SignOutDetail"),
            PrimaryButtonText = AccountStrings.T("Acct_SignOut"),
            CloseButtonText = AccountStrings.T("Acct_Cancel"),
            DefaultButton = ContentDialogButton.Close,
            RequestedTheme = ActualTheme,
        };
        if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary) _model.SignOut();
    }

    private void Open(Uri url)
    {
        try { _services.Launcher.Open(url.AbsoluteUri); } catch (Exception) { }
    }

    private RequiresOnline Gate(Button button) => new(button, () => _services.Entry.SignInGate);

    internal static PersonPicture Avatar(AccountSummary summary, D1VPalette p)
    {
        var picture = new PersonPicture { Width = 40, Height = 40, Initials = summary.Initials };
        ProfileAvatar.SetSource(picture, summary.PictureUrl);
        if (!summary.IsSignedIn) picture.Initials = "";
        AutomationProperties.SetName(picture, summary.AccessibleText);
        return picture;
    }
}
