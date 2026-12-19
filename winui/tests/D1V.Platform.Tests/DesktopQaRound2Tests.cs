using D1V.Platform.Activation;
using D1V.Platform.Notifications;
using D1V.Platform.Shell;
using D1V.Platform.Update;

namespace D1V.Platform.Tests;

/// <summary>
/// The title bar after minimise and restore: an update skipped while minimised is never lost, and
/// the title bar's items give way before they reach the caption buttons.
/// </summary>
public class TitleBarRestoreTests
{
    [Fact]
    public void The_first_measurable_request_updates_and_rechecks()
    {
        var gate = new TitleBarUpdateGate();
        Assert.True(gate.IsPending);
        Assert.Equal(TitleBarUpdate.UpdateAndRecheck, gate.Request(canMeasure: true));
        Assert.False(gate.IsPending);
        Assert.Equal(TitleBarUpdate.Update, gate.Request(canMeasure: true));
    }

    [Fact]
    public void A_request_skipped_while_minimised_leads_to_an_update_on_the_next_measurable_one()
    {
        var gate = new TitleBarUpdateGate();
        gate.Request(canMeasure: true);
        // Minimise: AppWindow.Changed and size events arrive while the window cannot be measured.
        Assert.Equal(TitleBarUpdate.Skip, gate.Request(canMeasure: false));
        Assert.Equal(TitleBarUpdate.Skip, gate.Request(canMeasure: false));
        Assert.True(gate.IsPending);
        // Restore (or activation): updates, and asks for a recheck for insets reported late.
        Assert.Equal(TitleBarUpdate.UpdateAndRecheck, gate.Request(canMeasure: true));
        Assert.Equal(TitleBarUpdate.Update, gate.Request(canMeasure: true));
    }

    [Fact]
    public void A_failed_update_is_owed_again()
    {
        var gate = new TitleBarUpdateGate();
        gate.Request(canMeasure: true);
        gate.Invalidate();
        Assert.Equal(TitleBarUpdate.UpdateAndRecheck, gate.Request(canMeasure: true));
    }

    private static readonly TitleBarItem[] Items =
    [
        new("branch", 60, 1, 60),
        new("title", 30, 2, 30),
        new("state", 70, 4, 70),
        new("folder", 42, 5, 42),
        new("session", 300, 6, 130),
        new("interrupt", 42, 8, 42),
        new("panel", 42, 9, 42),
    ];

    private static double Used(TitleBarFit fit) => fit.Widths.Values.Sum();

    [Fact]
    public void Everything_shows_when_there_is_room()
    {
        var fit = WindowLayout.FitTitleBar(1000, Items);
        Assert.Empty(fit.Hidden);
        Assert.Equal(300, fit.Widths["session"]);
    }

    [Fact]
    public void The_session_title_shrinks_before_anything_is_hidden()
    {
        var fit = WindowLayout.FitTitleBar(560, Items);
        Assert.Empty(fit.Hidden);
        Assert.Equal(560, Used(fit), 3);
        Assert.Equal(300 - (586 - 560), fit.Widths["session"], 3);
    }

    [Fact]
    public void Lower_priority_items_go_first_and_the_side_panel_button_stays_longest()
    {
        // 416 at their smallest: the branch (lowest priority) goes, the rest fits with a shrunk title.
        var fit = WindowLayout.FitTitleBar(360, Items);
        Assert.Equal(new[] { "branch" }, fit.Hidden.Order());
        Assert.True(Used(fit) <= 360);
        Assert.True(fit.Widths["session"] < 300);

        fit = WindowLayout.FitTitleBar(100, Items);
        Assert.DoesNotContain("panel", fit.Hidden);
        Assert.DoesNotContain("interrupt", fit.Hidden);
        Assert.Contains("session", fit.Hidden);
        Assert.Contains("folder", fit.Hidden);
        Assert.True(Used(fit) <= 100);

        fit = WindowLayout.FitTitleBar(50, Items);
        Assert.Equal(new[] { "panel" }, fit.Widths.Keys);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-20)]
    [InlineData(double.NaN)]
    [InlineData(double.NegativeInfinity)]
    public void No_room_hides_everything(double available)
    {
        var fit = WindowLayout.FitTitleBar(available, Items);
        Assert.Equal(Items.Length, fit.Hidden.Count);
        Assert.Empty(fit.Widths);
    }

    [Fact]
    public void The_fit_never_reaches_the_caption_buttons()
    {
        for (var available = 0; available <= 700; available += 7)
        {
            var fit = WindowLayout.FitTitleBar(available, Items);
            Assert.True(Used(fit) <= available + 0.001, $"{Used(fit)} > {available}");
        }
    }
}

