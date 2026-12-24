using System.ComponentModel;
using D1V.Controls;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using D1V.Controls.Theme;
using D1V.Core.Account;
using D1V.Workbench.Settings;
using D1V.Workbench.Common;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace D1V.Workbench.Onboarding;

/// <summary>
/// The sign-in screen (LoginView.swift and EmailSignInSheet.swift, the sheets inline): "Sign in
/// to D1V", Continue with Apple (web sign-in on Windows, as on the Mac), Continue with Email
/// (code, or password instead), Other Sign-In Options (Google, GitHub, Microsoft), and the
/// local-only offer. Web sign-in opens the system browser; the screen waits for the callback.
/// Signing in needs the connection; the local workbench does not.
/// </summary>
public sealed partial class EntryView : UserControl
{
    private readonly EntryModel _model;
    private readonly SignInModel? _signIn;
    private readonly StackPanel _flow = new() { Spacing = 10 };
    private readonly TextBlock _offerDetail;
    private readonly InfoBar _offline;
    private readonly InfoBar _expired;
    private readonly InfoBar _error;
    private readonly DispatcherTimer _countdown;
    private readonly List<RequiresOnline> _gated = [];
    private SignInStep? _shownStep;
    private Button? _resend;
    private Button? _primary;
    private TextBox? _emailBox;
    private readonly TextBlock _emailHint = new() { FontSize = 13, TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed, Foreground = Ui.Palette.Failure };
    private TextBox? _codeBox;
    private PasswordBox? _passwordBox;

    public EntryView(EntryModel model)
    {
        _model = model;
        _signIn = model.SignIn;
        var p = Ui.Palette;
        var title = new TextBlock { Text = AccountStrings.T("Acct_Title"), FontSize = 28, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, FontFamily = D1VTypography.Display };
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        var tagline = new TextBlock { Text = AccountStrings.T("Acct_Tagline"), FontSize = 15, Foreground = p.SecondaryText, HorizontalAlignment = HorizontalAlignment.Center, TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap };

        _offline = new InfoBar { Severity = InfoBarSeverity.Warning, IsClosable = false, Message = AccountStrings.T("Acct_Offline") };
        _expired = new InfoBar { Severity = InfoBarSeverity.Warning, IsClosable = false, Message = AccountStrings.T("Acct_Expired") };
        _error = new InfoBar { Severity = InfoBarSeverity.Error, IsClosable = true, Title = AccountStrings.T("Acct_CouldNotSignIn") };

        var localButton = new Button
        {
            Content = Ui.Row(8, new FontIcon { Glyph = "", FontFamily = D1VTypography.Icons, FontSize = 14 }, new TextBlock { Text = AccountStrings.T("Acct_UseLocal") }),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            MinHeight = 40,
        };
        AutomationProperties.SetName(localButton, AccountStrings.T("Acct_UseLocal"));
        localButton.Click += (_, _) => _model.ChooseLocalOnly();
        _offerDetail = new TextBlock { FontSize = 12, Foreground = p.SecondaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };

        var terms = TermsLine(p);
        // The error sits in the step it belongs to (BuildStep puts it under the fields), not above the page.
        var column = Ui.Column(12, SignInLogo.Brand(), title, tagline, new Border { Height = 10 }, _expired, _offline, _flow,
            new Border { Height = 1, Background = p.Divider, Margin = new Thickness(0, 6, 0, 6) }, localButton, _offerDetail, new Border { Height = 8 }, terms);
        column.MaxWidth = 380;
        column.HorizontalAlignment = HorizontalAlignment.Center;
        column.VerticalAlignment = VerticalAlignment.Center;
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(24) };

