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
    private readonly StackPanel _body = Ui.Column(22);

    public AccountSettingsPage(WorkbenchServices services)
    {
        _services = services;
        _model = new AccountSettingsModel(services.Entry);
        var p = Ui.Palette;
        _body.MaxWidth = 760;
        _body.HorizontalAlignment = HorizontalAlignment.Left;
        _body.Padding = new Thickness(28, 24, 28, 28);
        Content = Ui.PageScroller(_body);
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
        _body.Children.Add(Ui.Text(AccountStrings.T("Acct_Account"), D1VTypography.PageTitle, p.Text, D1VTypography.SemiBold));
        var summary = _model.Summary;
        if (!_model.IsSignedIn)
        {
            var signIn = Ui.Button(AccountStrings.T("Acct_SignIn"), (_, _) => _model.SignIn(), accent: true);
            var gated = new RequiresOnline(signIn, () => _services.Entry.SignInGate) { HorizontalAlignment = HorizontalAlignment.Left };
            _body.Children.Add(Card(p,
                Ui.Columns("Auto,*", 12, Avatar(summary, p), Ui.Column(2, Ui.Text(summary.Title, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold),
                    Ui.Text(summary.Subtitle, D1VTypography.Caption, p.SecondaryText))),
                Ui.Text(AccountStrings.T("Acct_SignedOutDetail"), D1VTypography.Caption, p.SecondaryText, wrap: true),
                gated));
            if (_model.HostedModelsNote is { } note) _body.Children.Add(Ui.Text(note, D1VTypography.Caption, p.SecondaryText, wrap: true));
            return;
        }

        var name = Ui.Column(2, Ui.Text(summary.Title, D1VTypography.RowTitle, p.Text, D1VTypography.SemiBold),
            summary.Subtitle.Length > 0 ? Ui.Text(summary.Subtitle, D1VTypography.Caption, p.SecondaryText) : null);
        var badge = summary.PlanBadge is { } plan ? Ui.Chip(plan, p.OnAccent, p.Accent) : null;
        _body.Children.Add(Card(p, Ui.Columns("Auto,*,Auto", 12, Avatar(summary, p), name, badge)));

        var planRows = Ui.Column(10);
        planRows.Children.Add(Row(p, AccountStrings.T("Acct_Plan"), summary.PlanBadge ?? "", _model.PlanSource));
        foreach (var line in _model.Usage)
        {
            var row = Row(p, line.Label, line.Value, null);
            if (line.Fraction is { } fraction)
                row.Children.Add(new ProgressBar { Value = fraction * 100, Maximum = 100, Margin = new Thickness(0, 4, 0, 0) });
            planRows.Children.Add(row);
        }
        var manage = Ui.Button(AccountStrings.T("Acct_ManageOnWeb"), (_, _) => Open(AccountSettingsModel.ManageUrl), glyph: "");
        var pricing = Ui.Button(AccountStrings.T("Acct_Pricing"), (_, _) => Open(AccountSettingsModel.PricingUrl), glyph: "");
        planRows.Children.Add(Ui.Row(8, Gate(manage), Gate(pricing)));
        _body.Children.Add(Ui.Column(6, Ui.SectionTitle(AccountStrings.T("Acct_PlanUsage"), p), Card(p, planRows)));

        if (_model.HostedModelsNote is { } models)
            _body.Children.Add(new InfoBar
            {
                IsOpen = true, IsClosable = false, Title = "D1V PAI", Message = models,
                Severity = _services.Entry.HostedModels == HostedModels.Available ? InfoBarSeverity.Success : InfoBarSeverity.Informational,
            });

        var signOut = Ui.Button(AccountStrings.T("Acct_SignOut"), (_, _) => AsyncHandler.Run(() => ConfirmSignOutAsync()));
        _body.Children.Add(signOut);
    }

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
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) _model.SignOut();
    }

    private void Open(Uri url)
    {
        try { _services.Launcher.Open(url.AbsoluteUri); } catch (Exception) { }
    }

    private RequiresOnline Gate(Button button) => new(button, () => _services.Entry.SignInGate);

    private static StackPanel Row(D1VPalette p, string label, string value, string? detail)
    {
        var left = Ui.Column(1, Ui.Text(label, D1VTypography.Caption + 1, p.Text), detail is null ? null : Ui.Text(detail, D1VTypography.Caption, p.SecondaryText));
        var right = Ui.Text(value, D1VTypography.Caption + 1, p.SecondaryText);
        right.HorizontalAlignment = HorizontalAlignment.Right;
        return Ui.Column(0, Ui.Columns("*,Auto", 12, left, right));
    }

    private static FrameworkElement Card(D1VPalette p, params UIElement?[] content) => Ui.Card(Ui.Column(10, content), p);

    internal static PersonPicture Avatar(AccountSummary summary, D1VPalette p)
    {
        var picture = new PersonPicture { Width = 40, Height = 40, Initials = summary.Initials };
        if (summary.PictureUrl is { } url) picture.ProfilePicture = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(url));
        if (!summary.IsSignedIn) picture.Initials = "";
        AutomationProperties.SetName(picture, summary.AccessibleText);
        return picture;
    }
}