/// <summary>The shell's columns follow the window's client width, never the root grid's.</summary>
public class ShellColumnsTests
{
    private const double MinSidebar = 200, MinPanel = 260;

    private static ShellColumns Main(double width, bool sidebar = true, bool panel = true) =>
        WindowLayout.DecideColumns(width, hasSidebar: true, sidebar, 280, MinSidebar, panel, 340, MinPanel);

    [Fact]
    public void A_wide_window_shows_everything_at_its_chosen_width()
    {
        Assert.Equal(new ShellColumns(false, 280, 340, true), Main(1360));
        Assert.Equal(new ShellColumns(false, 280, 340, true), Main(1000));
    }

    [Fact]
    public void Between_1000_and_640_the_side_panel_gives_way_first()
    {
        var narrower = Main(960);
        Assert.Equal(280, narrower.Sidebar);
        Assert.Equal(300, narrower.Panel);
        var tooNarrow = Main(900);
        Assert.False(tooNarrow.PanelFits);
        Assert.Equal(0, tooNarrow.Panel);
        Assert.Equal(280, tooNarrow.Sidebar);
        Assert.False(tooNarrow.Compact);
        // Then the sidebar narrows towards its minimum.
        Assert.Equal(260, Main(640).Sidebar);
    }

    [Fact]
    public void Below_640_the_sidebar_becomes_the_overlay()
    {
        var compact = Main(639);
        Assert.True(compact.Compact);
        Assert.Equal(0, compact.Sidebar);
        Assert.Equal(0, compact.Panel);
        Assert.True(Main(480).Compact);
        Assert.False(Main(640).Compact);
    }

    [Fact]
    public void A_session_window_has_no_sidebar_and_is_never_compact()
    {
        var columns = WindowLayout.DecideColumns(700, hasSidebar: false, true, 280, MinSidebar, true, 340, MinPanel);
        Assert.False(columns.Compact);
        Assert.Equal(0, columns.Sidebar);
        Assert.Equal(320, columns.Panel);
        Assert.False(WindowLayout.DecideColumns(500, hasSidebar: false, true, 280, MinSidebar, true, 340, MinPanel).PanelFits);
    }

    [Fact]
    public void Hidden_sidebar_or_panel_take_no_column()
    {
        Assert.Equal(0, Main(1360, sidebar: false).Sidebar);
        Assert.Equal(0, Main(1360, panel: false).Panel);
        Assert.True(Main(1360, panel: false).PanelFits);
    }

    [Fact]
    public void The_columns_never_hold_the_grid_wider_than_the_window()
    {
        for (var width = 420; width <= 2400; width += 10)
        {
            var columns = Main(width);
            Assert.True(columns.Sidebar + columns.Panel <= Math.Max(0, width - WindowLayout.MinContentWidth) + 0.001,
                $"{width}: {columns.Sidebar} + {columns.Panel}");
            Assert.Equal(width < WindowGeometry.CompactWidth, columns.Compact);
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-5)]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    public void An_unmeasured_window_keeps_the_chosen_widths(double width)
    {
        Assert.Equal(new ShellColumns(false, 280, 340, true), Main(width));
    }