        _countdown = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _countdown.Tick += (_, _) => UpdateResend();
        _model.PropertyChanged += OnChanged;
        if (_signIn is not null) _signIn.PropertyChanged += OnChanged;
        Loaded += (_, _) => _countdown.Start();
        Unloaded += (_, _) =>
        {
            _countdown.Stop();
            _model.PropertyChanged -= OnChanged;
            if (_signIn is not null) _signIn.PropertyChanged -= OnChanged;
        };
        Update();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e) => Update();

    private void Update()
    {
        var state = _model.State;
        _offerDetail.Text = _model.OfferDetail;
        _offline.IsOpen = state.ShowsOfflineNotice;
        _expired.IsOpen = state.ShowsExpiredNotice;
        _error.Message = _signIn?.Error ?? "";
        _error.IsOpen = _signIn?.Error is not null;
        var step = _signIn?.Step ?? SignInStep.Choose;
        if (_shownStep != step)
        {
            _shownStep = step;
            BuildStep(step);
        }
        foreach (var gated in _gated) gated.Update();
        if (_primary is not null) _primary.IsEnabled = step switch
        {
            SignInStep.Email => _signIn!.CanSendCode,
            SignInStep.Code or SignInStep.Password => _signIn!.CanSubmit,
            _ => true,
        };
        if (_primary?.Content is ProgressRing or TextBlock) _primary.Content = _signIn?.IsWorking == true
            ? new ProgressRing { IsActive = true, Width = 16, Height = 16 }
            : new TextBlock { Text = PrimaryText(step) };
        if (_primary is not null) AutomationProperties.SetName(_primary, _signIn?.IsWorking == true ? AccountStrings.T("Acct_SigningIn") : PrimaryText(step));
        _flow.IsHitTestVisible = _signIn?.IsWorking != true;
        UpdateResend();
    }

    private static string PrimaryText(SignInStep step) => AccountStrings.T(step == SignInStep.Email ? "Acct_Continue" : "Acct_SignIn");

    private void BuildStep(SignInStep step)
    {
        _flow.Children.Clear();
        _gated.Clear();
        _primary = null;
        _resend = null;
        _emailBox = null;
        _codeBox = null;
        _passwordBox = null;
        if (_signIn is null) return;
        var s = _signIn;
        switch (step)
        {
            case SignInStep.Choose:
                // The main button has the keyboard focus; the focus frame of its accent colour is not an error.
                var main = Wide(AccountStrings.TF("Acct_ContinueWith", "D1V"), "\uE774", accent: true, s.StartBrowserSignIn);
                _flow.Children.Add(Gated(main));
                Focus(main, _entryFocus);
                _flow.Children.Add(Gated(Provider(OAuthProvider.Apple)));
                _flow.Children.Add(Gated(Provider(OAuthProvider.Google)));
                _flow.Children.Add(Gated(Link(AccountStrings.T("Acct_OtherOptions"), () => s.Show(SignInStep.OtherOptions))));
                break;
            case SignInStep.OtherOptions:
                var email = Wide(AccountStrings.T("Acct_ContinueEmail"), "\uE715", accent: false, null);
                email.Click += (_, _) => { _entryFocus = FocusOf(email); s.Show(SignInStep.Email); };
                _flow.Children.Add(Gated(email));
                Focus(email, _entryFocus);
                foreach (var provider in SignInModel.OtherProviders) _flow.Children.Add(Gated(Provider(provider)));
                _flow.Children.Add(Link(AccountStrings.T("Acct_Back"), () => s.Show(SignInStep.Choose), "\uE76B"));
                break;
            case SignInStep.Email:
                _flow.Children.Add(Heading(AccountStrings.T("Acct_EmailTitle")));
                _flow.Children.Add(Caption(AccountStrings.T("Acct_EmailPrompt")));
                _flow.Children.Add(EmailBox(() => _ = s.SendCodeAsync()));
                _flow.Children.Add(_emailHint);
                _primary = Wide(PrimaryText(step), null, accent: true, () => _ = s.SendCodeAsync());
                _flow.Children.Add(Gated(_primary));
                _flow.Children.Add(Ui.Columns("*,*", 8, Link(AccountStrings.T("Acct_UsePassword"), () => s.Show(SignInStep.Password)), Link(AccountStrings.T("Acct_Back"), () => s.Show(SignInStep.Choose), "\uE76B")));
                Focus(_emailBox);
                break;
            case SignInStep.Code:
                _flow.Children.Add(Heading(AccountStrings.T("Acct_EmailTitle")));
                _flow.Children.Add(Caption(AccountStrings.TF("Acct_CodeSent", s.TrimmedEmail)));
                _codeBox = new TextBox { PlaceholderText = AccountStrings.T("Acct_CodePlaceholder"), Text = s.Code, InputScope = Scope(InputScopeNameValue.NumberFullWidth), MinHeight = 36 };
                AutomationProperties.SetName(_codeBox, AccountStrings.T("Acct_CodePlaceholder"));
                _codeBox.TextChanged += (_, _) => s.Code = _codeBox.Text;
                _codeBox.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; _ = s.SubmitAsync(); } };
                _flow.Children.Add(_codeBox);
                _primary = Wide(PrimaryText(step), null, accent: true, () => _ = s.SubmitAsync());
                _flow.Children.Add(Gated(_primary));
                _resend = SettingsKit.Quiet("", Ui.Palette);
                _resend.HorizontalAlignment = HorizontalAlignment.Right;
                _resend.Click += (_, _) => _ = s.SendCodeAsync();
                _flow.Children.Add(Ui.Columns("*,Auto", 8, Link(AccountStrings.T("Acct_ChangeEmail"), () => s.Show(SignInStep.Email)), _resend));
                Focus(_codeBox);
                break;
            case SignInStep.Password:
                _flow.Children.Add(Heading(AccountStrings.T("Acct_EmailTitle")));
                _flow.Children.Add(EmailBox(() => _passwordBox?.Focus(FocusState.Keyboard)));
                // A PasswordBox: never echoed, not copyable, not kept by the model after an attempt.
                _passwordBox = new PasswordBox { PlaceholderText = AccountStrings.T("Acct_Password"), MinHeight = 36 };
                AutomationProperties.SetName(_passwordBox, AccountStrings.T("Acct_Password"));
                _passwordBox.PasswordChanged += (_, _) => s.Password = _passwordBox.Password;
                _passwordBox.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { e.Handled = true; _ = SubmitPasswordAsync(); } };
                _flow.Children.Add(_passwordBox);
                _primary = Wide(PrimaryText(step), null, accent: true, () => _ = SubmitPasswordAsync());
                _flow.Children.Add(Gated(_primary));
                _flow.Children.Add(Ui.Columns("*,*", 8, Link(AccountStrings.T("Acct_UseCode"), () => s.Show(SignInStep.Email)), Link(AccountStrings.T("Acct_Back"), () => s.Show(SignInStep.Choose), "\uE76B")));
                Focus(s.TrimmedEmail.Length == 0 ? _emailBox : _passwordBox);
                break;
            case SignInStep.Browser:
                _flow.Children.Add(Heading(AccountStrings.T("Acct_BrowserTitle")));
                _flow.Children.Add(Caption(s.BrowserProvider is { } waiting
                    ? AccountStrings.TF("Acct_BrowserWaiting", waiting.DisplayName()) : AccountStrings.T("Acct_BrowserConfirm")));
                _flow.Children.Add(new ProgressRing { IsActive = true, Width = 24, Height = 24, HorizontalAlignment = HorizontalAlignment.Center });
                if (s.BrowserProvider is null)
                    _flow.Children.Add(Gated(Wide(AccountStrings.T("Acct_BrowserAgain"), null, accent: false, s.StartBrowserSignIn)));
                _flow.Children.Add(Link(AccountStrings.T("Acct_Cancel"), () => s.Show(SignInStep.Choose)));
                break;
        }
        // The error of this step goes under its fields (the step is rebuilt when it changes).
        _flow.Children.Add(_error);
    }

    private async Task SubmitPasswordAsync()
    {
        if (_signIn is null) return;
        await _signIn.SubmitAsync();
        // The model forgot the password; so does the field.
        if (_passwordBox is not null) _passwordBox.Password = "";
    }

    private TextBox EmailBox(Action submit)
    {
        var s = _signIn!;
        _emailBox = new TextBox { PlaceholderText = AccountStrings.T("Acct_Email"), Text = s.Email, InputScope = Scope(InputScopeNameValue.EmailSmtpAddress), MinHeight = 36, IsSpellCheckEnabled = false };
        AutomationProperties.SetName(_emailBox, AccountStrings.T("Acct_Email"));
        _emailTouched = false;
        _emailBox.TextChanged += (_, _) => { s.Email = _emailBox.Text; UpdateEmailHint(); };
        // The hint waits for the user to leave the box or press Enter; it then follows the text.
        _emailBox.LostFocus += (_, _) => { _emailTouched = true; UpdateEmailHint(); };
        UpdateEmailHint();
        _emailBox.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter) return;
            e.Handled = true;
            _emailTouched = true;
            UpdateEmailHint();
            submit();
        };
        return _emailBox;
    }

    /// <summary>True once the email box has lost focus or Enter was pressed in this step.</summary>
    private bool _emailTouched;

    /// <summary>Under the email box: why Continue is off. Shown only after the box was left or Enter was pressed, and hidden as soon as the address is valid.</summary>
    private void UpdateEmailHint()
    {
        var text = _emailBox?.Text ?? "";
        var show = EmailHint.Visible(text, _emailTouched);
        _emailHint.Text = show ? AccountStrings.T("Acct_BadEmail") : "";
        _emailHint.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateResend()
    {
        if (_resend is null || _signIn is null) return;
        var seconds = _signIn.ResendSeconds;
        _resend.Content = seconds > 0 ? AccountStrings.TF("Acct_ResendIn", seconds) : AccountStrings.T("Acct_Resend");
        _resend.IsEnabled = seconds == 0 && !_signIn.IsWorking && _model.IsOnline;
    }

    /// <summary>How the last button that changed the step was used: a frame is drawn only for the keyboard.</summary>
    private FocusState _entryFocus = FocusState.Pointer;

    private static FocusState FocusOf(Control control) => control.FocusState == FocusState.Keyboard ? FocusState.Keyboard : FocusState.Pointer;

    private void Focus(Control? control, FocusState state = FocusState.Programmatic)
    {
        if (control is null) return;
        control.Loaded += (_, _) => control.Focus(state);
        DispatcherQueue?.TryEnqueue(() => control.Focus(state));
    }

    private RequiresOnline Gated(Control button)
    {
        var gated = new RequiresOnline(button, () => _model.SignInGate) { HorizontalAlignment = HorizontalAlignment.Stretch };
        _gated.Add(gated);
        return gated;
    }

    private static Button Wide(string text, string? glyph, bool accent, Action? click)
    {
        var button = new Button
        {
            Content = glyph is null ? new TextBlock { Text = text } : Ui.Row(8, new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = 14 }, new TextBlock { Text = text }),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            MinHeight = 40,
        };
        if (accent && Application.Current?.Resources.TryGetValue("AccentButtonStyle", out var style) == true) button.Style = (Style)style;
        AutomationProperties.SetName(button, text);
        if (click is not null) button.Click += (_, _) => click();
        return button;
    }

    /// <summary>"Continue with Apple / Google / …" with the company's own mark.</summary>
    private Button Provider(OAuthProvider provider)
    {
        var text = AccountStrings.TF("Acct_ContinueWith", provider.DisplayName());
        var button = Wide(text, null, accent: false, () => _signIn!.StartWebSignIn(provider));
        button.Content = Ui.Row(8, SignInLogo.Create(provider), new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center });
        return button;
    }

    /// <summary>The ways out of a step ("Back", "Other Sign-In Options"): quiet buttons, below the main ones in the hierarchy.</summary>
    private Button Link(string text, Action click, string? glyph = null)
    {
        var label = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        var button = SettingsKit.Quiet(glyph is null ? label : Ui.Row(6, new FontIcon { Glyph = glyph, FontFamily = D1VTypography.Icons, FontSize = 10 }, label), Ui.Palette);
        button.HorizontalAlignment = HorizontalAlignment.Center;
        button.FontSize = 13;
        button.FontWeight = FontWeights.Medium;
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => { _entryFocus = FocusOf(button); click(); };
        return button;
    }

    private static TextBlock TermsLine(D1VPalette p)
    {
        var line = new TextBlock { FontSize = 12, Foreground = p.SecondaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };
        foreach (var part in TermsText.Parts(AccountStrings.T("Acct_Terms"), AccountStrings.T("Acct_TermsLink"), AccountStrings.T("Acct_PrivacyLink")))
        {
            if (part.Url is null) { line.Inlines.Add(new Run { Text = part.Text }); continue; }
            var link = new Hyperlink { NavigateUri = part.Url };
            link.Inlines.Add(new Run { Text = part.Text });
            line.Inlines.Add(link);
        }
        return line;
    }

    private static TextBlock Heading(string text)
    {
        var block = new TextBlock { Text = text, FontSize = 17, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetHeadingLevel(block, AutomationHeadingLevel.Level2);
        return block;
    }

    private static TextBlock Caption(string text) =>
        new() { Text = text, FontSize = 13, Foreground = Ui.Palette.SecondaryText, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center };

    private static InputScope Scope(InputScopeNameValue value)
    {
        var scope = new InputScope();
        scope.Names.Add(new InputScopeName(value));
        return scope;
    }
}