    [Fact]
    public void The_settings_window_fits_the_work_area()
    {
        // 1280 x 696 DIPs of work area at 200 %: the default 700-DIP height (1400 px) does not fit.
        var frame = WindowGeometry.FitToWorkArea(960, 700, 640, 480, 2, new PixelRect(0, 0, 2560, 1392));
        Assert.Equal(1920, frame.Width);
        Assert.Equal(1392 - 2 * 48, frame.Height);
        Assert.Equal(320, frame.X);
        Assert.Equal(48, frame.Y);

        // Room enough: the default size, scaled, centred (a monitor left of the primary one too).
        frame = WindowGeometry.FitToWorkArea(960, 700, 640, 480, 1.5, new PixelRect(-3840, 0, 3840, 2100));
        Assert.Equal(new PixelRect(-3840 + (3840 - 1440) / 2, (2100 - 1050) / 2, 1440, 1050), frame);

        // A work area smaller than the minimum: the work area wins.
        frame = WindowGeometry.FitToWorkArea(960, 700, 640, 480, 1, new PixelRect(0, 0, 800, 500));
        Assert.True(frame.Height <= 500 && frame.Width <= 800);
        Assert.True(frame.Y >= 0 && frame.Y + frame.Height <= 500);
    }

    [Fact]
    public void The_minimum_size_scales_and_fits_the_work_area()
    {
        Assert.Equal((1280, 960), WindowGeometry.MinimumSize(640, 480, 2, new PixelRect(0, 0, 2560, 1392)));
        Assert.Equal((800, 500), WindowGeometry.MinimumSize(640, 480, 2, new PixelRect(0, 0, 800, 500)));
        Assert.Equal((640, 480), WindowGeometry.MinimumSize(640, 480, double.NaN, default));
    }
}

/// <summary>What the first activation does (a start at sign-in must stay out of the way).</summary>
public class StartupPlanTests
{
    [Fact]
    public void A_background_start_with_the_tray_opens_no_window()
    {
        var plan = StartupPlan.For(new ActivationRequest.Background(), keepsRunning: true);
        Assert.Equal(StartupWindow.None, plan.Window);
        Assert.False(plan.RouteRequest);
    }

    [Fact]
    public void A_background_start_without_the_tray_stays_minimised_and_is_not_routed()
    {
        // Routing it used to hit Route's default branch, BringToFront, and restore the window.
        var plan = StartupPlan.For(new ActivationRequest.Background(), keepsRunning: false);
        Assert.Equal(StartupWindow.MinimizedWithoutActivation, plan.Window);
        Assert.False(plan.RouteRequest);
        Assert.False(plan.AnswerNotificationInBackground);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Other_starts_come_to_the_front_and_are_routed(bool keepsRunning)
    {
        foreach (var request in new ActivationRequest[]
                 {
                     new ActivationRequest.Launch(), new ActivationRequest.OpenSession("s1"), new ActivationRequest.NewSession(),
                     new ActivationRequest.OpenSettings("general"), new ActivationRequest.Invalid("bad"),
                     new ActivationRequest.Notification(new NotificationAction(NotificationVerb.Open, "s1")),
                 })
        {
            var plan = StartupPlan.For(request, keepsRunning);
            Assert.Equal(StartupWindow.Foreground, plan.Window);
            Assert.True(plan.RouteRequest);
        }
    }

    [Fact]
    public void A_toast_button_is_answered_without_a_window()
    {
        var plan = StartupPlan.For(new ActivationRequest.Notification(new NotificationAction(NotificationVerb.Approve, "s1", "r1")), keepsRunning: false);
        Assert.Equal(StartupWindow.None, plan.Window);
        Assert.True(plan.AnswerNotificationInBackground);
    }
}

/// <summary>Settings > Notifications says when Windows turned D1V's notifications off, as soon as it opens.</summary>
public class NotificationStatusTests
{
    [Theory]
    [InlineData(NotificationPermission.DisabledForApp, true)]
    [InlineData(NotificationPermission.DisabledForUser, true)]
    [InlineData(NotificationPermission.DisabledByPolicy, false)]
    public void Turned_off_shows_whether_or_not_the_app_registered(NotificationPermission permission, bool offersSettings)
    {
        foreach (var (touches, registered) in new[] { (true, true), (true, false), (false, false) })
        {
            var status = NotificationStatus.Decide(touches, registered, permission);
            Assert.Equal(NotificationStatusKind.TurnedOff, status.Kind);
            Assert.Equal(offersSettings, status.OffersSystemSettings);
        }
    }

    [Fact]
    public void An_isolated_run_is_told_apart_from_a_failed_registration()
    {
        var isolated = NotificationStatus.Decide(touchesSystem: false, registered: false, NotificationPermission.Allowed);
        Assert.Equal(NotificationStatusKind.IsolatedRun, isolated.Kind);
        Assert.False(isolated.OffersSystemSettings);
        var failed = NotificationStatus.Decide(touchesSystem: true, registered: false, NotificationPermission.Allowed);
        Assert.Equal(NotificationStatusKind.NotRegistered, failed.Kind);
    }

    [Fact]
    public void Registered_and_allowed_says_nothing_and_unknown_says_so()
    {
        Assert.False(NotificationStatus.Decide(true, true, NotificationPermission.Allowed).IsShown);
        Assert.Equal(NotificationStatusKind.Unknown, NotificationStatus.Decide(true, true, NotificationPermission.Unavailable).Kind);
    }

    [Fact]
    public void A_switch_turned_off_in_Windows_Settings_wins_over_an_allowed_setting()
    {
        Assert.Equal(NotificationPermission.DisabledForApp, NotificationPermissions.Combine(NotificationPermission.Allowed, appEnabled: 0, userToastsEnabled: null));
        Assert.Equal(NotificationPermission.DisabledForUser, NotificationPermissions.Combine(NotificationPermission.Unavailable, appEnabled: null, userToastsEnabled: 0));
        Assert.Equal(NotificationPermission.Allowed, NotificationPermissions.Combine(NotificationPermission.Allowed, appEnabled: 1, userToastsEnabled: 1));
        Assert.Equal(NotificationPermission.Allowed, NotificationPermissions.Combine(NotificationPermission.Allowed, null, null));
        Assert.Equal(NotificationPermission.DisabledByPolicy, NotificationPermissions.Combine(NotificationPermission.DisabledByPolicy, 1, 1));
    }
}

/// <summary>Uninstall removes the toast registration the Windows App SDK wrote, and only this install's.</summary>
public class UninstallToastRegistrationTests
{
    private const string Exe = @"C:\Users\ada\AppData\Local\Programs\D1V Desktop\D1V.exe";
    private const string Aumid = AppIdentity.UnpackagedAppUserModelId;
    private const string Ours = "{11111111-2222-3333-4444-555555555555}";
    private const string Derived = "{AAAAAAAA-2222-3333-4444-555555555555}";
    private const string Foreign = "{99999999-2222-3333-4444-555555555555}";

    private static void Register(MemoryRegistry registry, string aumid, string clsid, string exe, string icon)
    {
        var key = InstallerIntegration.AppUserModelIdRoot + aumid;
        registry.SetValue(key, "DisplayName", "D1V");
        registry.SetValue(key, "IconUri", icon);
        registry.SetValue(key, "CustomActivator", clsid);
        registry.SetValue(InstallerIntegration.ClsidRoot + clsid + @"\LocalServer32", null, $"\"{exe}\" ----AppNotificationActivated:");
    }

    private static bool HasKey(MemoryRegistry registry, string key) =>
        registry.Values.Keys.Any(k => k.StartsWith(key + "|", StringComparison.OrdinalIgnoreCase) || k.StartsWith(key + "\\", StringComparison.OrdinalIgnoreCase));

    [Fact]
    public void The_path_derived_id_is_the_exe_path_with_dots()
    {
        Assert.Equal("C:.Users.ada.AppData.Local.Programs.D1V Desktop.D1V.exe", InstallerIntegration.PathDerivedAppUserModelId(Exe));
    }