/// <summary>
/// A cloud page of the macOS app (projects, community, a project's chat). The Windows app hands
/// it off to d1v.ai in the browser instead of showing a dead placeholder; the button is dimmed
/// and disabled while offline.
/// </summary>
public sealed partial class CloudPlaceholderPage : UserControl
{
    private readonly CloudPage _page;
    private readonly EntryModel _entry;
    private readonly Action<Uri>? _open;

    public CloudPlaceholderPage(CloudPage page, EntryModel entry, Action<Uri>? open = null)
    {
        _page = page;
        _entry = entry;
        _open = open;
        AutomationProperties.SetName(this, CloudPages.Title(page));
        entry.PropertyChanged += OnChanged;
        Unloaded += (_, _) => entry.PropertyChanged -= OnChanged;
        Update();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e) => Update();

    private void Update()
    {
        var p = Ui.Palette;
        var online = _entry.IsOnline;
        var detail = CloudPages.Detail(_page) + "\n\n" + AccountStrings.T(online ? "Acct_CloudHandOff" : "Acct_CloudOffline");
        var state = Ui.EmptyState(online ? "" : "", CloudPages.Title(_page), detail, p,
            _open is null ? null : AccountStrings.T("Acct_OpenOnWeb"), (_, _) => _open?.Invoke(CloudPages.WebUrl(_page)));
        if (state is Panel panel && panel.Children.LastOrDefault() is Button button)
        {
            button.IsEnabled = online;
            button.Opacity = online ? 1 : OnlineGates.DimmedOpacity;
            ToolTipService.SetToolTip(button, online ? CloudPages.WebUrl(_page).Host : OnlineGate.Offline.Message());
        }
        Content = state;
    }
}