    [Fact]
    public void Removes_both_ids_and_their_activators_and_nothing_else()
    {
        var registry = new MemoryRegistry();
        Register(registry, Aumid, Ours, Exe, @"C:\Users\ada\AppData\Local\Programs\D1V Desktop\Assets\D1V.png");
        var derived = InstallerIntegration.PathDerivedAppUserModelId(Exe);
        Register(registry, derived, Derived, Exe, @"C:\Users\ada\AppData\Local\Programs\D1V Desktop\Assets\D1V.ico");
        Register(registry, "Contoso.Mail", Foreign, @"C:\Program Files\Contoso\Mail.exe", @"C:\Program Files\Contoso\mail.png");

        var removed = InstallerIntegration.RemoveNotificationRegistrations(registry, Exe, Aumid);

        Assert.Equal(4, removed.Count);
        Assert.False(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + Aumid));
        Assert.False(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + derived));
        Assert.False(HasKey(registry, InstallerIntegration.ClsidRoot + Ours));
        Assert.False(HasKey(registry, InstallerIntegration.ClsidRoot + Derived));
        Assert.True(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + "Contoso.Mail"));
        Assert.True(HasKey(registry, InstallerIntegration.ClsidRoot + Foreign));
    }

    [Fact]
    public void An_icon_as_a_file_uri_counts_as_inside_the_install()
    {
        var registry = new MemoryRegistry();
        Register(registry, Aumid, Ours, Exe, "file:///C:/Users/ada/AppData/Local/Programs/D1V%20Desktop/Assets/D1V.png");
        InstallerIntegration.RemoveNotificationRegistrations(registry, Exe, Aumid);
        Assert.Empty(registry.Values);
    }

    [Fact]
    public void Another_copys_registration_under_the_fixed_id_stays()
    {
        var registry = new MemoryRegistry();
        const string devExe = @"C:\src\winui\artifacts\bin\D1V.exe";
        Register(registry, Aumid, Foreign, devExe, @"C:\src\winui\artifacts\bin\Assets\D1V.png");

        Assert.Empty(InstallerIntegration.RemoveNotificationRegistrations(registry, Exe, Aumid));
        Assert.True(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + Aumid));
        Assert.True(HasKey(registry, InstallerIntegration.ClsidRoot + Foreign));

        // Only the activator elsewhere is enough to keep it (the icon alone may be stale).
        var mixed = new MemoryRegistry();
        Register(mixed, Aumid, Foreign, devExe, @"C:\Users\ada\AppData\Local\Programs\D1V Desktop\Assets\D1V.png");
        Assert.Empty(InstallerIntegration.RemoveNotificationRegistrations(mixed, Exe, Aumid));
    }

    [Fact]
    public void An_activator_that_starts_another_exe_is_never_deleted_even_under_our_derived_id()
    {
        var registry = new MemoryRegistry();
        var derived = InstallerIntegration.PathDerivedAppUserModelId(Exe);
        Register(registry, derived, Foreign, @"C:\Program Files\Contoso\Mail.exe", @"C:\x.png");
        InstallerIntegration.RemoveNotificationRegistrations(registry, Exe, Aumid);
        Assert.False(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + derived));
        Assert.True(HasKey(registry, InstallerIntegration.ClsidRoot + Foreign));
    }

    [Theory]
    [InlineData(@"..\..\Software\Microsoft")]
    [InlineData("")]
    [InlineData("{not-a-guid}")]
    [InlineData(@"{11111111-2222-3333-4444-555555555555}\..\..")]
    public void A_custom_activator_that_is_not_a_clsid_names_no_key(string value)
    {
        var registry = new MemoryRegistry();
        registry.SetValue(InstallerIntegration.AppUserModelIdRoot + Aumid, "CustomActivator", value);
        registry.SetValue(InstallerIntegration.ClsidRoot + Ours + @"\LocalServer32", null, $"\"{Exe}\"");
        InstallerIntegration.RemoveNotificationRegistrations(registry, Exe, Aumid);
        Assert.True(HasKey(registry, InstallerIntegration.ClsidRoot + Ours));
        Assert.False(HasKey(registry, InstallerIntegration.AppUserModelIdRoot + Aumid));
    }

    [Theory]
    [InlineData("\"" + Exe + "\" ----AppNotificationActivated:", true)]
    [InlineData(Exe + " ----AppNotificationActivated:", true)]
    [InlineData(Exe, true)]
    [InlineData("\"C:\\Users\\ada\\AppData\\Local\\Programs\\D1V Desktop\\D1V.exe.bak\"", false)]
    [InlineData("\"C:\\Users\\ada\\AppData\\Local\\Programs\\D1V Desktop2\\D1V.exe\"", false)]
    [InlineData(null, false)]
    public void Only_a_command_that_starts_this_exe_is_ours(string? command, bool ours)
    {
        Assert.Equal(ours, InstallerIntegration.StartsExecutable(command, Exe));
    }
}