/// <summary>
/// A bar above the content while the local agent is not connected (LocalAgentConnectingView): why it
/// could not start or is too old, with Try Again and Show Log, at once; "starting", "restarting" and
/// "not running" only after a short delay, so a normal start shows nothing.
/// </summary>
public sealed partial class AgentStatusView : UserControl
{
    private readonly EntryModel _model;
    private readonly DispatcherTimer _delay;
    private readonly InfoBar _bar;
    private readonly StackPanel _actions;
    private bool _waited;

    public AgentStatusView(EntryModel model, Action? showLog = null)
    {
        _model = model;
        IsTabStop = false;
        _actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 0, 0, 12) };
        var retry = new Button { Content = ViewStrings.T("Agent_TryAgain") };
        retry.Click += (_, _) => _model.RetryAgent();
        _actions.Children.Add(retry);
        if (showLog is not null)
        {
            var log = new Button { Content = ViewStrings.T("Agent_ShowLog") };
            log.Click += (_, _) => showLog();
            _actions.Children.Add(log);
        }
        _bar = new InfoBar { IsOpen = true, IsClosable = false, Margin = new Thickness(12, 12, 12, 0) };
        Content = _bar;
        Visibility = Visibility.Collapsed;
        _delay = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        _delay.Tick += (_, _) => { _delay.Stop(); _waited = true; Update(); };
        Loaded += (_, _) => { _model.PropertyChanged -= OnChanged; _model.PropertyChanged += OnChanged; Update(); };
        Unloaded += (_, _) => { _delay.Stop(); _model.PropertyChanged -= OnChanged; };
    }

    /// <summary>Shows at once (screenshots).</summary>
    public void ShowNow()
    {
        _waited = true;
        Update();
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e) => Update();

    private void Update()
    {
        if (_model.AgentMessage is not { } message)
        {
            _delay.Stop();
            _waited = false;
            Visibility = Visibility.Collapsed;
            return;
        }
        var failed = _model.AgentStatus is AgentStatus.CouldNotStart or AgentStatus.TooOld;
        if (!failed && !_waited)
        {
            if (!_delay.IsEnabled) _delay.Start();
            Visibility = Visibility.Collapsed;
            return;
        }
        _bar.Severity = failed ? InfoBarSeverity.Error : InfoBarSeverity.Informational;
        _bar.Title = message.Title;
        _bar.Message = message.Detail;
        _bar.Content = failed ? _actions : null;
        Visibility = Visibility.Visible;
    }
}
