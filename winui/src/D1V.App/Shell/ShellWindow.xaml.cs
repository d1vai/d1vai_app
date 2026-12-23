using System.Collections.Specialized;
using System.ComponentModel;
using D1V.App.Hosting;
using D1V.App.Services;
using D1V.App.Terminal;
using D1V.Core.Workbench;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Terminal;
using D1V.Workbench.Inspector;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Sidebar;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.Graphics;
using Windows.System;

namespace D1V.App.Shell;

public enum ShellWindowKind { Main, Session }

/// <summary>What the content column shows.</summary>
public enum ShellPage { Empty, Session, NewSession, BackgroundTasks, Cloud }

/// <summary>
/// A D1V window. The main window has the sessions sidebar; a session window (a session "in its own
/// window") has none. Both have the title bar with the session's title, state and branch, the
/// transcript column capped at the reading width, and the resizable side panel (the workbench's
/// inspector with its per-session tabs). The workbench supplies every view; the window arranges them.
/// </summary>
public sealed partial class ShellWindow : Window, IShellContext
{
    private const double DefaultSidebarWidth = 280, DefaultPanelWidth = 540, MinSidebar = 200, MaxSidebar = 480, MinPanel = 260, MaxPanel = 720;
    // Smallest window, in DIPs. Below WindowGeometry.CompactWidth the sidebar becomes an overlay.
    private const double MinMainWidth = 480, MinSessionWidth = 420, MinWindowHeight = 360;

    private readonly IWorkbenchHost _host;
    private readonly IAppSettingsStore _settings;
    private readonly InspectorView _inspector;
    private SessionListView? _sessionList;
    private ShellSession? _session;
    private bool _panelExpanded, _panelMinimized;
    private ShellPage _page = ShellPage.Empty;
    private bool _closingForExit;
    private bool _focusedOnce;
    private RectInt32? _normalBounds;
    // A session asked for before the store listed it (start-up, links): shown when it arrives.
    private string? _pendingSessionId;
    private InspectorPane? _pendingPane;
    private string _pageTitle = "D1V";

    public ShellWindow(ShellWindowKind kind, string? sessionId)
    {
        Kind = kind;
        SessionId = sessionId;
        _host = AppServices.Get<IWorkbenchHost>();
        _settings = AppServices.Get<IAppSettingsStore>();
        InitializeComponent();
        if (kind == ShellWindowKind.Main) UsageHost.Content = _host.CreateUsageFooter();

        _inspector = _host.CreateSidePanel(this, CreateTerminal);
        SidePanelHost.Content = _inspector;
        PanelHeader.Content = _inspector.MoveHeaderToTitleBar();
        PanelPreviews.Content = _inspector.Previews;
        PanelControls.SizeChanged += (_, _) => RequestTitleBarUpdate();
        _inspector.PresentationRequested += expanded =>
        {
            if (_page != ShellPage.Session) return;
            _panelMinimized = false;
            _panelExpanded = expanded || !DecideColumns().PanelFits;
            if (!_settings.Current.SidePanelVisible) SetPanelVisible(true, save: true);
            else ApplyLayout();
        };
        _inspector.LastTabMinimized += () =>
        {
            _panelExpanded = false;
            _panelMinimized = true;
            ApplyLayout();
        };
        _inspector.Emptied += () =>
        {
            if (!_panelExpanded) return;
            _panelExpanded = false;
            ApplyLayout();
        };

        SetUpChrome();
        SetUpSidebar();
        SetUpKeyboard();
        SetUpSplitters();
        ApplyAppearance();
        RestoreLayout();

        Activated += OnActivated;
        AppWindow.Closing += OnClosing;
        AppWindow.Changed += OnAppWindowChanged;
        foreach (var item in TitleItems) _titleWanted[item.Element] = item.Element.Visibility == Visibility.Visible;
        FolderMenu.Opening += (_, _) => { if (_session is { } current) BuildFolderMenu(current); };
        if (kind == ShellWindowKind.Main) BindUpdates();
        Root.Loaded += (_, _) =>
        {
            Guarded("loaded", UpdateAdaptiveLayout);
            RequestTitleBarUpdate();
            // The client area's size and the monitor's scale (DPI) both arrive here, also after a restore.
            if (Root.XamlRoot is { } xamlRoot)
                xamlRoot.Changed += (_, _) => { Guarded("xaml root changed", UpdateAdaptiveLayout); RequestTitleBarUpdate(); };
        };
        TitleBar.SizeChanged += (_, _) => RequestTitleBarUpdate();
        // What the title bar shows changed width (a chip appeared, the title grew): fit it again.
        TitleSessionArea.SizeChanged += (_, _) => RequestTitleBarUpdate();
        TitleAccessories.SizeChanged += (_, _) => RequestTitleBarUpdate();
        Root.SizeChanged += (_, _) => Guarded("size changed", UpdateAdaptiveLayout);
        Root.ActualThemeChanged += (_, _) => Guarded("theme changed", OnThemeChanged);
        AppServices.Get<D1V.Platform.SystemServices.ConnectivityMonitor>().Changed += online =>
            DispatcherQueue.TryEnqueue(() => SetTitleItem(OfflineChip, !online));
        _host.Catalog.Sessions.CollectionChanged += OnSessionsChanged;
        foreach (var session in _host.Catalog.Sessions) session.PropertyChanged += OnSessionPropertyChanged;
        _host.EntryChanged += UpdateEntry;
        // A fork made in the shown session opens in its place; the store's own pick at start-up does not move a page.
        // The sidebar highlights what the main window shows, so a pick made while a page is up is undone.
        Action<string> selected = id =>
        {
            if (Kind != ShellWindowKind.Main || id == _session?.Id) return;
            if (_page == ShellPage.Session) ShowSession(id, bringToFront: false);
            else DispatcherQueue.TryEnqueue(() => { if (_page != ShellPage.Session) _host.SelectSession(null); });
        };
        _host.SessionSelected += selected;
        Action<ConnectionStatus> connection = _ => DispatcherQueue.TryEnqueue(UpdateDaemonStatus);
        _host.Catalog.ConnectionChanged += connection;
        // The account row: name and plan, or "Not signed in"; its menu follows.
        Action account = () => DispatcherQueue.TryEnqueue(BuildAccountMenu);
        _host.AccountChanged += account;
        // The host and catalog outlive session windows: let go of them when the window closes.
        Closed += (_, _) =>
        {
            _host.Catalog.Sessions.CollectionChanged -= OnSessionsChanged;
            foreach (var session in _host.Catalog.Sessions) session.PropertyChanged -= OnSessionPropertyChanged;
            _host.EntryChanged -= UpdateEntry;
            _host.SessionSelected -= selected;
            _host.Catalog.ConnectionChanged -= connection;
            _host.AccountChanged -= account;
            ReleaseConversation();
            _inspector.ShowSession(null);
            _titleBarRecheck?.Stop();
        };
        UpdateEntry();

        if (kind == ShellWindowKind.Session && sessionId is not null) ShowSession(sessionId, bringToFront: false);
        else
        {
            ShowNewSession(new NewSessionRequest(), bringToFront: false);
            // The last session comes back once the store lists it.
            if (_settings.Current.LastSessionId is { } last && _sessionList?.Model.IsClosed(last) != true) ShowSession(last, bringToFront: false);
        }
    }

    public ShellWindowKind Kind { get; }
    public string? SessionId { get; private set; }
    public ShellSession? CurrentSession => _session;
    public ShellPage Page => _page;
    public bool IsForeground { get; private set; }
    public IntPtr WindowHandle => WinRT.Interop.WindowNative.GetWindowHandle(this);
    public XamlRoot? XamlRoot => Root.XamlRoot;
    public FrameworkElement RootElement => Root;

    /// <summary>The window came to the front or went to the back (the coordinator tracks what the user sees).</summary>
    public event Action<ShellWindow>? ForegroundChanged;
    /// <summary>The window shows another session.</summary>
    public event Action<ShellWindow>? SessionShown;

    // MARK: - Chrome

    private void SetUpChrome()
    {
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);
        AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Tall;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "D1V.ico"));
        UpdateMinimumSize();
        if (Kind == ShellWindowKind.Session)
        {
            SidebarColumn.Width = new GridLength(0);
            Sidebar.Visibility = Visibility.Collapsed;
            SidebarSplitter.Visibility = Visibility.Collapsed;
            SidebarToggleButton.Visibility = Visibility.Collapsed;
        }
        // Right-to-left languages mirror the whole window, title bar included.
        if (Loc.IsRightToLeft) Root.FlowDirection = FlowDirection.RightToLeft;
    }

    /// <summary>Theme and backdrop from Settings, applied live (App.ApplyAppearance calls this for every window).</summary>
    public void ApplyAppearance()
    {
        WindowChrome.ApplyAppearance(this, Root, _settings.Current);
        D1V.Workbench.Common.Ui.Theme = Root.RequestedTheme;
    }

    /// <summary>The content's theme changed (Settings, or the system with "System"): what is not a theme resource follows.</summary>
    private void OnThemeChanged()
    {
        WindowChrome.StyleCaptionButtons(AppWindow, Root.ActualTheme);
        D1V.Workbench.Common.Ui.Theme = Root.ActualTheme;
        UpdateTitleForeground();
        if (_session is not null) UpdateTitleArea();
    }

    private void UpdateTitleForeground() =>
        AppTitleText.Foreground = WindowChrome.ThemeResource<Brush>(Root, IsForeground ? "TextFillColorPrimaryBrush" : "TextFillColorTertiaryBrush");

    /// <summary>
    /// Runs a window event handler so that a failure is logged instead of ending the process: an
    /// exception thrown from an AppWindow.Changed or size handler is not caught by XAML's
    /// UnhandledException and takes the app down (minimising used to do exactly that).
    /// </summary>
    private static void Guarded(string what, Action action)
    {
        try { action(); }
        catch (Exception e) { Diagnostics.Log($"window {what}: {e}"); }
    }

    private bool IsMinimized =>
        AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized }
        || D1V.Platform.Native.Win32Public.IsMinimized(WindowHandle);

    // Title bar items that give way when the window is too narrow, lowest priority first. The caption
    // buttons' inset always stays clear: nothing may slide under minimise, maximise or close.
    private (FrameworkElement Element, int Priority, bool InAccessories)[] TitleItems =>
    [
        (BranchChip, 1, true),
        (AppTitleText, 2, false),
        (OfflineChip, 3, true),
        (StateChip, 4, true),
        (FolderButton, 5, true),
        (TitleSessionArea, 6, false),
        (InterruptButton, 8, true),
        (PanelToggleButton, 9, true),
    ];

    private const double TitleBoxMinWidth = 160, TitleBoxMaxWidth = 460, TitleBoxShrunkWidth = 96, AccessorySpacing = 8;

    // Which title bar items the window wants shown; FitTitleBar hides some of them when there is no room.
    private readonly Dictionary<FrameworkElement, bool> _titleWanted = new();
    private readonly HashSet<FrameworkElement> _titleHidden = new();
    private readonly TitleBarUpdateGate _titleBarGate = new();
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _titleBarRecheck;
    private int _titleBarRechecks;
    private bool _titleBarQueued, _updatingTitleBar;

    /// <summary>Shows or hides a title bar item; it shows only if the title bar has room for it.</summary>
    private void SetTitleItem(FrameworkElement element, bool wanted)
    {
        _titleWanted[element] = wanted;
        element.Visibility = wanted && !_titleHidden.Contains(element) ? Visibility.Visible : Visibility.Collapsed;
        RequestTitleBarUpdate();
    }

    /// <summary>
    /// Updates the title bar now and once more after the current layout pass (coalesced), so a change
    /// made before layout (a restore, a DPI change, a new chip) is measured with its final sizes.
    /// </summary>
    private void RequestTitleBarUpdate()
    {
        UpdateTitleBarRegions();
        if (_titleBarQueued) return;
        _titleBarQueued = true;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            _titleBarQueued = false;
            UpdateTitleBarRegions();
        });
    }

    /// <summary>
    /// After an update that was skipped (minimised, no size), the system may report the caption
    /// buttons' inset late: look again a few times over the next half second.
    /// </summary>
    private void ScheduleTitleBarRecheck()
    {
        _titleBarRechecks = 3;
        if (_titleBarRecheck is null)
        {
            _titleBarRecheck = DispatcherQueue.CreateTimer();
            _titleBarRecheck.Interval = TimeSpan.FromMilliseconds(150);
            _titleBarRecheck.IsRepeating = true;
            _titleBarRecheck.Tick += (timer, _) =>
            {
                if (--_titleBarRechecks <= 0) timer.Stop();
                UpdateTitleBarRegions();
            };
        }
        _titleBarRecheck.Start();
    }

    /// <summary>
    /// The title bar is one drag region; its buttons and the title box must take clicks, so they are
    /// passthrough regions. The caption buttons' width comes from the system (Left/RightInset).
    /// Skipped while the window is minimised or has no size (its insets and scale mean nothing then),
    /// but <see cref="TitleBarUpdateGate"/> remembers the skip, so the first request once the window
    /// can be measured again (restore, activation, size or DPI change) always updates and rechecks.
    /// Every length goes through <see cref="WindowGeometry"/> so none can be negative, NaN or infinite.
    /// </summary>
    private void UpdateTitleBarRegions()
    {
        if (_updatingTitleBar) return;
        _updatingTitleBar = true;
        try
        {
            if (Root.XamlRoot is not { } xamlRoot || AppWindow is not { } appWindow) { _titleBarGate.Request(canMeasure: false); return; }
            var action = _titleBarGate.Request(WindowGeometry.CanMeasure(IsMinimized, appWindow.Size.Width, appWindow.Size.Height));
            if (action == TitleBarUpdate.Skip) return;
            if (action == TitleBarUpdate.UpdateAndRecheck) ScheduleTitleBarRecheck();
            var scale = WindowGeometry.SafeScale(xamlRoot.RasterizationScale);
            var (left, right) = WindowGeometry.CaptionInsets(appWindow.TitleBar.LeftInset, appWindow.TitleBar.RightInset, scale);
            TitleRightInset.Width = new GridLength(right);
            TitleLeftInset.Width = new GridLength(left);
            FitTitleBar(ClientWidth(), left, right);
            TitleBar.UpdateLayout();
            var rects = new List<RectInt32>();
            foreach (var element in new FrameworkElement[] { SidebarToggleButton, EmojiButton, SessionTitleBox, TitleAccessories, PanelControls })
            {
                if (element.Visibility != Visibility.Visible || element.ActualWidth <= 0 || element.XamlRoot is null) continue;
                var parentVisible = element.Parent is not FrameworkElement { Visibility: Visibility.Collapsed };
                if (!parentVisible) continue;
                var bounds = element.TransformToVisual(null).TransformBounds(new Rect(0, 0, element.ActualWidth, element.ActualHeight));
                if (WindowGeometry.ToPixels(bounds.X, bounds.Y, bounds.Width, bounds.Height, scale) is { } r)
                    rects.Add(new RectInt32(r.X, r.Y, r.Width, r.Height));
            }
            InputNonClientPointerSource.GetForWindowId(appWindow.Id).SetRegionRects(NonClientRegionKind.Passthrough, rects.ToArray());
        }
        catch (Exception e)
        {
            // The title bar keeps its last regions; the next request tries again (and rechecks).
            _titleBarGate.Invalidate();
            Diagnostics.Log($"title bar regions: {e.Message}");
        }
        finally
        {
            _updatingTitleBar = false;
        }
    }

    /// <summary>
    /// Hides (or shrinks) title bar items so that the title bar's content always ends before the
    /// caption buttons' inset.
    /// </summary>
    private void FitTitleBar(double clientWidth, double leftInset, double rightInset)
    {
        if (!double.IsFinite(clientWidth) || clientWidth <= 0) return;
        var accessoriesShown = TitleAccessories.Visibility == Visibility.Visible;
        var infinite = new Size(double.PositiveInfinity, double.PositiveInfinity);
        // Measure everything the window wants at its natural width.
        SessionTitleBox.MinWidth = TitleBoxMinWidth;
        SessionTitleBox.MaxWidth = TitleBoxMaxWidth;
        var candidates = new List<(FrameworkElement Element, TitleBarItem Item)>();
        foreach (var (element, priority, inAccessories) in TitleItems)
        {
            var wanted = _titleWanted.TryGetValue(element, out var w) && w && (!inAccessories || accessoriesShown);
            if (!wanted) continue;
            if (element.Visibility != Visibility.Visible) element.Visibility = Visibility.Visible;
            element.Measure(infinite);
            var width = element.DesiredSize.Width + (inAccessories ? AccessorySpacing : 0);
            var min = width;
            if (ReferenceEquals(element, TitleSessionArea))
            {
                SessionTitleBox.Measure(infinite);
                min = Math.Max(0, width - SessionTitleBox.DesiredSize.Width + TitleBoxShrunkWidth);
            }
            candidates.Add((element, new TitleBarItem(element.Name, width, priority, Math.Min(min, width))));
        }
        TitleAppArea.Measure(infinite);
        var appFixed = TitleAppArea.DesiredSize.Width - (_titleWanted.GetValueOrDefault(AppTitleText) ? AppTitleText.DesiredSize.Width : 0);
        var available = clientWidth - leftInset - rightInset - appFixed - (accessoriesShown ? AccessorySpacing : 0);
        if (PanelHeader.Visibility == Visibility.Visible) available -= PanelHeader.Width + 4;
        var fit = WindowLayout.FitTitleBar(available, candidates.Select(c => c.Item).ToList());

        _titleHidden.Clear();
        foreach (var (element, _, _) in TitleItems)
        {
            var wanted = _titleWanted.GetValueOrDefault(element);
            var hidden = fit.Hidden.Contains(element.Name);
            if (wanted && hidden) _titleHidden.Add(element);
            var visibility = wanted && !hidden ? Visibility.Visible : Visibility.Collapsed;
            if (element.Visibility != visibility) element.Visibility = visibility;
        }
        // The session title gives up width before anything else of equal or higher priority goes.
        if (candidates.FirstOrDefault(c => ReferenceEquals(c.Element, TitleSessionArea)) is { Element: not null } session
            && fit.Widths.TryGetValue(session.Item.Key, out var given) && given < session.Item.Width)
        {
            var box = Math.Max(TitleBoxShrunkWidth, SessionTitleBox.DesiredSize.Width - (session.Item.Width - given));
            SessionTitleBox.MinWidth = Math.Min(TitleBoxMinWidth, box);
            SessionTitleBox.MaxWidth = box;
        }
    }

    /// <summary>The window's client width in DIPs (the XAML island's size), never the root grid's.</summary>
    private double ClientWidth()
    {
        if (Root.XamlRoot is { } xamlRoot && double.IsFinite(xamlRoot.Size.Width) && xamlRoot.Size.Width > 0) return xamlRoot.Size.Width;
        var scale = WindowGeometry.SafeScale(D1V.Platform.Native.Win32Public.DpiForWindow(WindowHandle) / 96.0);
        return AppWindow.ClientSize.Width / scale;
    }

    /// <summary>
    /// The smallest size the window can be dragged to. OverlappedPresenter takes physical pixels, so
    /// the DIP minimum is scaled for the window's monitor (and again when it moves to another DPI).
    /// </summary>
    private void UpdateMinimumSize()
    {
        if (AppWindow.Presenter is not OverlappedPresenter presenter) return;
        var scale = WindowGeometry.SafeScale(D1V.Platform.Native.Win32Public.DpiForWindow(WindowHandle) / 96.0);
        var width = (int)Math.Round((Kind == ShellWindowKind.Main ? MinMainWidth : MinSessionWidth) * scale);
        var height = (int)Math.Round(MinWindowHeight * scale);
        if (presenter.PreferredMinimumWidth != width) presenter.PreferredMinimumWidth = width;
        if (presenter.PreferredMinimumHeight != height) presenter.PreferredMinimumHeight = height;
    }

    private void OnActivated(object sender, WindowActivatedEventArgs args)
    {
        var foreground = args.WindowActivationState != WindowActivationState.Deactivated;
        AppTitleText.Foreground = WindowChrome.ThemeResource<Brush>(Root, foreground ? "TextFillColorPrimaryBrush" : "TextFillColorTertiaryBrush");
        if (foreground && !_focusedOnce)
        {
            // Nothing should show a keyboard focus rectangle at launch (the hamburger button is the
            // first tab stop): focus the composer, or the window itself, programmatically.
            _focusedOnce = true;
            DispatcherQueue.TryEnqueue(FocusContent);
        }
        if (foreground != IsForeground)
        {
            IsForeground = foreground;
            ForegroundChanged?.Invoke(this);
        }
        // Coming back from minimised (taskbar, Alt+Tab, tray) activates the window: the caption
        // buttons' inset is known again, so the title bar's regions are recomputed.
        if (foreground) RequestTitleBarUpdate();
    }

    public void BringToFront()
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        AppWindow.Show(true);
        Activate();
        D1V.Platform.Native.Win32Public.ForceForeground(WindowHandle);
    }

    /// <summary>
    /// Shows the window minimised without activating it or taking the foreground (a start at sign-in
    /// with the tray off). XAML content loads as usual; the title bar is measured on the first restore.
    /// </summary>
    public void ShowMinimizedWithoutActivating()
    {
        Guarded("show minimized", () => D1V.Platform.Native.Win32Public.ShowMinimizedWithoutActivating(WindowHandle));
    }

    public void Minimize()
    {
        // Minimising raises AppWindow.Changed synchronously; nothing in it may end the app.
        Guarded("minimize", () => { if (AppWindow.Presenter is OverlappedPresenter presenter) presenter.Minimize(); });
    }

    // MARK: - Layout persistence

    private void RestoreLayout()
    {
        var settings = _settings.Current;
        var dpi = D1V.Platform.Native.Win32Public.DpiForWindow(WindowHandle);
        var placement = Kind == ShellWindowKind.Main ? settings.MainWindow
            : SessionId is not null && settings.SessionWindows.TryGetValue(SessionId, out var p) ? p : null;
        WindowChrome.Restore(AppWindow, placement, Kind == ShellWindowKind.Main ? new SizeInt32(1360, 860) : new SizeInt32(1000, 760), dpi);
        _normalBounds = new RectInt32(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
        _sidebarWidth = WindowGeometry.ClampColumn(settings.SidebarWidth, MinSidebar, MaxSidebar, DefaultSidebarWidth);
        _panelWidth = WindowGeometry.ClampColumn(settings.SidePanelWidth, MinPanel, MaxPanel, DefaultPanelWidth);
        ApplyLayout();
    }

    private void SaveLayout()
    {
        if (App.Current?.Options.ScreenshotPath is not null) return;
        var placement = WindowChrome.Capture(AppWindow, D1V.Platform.Native.Win32Public.DpiForWindow(WindowHandle), _normalBounds);
        _settings.Update(s =>
        {
            if (Kind == ShellWindowKind.Main) s.MainWindow = placement;
            else if (SessionId is not null) s.SessionWindows[SessionId] = placement;
        });
    }

    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        try
        {
            // A minimised window reports a sentinel position and no size: never remember those as its frame.
            if ((args.DidPositionChange || args.DidSizeChange) && sender.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Restored }
                && !D1V.Platform.Native.Win32Public.IsMinimized(WindowHandle) && sender.Size.Width > 0 && sender.Size.Height > 0)
                _normalBounds = new RectInt32(sender.Position.X, sender.Position.Y, sender.Size.Width, sender.Size.Height);
            if (args.DidSizeChange || args.DidPresenterChange || args.DidPositionChange) UpdateMinimumSize();
            // Restore, maximise, a move to another monitor (DPI) or showing a hidden window: the
            // insets and the client width may have changed. A request while still minimised is
            // remembered by the gate and answered by the next one (activation, size, recheck).
            if (args.DidSizeChange || args.DidPresenterChange || args.DidPositionChange || args.DidVisibilityChange)
            {
                Guarded("adaptive layout", UpdateAdaptiveLayout);
                RequestTitleBarUpdate();
            }
        }
        catch (Exception e)
        {
            Diagnostics.Log($"window changed: {e}");
        }
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        SaveLayout();
        if (_closingForExit) return;
        var coordinator = AppServices.Get<ShellCoordinator>();
        // With "keep running in background", closing the main window hides it to the tray.
        if (Kind == ShellWindowKind.Main && coordinator.KeepsRunning)
        {
            args.Cancel = true;
            AppWindow.Hide();
        }
    }

    public void CloseForExit()
    {
        _closingForExit = true;
        Close();
    }

    // MARK: - Splitters

    private void SetUpSplitters()
    {
        // Drags change the live widths; ApplyLayout keeps them within what the window has room for.
        SidebarSplitter.Dragged += delta =>
        {
            _sidebarWidth = WindowGeometry.ClampColumn(SidebarColumn.ActualWidth + delta, MinSidebar, MaxSidebar, DefaultSidebarWidth);
            ApplyLayout();
        };
        SidebarSplitter.DragCompleted += () => { _sidebarWidth = WindowGeometry.ClampColumn(SidebarColumn.ActualWidth, MinSidebar, MaxSidebar, DefaultSidebarWidth); _settings.Update(s => s.SidebarWidth = _sidebarWidth); };
        SidebarSplitter.Reset += () => { _sidebarWidth = DefaultSidebarWidth; _settings.Update(s => s.SidebarWidth = DefaultSidebarWidth); ApplyLayout(); };
        // The panel grows when its splitter moves towards the start.
        PanelSplitter.Dragged += delta =>
        {
            _panelWidth = WindowGeometry.ClampColumn(PanelColumn.ActualWidth - delta, MinPanel, MaxPanel, DefaultPanelWidth);
            ApplyLayout();
        };
        PanelSplitter.DragCompleted += () => { _panelWidth = WindowGeometry.ClampColumn(PanelColumn.ActualWidth, MinPanel, MaxPanel, DefaultPanelWidth); _settings.Update(s => s.SidePanelWidth = _panelWidth); };
        PanelSplitter.Reset += () => { _panelWidth = DefaultPanelWidth; _settings.Update(s => s.SidePanelWidth = DefaultPanelWidth); ApplyLayout(); };
    }

    private void OnToggleSidebar(object sender, RoutedEventArgs e)
    {
        if (Kind != ShellWindowKind.Main || _coveredByEntry) return;
        // A narrow window opens the sidebar over the content and does not change the saved choice.
        if (_compact) { SetOverlayOpen(!_overlayOpen); return; }
        var show = !_settings.Current.SidebarVisible;
        _settings.Update(s => s.SidebarVisible = show);
        ApplyLayout();
    }

    // MARK: - Adaptive layout

    private bool _compact, _overlayOpen, _coveredByEntry, _searchClearedByEscape;
    // The last measured client width (DIPs; 0 until the window has one) and the live column widths.
    private double _clientWidth, _sidebarWidth = DefaultSidebarWidth, _panelWidth = DefaultPanelWidth;

    /// <summary>
    /// Follows the window's client width (not the root grid's: its columns could hold it open):
    /// below <see cref="WindowGeometry.CompactWidth"/> the sidebar stops taking a column (the
    /// conversation keeps the width) and the hamburger opens it as an overlay instead; before that
    /// the side panel gives way (<see cref="WindowLayout.DecideColumns"/>). A minimised window keeps
    /// its layout: its size means nothing.
    /// </summary>
    private void UpdateAdaptiveLayout()
    {
        if (IsMinimized) return;
        var width = ClientWidth();
        if (!double.IsFinite(width) || width <= 0) return;
        _clientWidth = width;
        var compact = Kind == ShellWindowKind.Main && WindowGeometry.IsCompact(width);
        if (compact != _compact)
        {
            _compact = compact;
            _overlayOpen = false;
        }
        ApplyLayout();
    }

    private ShellColumns DecideColumns() => WindowLayout.DecideColumns(_clientWidth, Kind == ShellWindowKind.Main,
        _settings.Current.SidebarVisible, _sidebarWidth, MinSidebar,
        _page == ShellPage.Session && !_panelMinimized && _settings.Current.SidePanelVisible, _panelWidth, MinPanel);

    /// <summary>The one place that decides the columns: where the sidebar is and whether it and the side panel show.</summary>
    private void ApplyLayout()
    {
        var columns = DecideColumns();
        ApplySidebarLayout(columns);
        // The side panel: only beside a session, and only when it fits beside the conversation.
        var expanded = _panelExpanded && _page == ShellPage.Session && _settings.Current.SidePanelVisible;
        SidePanel.Visibility = expanded || columns.Panel > 0 ? Visibility.Visible : Visibility.Collapsed;
        _inspector.SetExpanded(expanded);
        PanelSplitter.Visibility = expanded ? Visibility.Collapsed : SidePanel.Visibility;
        ContentLayer.Visibility = expanded || _coveredByEntry ? Visibility.Collapsed : Visibility.Visible;
        PanelColumn.Width = new GridLength(expanded ? Math.Max(0, _clientWidth - columns.Sidebar) : columns.Panel);
        // The tabs start at the panel's left edge: the toggle and the caption buttons after them sit over the panel too.
        var afterTabs = TitleRightInset.Width.Value + PanelToggleButton.Width + PanelControls.Spacing + PanelControls.Padding.Right;
        PanelHeader.Width = Math.Max(214, Math.Min(_clientWidth - 420, expanded ? _clientWidth - columns.Sidebar - 200 : columns.Panel - afterTabs));
        PanelHeader.Visibility = SidePanel.Visibility;
        var sessionPage = _page == ShellPage.Session;
        PanelToggleButton.IsEnabled = sessionPage && (expanded || columns.PanelFits);
        PanelToggleButton.IsChecked = SidePanel.Visibility == Visibility.Visible;
        ToolTipService.SetToolTip(PanelToggleButton, Loc.Get(sessionPage && !columns.PanelFits ? "PanelToggle_NoRoom" : "PanelToggle_ToolTip"));
    }

    private void ApplySidebarLayout(ShellColumns columns)
    {
        if (Kind != ShellWindowKind.Main) return;
        if (_compact)
        {
            var open = _overlayOpen && !_coveredByEntry;
            var width = _clientWidth > 0 ? Math.Clamp(_clientWidth - 48, MinSidebar, DefaultSidebarWidth) : DefaultSidebarWidth;
            SidebarColumn.Width = new GridLength(0);
            SidebarSplitter.Visibility = Visibility.Collapsed;
            Grid.SetColumnSpan(Sidebar, 2);
            Canvas.SetZIndex(Sidebar, 7);
            Sidebar.HorizontalAlignment = HorizontalAlignment.Left;
            Sidebar.Width = WindowGeometry.SafeLength(width, DefaultSidebarWidth);
            SidebarOverlayFill.Width = Sidebar.Width;
            Sidebar.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
            SidebarOverlayFill.Visibility = SidebarScrim.Visibility = Sidebar.Visibility;
        }
        else
        {
            var show = _settings.Current.SidebarVisible && !_coveredByEntry;
            Grid.SetColumnSpan(Sidebar, 1);
            Canvas.SetZIndex(Sidebar, 0);
            Sidebar.HorizontalAlignment = HorizontalAlignment.Stretch;
            Sidebar.Width = double.NaN;
            Sidebar.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            SidebarSplitter.Visibility = Sidebar.Visibility;
            // The column keeps its width under the entry screen (SidebarVisible, not show), so nothing jumps when it goes.
            SidebarColumn.Width = new GridLength(columns.Sidebar);
            SidebarOverlayFill.Visibility = SidebarScrim.Visibility = Visibility.Collapsed;
        }
    }

    private void SetOverlayOpen(bool open)
    {
        if (!_compact && open) return;
        if (_overlayOpen == open) return;
        var focusInside = !open && FocusIsWithin(Sidebar);
        _overlayOpen = open;
        ApplyLayout();
        if (open) DispatcherQueue.TryEnqueue(() => NewSessionButton.Focus(FocusState.Programmatic));
        else if (focusInside) SidebarToggleButton.Focus(FocusState.Programmatic);
    }

    private void OnScrimTapped(object sender, TappedRoutedEventArgs e) => SetOverlayOpen(false);

    private bool FocusIsWithin(DependencyObject container)
    {
        if (Root.XamlRoot is not { } xamlRoot) return false;
        for (var node = FocusManager.GetFocusedElement(xamlRoot) as DependencyObject; node is not null; node = VisualTreeHelper.GetParent(node))
            if (ReferenceEquals(node, container)) return true;
        return false;
    }

    /// <summary>
    /// While the entry screen (sign in) covers the window, nothing behind it can be reached: not by
    /// pointer, Tab, access keys, shortcuts or a screen reader. Collapsing is invisible (the entry
    /// layer is opaque) and, unlike hit-test or AccessibilityView settings on a container, also takes
    /// the children out of the UI Automation tree.
    /// </summary>
    private void SetCoveredByEntry(bool covered)
    {
        _coveredByEntry = covered;
        ContentLayer.Visibility = covered ? Visibility.Collapsed : Visibility.Visible;
        SidePanelHost.Visibility = covered ? Visibility.Collapsed : Visibility.Visible;
        foreach (var splitter in new[] { SidebarSplitter, PanelSplitter })
        {
            splitter.IsTabStop = !covered;
            splitter.IsHitTestVisible = !covered;
            AutomationProperties.SetAccessibilityView(splitter, covered ? Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw : Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Content);
        }
        if (covered) _overlayOpen = false;
        ApplyLayout();
    }

    private void OnTogglePanel(object sender, RoutedEventArgs e) => SetPanelVisible(PanelToggleButton.IsChecked == true, save: true);

    private void SetPanelVisible(bool visible, bool save)
    {
        _panelMinimized = false;
        if (!visible) _panelExpanded = false;
        if (save) _settings.Update(s => s.SidePanelVisible = visible);
        ApplyLayout();
    }

    // MARK: - Sidebar

    private void SetUpSidebar()
    {
        // Buttons whose content is a layout of several texts have no name of their own for Narrator and UI Automation.
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(NewSessionButton, Loc.Get("NewSessionText/Text"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(BackgroundTasksButton, Loc.Get("BackgroundTasksText/Text"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(ProjectsButton, Loc.Get("ProjectsText/Text"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(CommunityButton, Loc.Get("CommunityText/Text"));
        if (Kind == ShellWindowKind.Main)
        {
            _sessionList = _host.CreateSessionList(this);
            // Typing in the list starts a search.
            _sessionList.TypeToSearch += text =>
            {
                SearchBox.Text += text;
                SearchBox.Focus(FocusState.Keyboard);
            };
            SessionListHost.Content = _sessionList;
            ArchivedProjectsButton.Click += (_, _) => _sessionList.ArchiveMenu().ShowAt(ArchivedProjectsButton);
            UpdateBackgroundTaskCount();
            // Esc in the search box clears the filter (and returns to the list); with nothing to clear,
            // Esc closes the sidebar when it is open over a narrow window.
            SearchBox.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, e) =>
            {
                if (e.Key != VirtualKey.Escape || SearchBox.Text.Length == 0) return;
                SearchBox.Text = "";
                _sessionList.Query = "";
                _searchClearedByEscape = true;
                _sessionList.Focus(FocusState.Keyboard);
                e.Handled = true;
            }), handledEventsToo: true);
            Sidebar.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, e) =>
            {
                if (e.Key != VirtualKey.Escape) return;
                if (_searchClearedByEscape) { _searchClearedByEscape = false; return; }
                if (_compact && _overlayOpen) { SetOverlayOpen(false); e.Handled = true; }
            }), handledEventsToo: true);
        }
        UpdateDaemonStatus();
        BuildAccountMenu();
    }

    private void OnSessionsChanged(object? sender, NotifyCollectionChangedEventArgs e)
    {
        if (e.NewItems is not null) foreach (ShellSession s in e.NewItems) s.PropertyChanged += OnSessionPropertyChanged;
        if (e.OldItems is not null) foreach (ShellSession s in e.OldItems) s.PropertyChanged -= OnSessionPropertyChanged;
        ResumeUpdateWhenIdle();
        UpdateBackgroundTaskCount();
        if (_pendingSessionId is { } pending && _host.Catalog.Find(pending) is not null)
        {
            DispatcherQueue.TryEnqueue(() => { if (_pendingSessionId == pending) ShowSession(pending, bringToFront: false); });
            return;
        }
        // The shown session was archived: the main window goes to New Session, a session window closes.
        if (_session is not null && _host.Catalog.Find(_session.Id) is null)
        {
            if (Kind == ShellWindowKind.Session) Close();
            else ShowNewSession(new NewSessionRequest(), bringToFront: false);
        }
    }

    private void OnSessionPropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(ShellSession.BackgroundTasks)) UpdateBackgroundTaskCount();
        if (e.PropertyName is nameof(ShellSession.BackgroundTasks) or nameof(ShellSession.State)) ResumeUpdateWhenIdle();
        if (sender == _session) DispatcherQueue.TryEnqueue(UpdateTitleArea);
    }

    private void UpdateBackgroundTaskCount()
    {
        if (Kind != ShellWindowKind.Main) return;
        BackgroundTasksCount.Text = _host.Catalog.Sessions.Sum(s => s.BackgroundTasks) is var n && n > 0 ? n.ToString() : "";
    }

    private void OnSearchTextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (_sessionList is not null) _sessionList.Query = sender.Text;
    }

    private static MenuFlyoutItem MenuItem(string key, string glyph, Action action)
    {
        var item = new MenuFlyoutItem { Text = Loc.Get(key), Icon = new FontIcon { Glyph = glyph } };
        item.Click += (_, _) => action();
        return item;
    }

    private static void CopyText(string text)
    {
        var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
        package.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
    }

    private void UpdateDaemonStatus()
    {
        if (_host.IsDemo) { DaemonStatusText.Text = Loc.Get("Daemon_Demo"); return; }
        DaemonStatusText.Text = _host.Catalog.Connection switch
        {
            ConnectionStatus.Connected => Loc.Get("Daemon_Connected"),
            ConnectionStatus.Connecting => Loc.Get("Daemon_Connecting"),
            ConnectionStatus.NotInstalled => Loc.Get("Daemon_NotInstalled"),
            _ => Loc.Get("Daemon_Disconnected"),
        };
    }

    private void BuildAccountMenu()
    {
        var account = _host.Account;
        AccountName.Text = account.Title;
        AccountPicture.Initials = account.IsSignedIn ? account.Initials : "";
        D1V.Workbench.Settings.ProfileAvatar.SetSource(AccountPicture, account.PictureUrl);
        ToolTipService.SetToolTip(AccountButton, account.IsSignedIn && account.Subtitle.Length > 0 ? $"{account.Title}\n{account.Subtitle}" : account.Title);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(AccountButton, account.Title);
        AccountMenu.Items.Clear();
        AccountMenu.Items.Add(MenuItem("Update_New", "\uE735", () => _ = ShowReleaseTourAsync(replay: true)));
        AccountMenu.Items.Add(MenuItem("Menu_Settings", "", () => App.Current?.ShowSettings()));
        if (account.IsSignedIn)
        {
            AccountMenu.Items.Add(MenuItem("Menu_Account", "\uE77B", () => App.Current?.ShowSettings("account")));
            AccountMenu.Items.Add(MenuItem("Menu_SignOut", "\uF3B1", () => _ = ConfirmSignOutAsync()));
        }
        else
        {
            // Sign-in is the entry screen; it also offers the local workbench without an account.
            AccountMenu.Items.Add(MenuItem("Menu_SignIn", "\uE77B", _host.ShowEntry));
        }
        AccountMenu.Items.Add(new MenuFlyoutSeparator());
        AccountMenu.Items.Add(MenuItem("Menu_Quit", "", () => App.Current?.Exit()));
    }

    /// <summary>Sign Out from the account menu, asked first (as on the Mac). Local sessions stay.</summary>
    private async Task ConfirmSignOutAsync()
    {
        if (Content?.XamlRoot is not { } root) return;
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Title = Loc.Get("SignOut_Title"),
            Content = Loc.Get("SignOut_Detail"),
            PrimaryButtonText = Loc.Get("Menu_SignOut"),
            CloseButtonText = Loc.Get("SignOut_Cancel"),
            DefaultButton = ContentDialogButton.Close,
        };
        if (await dialog.ShowAsync() == ContentDialogResult.Primary) _host.SignOut();
    }

    // MARK: - Pages

    public void ShowSession(string sessionId, bool bringToFront)
    {
        if (_host.Catalog.Find(sessionId) is not { } session)
        {
            // The list may not have arrived yet (the store connects after the window opens).
            if (_host.Catalog.Connection != ConnectionStatus.Connected || _host.Catalog.Sessions.Count == 0) _pendingSessionId = sessionId;
            if (bringToFront) BringToFront();
            return;
        }
        _pendingSessionId = null;
        if (_overlayOpen) SetOverlayOpen(false);
        // A session already open in its own window is shown there.
        if (Kind == ShellWindowKind.Main && App.Current?.Windows.FirstOrDefault(w => w.Kind == ShellWindowKind.Session && w.SessionId == sessionId) is { } own)
        {
            own.BringToFront();
            return;
        }
        if (SessionId != session.Id) _panelMinimized = _panelExpanded = false;
        _session = session;
        SessionId = session.Id;
        // Removing the focused page moves focus to the next tab stop (the sidebar's splitter) with a
        // keyboard focus visual: keep it in the content instead. Asked before the page goes, or the
        // answer is about where focus fell.
        var refocus = ContentHasFocus();
        _page = ShellPage.Session;
        PageHost.Visibility = Visibility.Collapsed;
        PageHost.Content = null;
        HighlightPage(ShellPage.Session, "");
        var parts = _host.CreateConversation(session, this);
        ReleaseConversation();
        TranscriptHost.Content = parts.Transcript;
        ComposerHost.Content = parts.Composer;
        TranscriptHost.Visibility = ComposerHost.Visibility = Visibility.Visible;
        ApplyLayout();
        _inspector.ShowSession(session.Id);
        if (_pendingPane is { } pane) { _pendingPane = null; OpenSidePane(pane); }
        if (refocus) DispatcherQueue.TryEnqueue(FocusContent);
        UpdateTitleArea();
        if (Kind == ShellWindowKind.Main) _host.SelectSession(session.Id);
        session.IsUnread = false;
        if (Kind == ShellWindowKind.Main) _settings.Update(s => s.LastSessionId = session.Id);
        SessionShown?.Invoke(this);
        if (bringToFront) BringToFront();
    }

    public void ShowSession(string sessionId) => ShowSession(sessionId, bringToFront: false);

    public void ShowNewSession(NewSessionRequest request, bool bringToFront)
    {
        ShowPage(ShellPage.NewSession, _host.CreateNewSessionPage(request, this), Loc.Get("Page_NewSession"));
        if (bringToFront) BringToFront();
    }

    public void ShowNewSession(NewSessionRequest request) => ShowNewSession(request, bringToFront: false);

    public void ShowBackgroundTasks(bool bringToFront)
    {
        ShowPage(ShellPage.BackgroundTasks, _host.CreateBackgroundTasksPage(this), Loc.Get("Page_BackgroundTasks"));
        if (bringToFront) BringToFront();
    }

    public void ShowBackgroundTasks() => ShowBackgroundTasks(bringToFront: false);

    public void ShowCloudPage(CloudPage page)
    {
        ShowPage(ShellPage.Cloud, _host.CreateCloudPage(page), CloudPages.Title(page));
    }

    public void ShowSettings(string? page) => App.Current?.ShowSettings(page);

    public void OpenSessionInNewWindow(string sessionId) => App.Current?.OpenSessionWindow(sessionId);

    private void ShowPage(ShellPage page, UIElement content, string title)
    {
        _pendingSessionId = null;
        if (_overlayOpen) SetOverlayOpen(false);
        var refocus = ContentHasFocus();
        _pageTitle = title;
        _panelMinimized = _panelExpanded = false;
        _page = page;
        _session = null;
        if (Kind == ShellWindowKind.Main) SessionId = null;
        PageHost.Content = content;
        PageHost.Visibility = Visibility.Visible;
        HighlightPage(page, title);
        ReleaseConversation();
        TranscriptHost.Content = ComposerHost.Content = null;
        TranscriptHost.Visibility = ComposerHost.Visibility = Visibility.Collapsed;
        // Pages have no side panel; the toggle comes back with a session.
        ApplyLayout();
        _inspector.ShowSession(null);
        if (Kind == ShellWindowKind.Main) _host.SelectSession(null);
        SetTitleItem(TitleSessionArea, false);
        // While the entry screen covers the window the title stays "D1V"; UpdateEntry restores this one.
        AppTitleText.Text = EntryLayer.Visibility == Visibility.Visible ? "D1V" : title;
        Title = $"{title} – D1V";
        foreach (var chip in new FrameworkElement[] { StateChip, BranchChip, FolderButton, InterruptButton }) SetTitleItem(chip, false);
        SessionShown?.Invoke(this);
        DispatcherQueue.TryEnqueue(UpdateTitleBarRegions);
        if (refocus) DispatcherQueue.TryEnqueue(FocusContent);
    }

    /// <summary>The sidebar row of the page shown (none for a session, which has its own row).</summary>
    private void HighlightPage(ShellPage page, string title)
    {
        var selected = page switch
        {
            ShellPage.NewSession => NewSessionButton,
            ShellPage.BackgroundTasks => BackgroundTasksButton,
            ShellPage.Cloud => title == CloudPages.Title(CloudPage.Projects) ? ProjectsButton
                : title == CloudPages.Title(CloudPage.Community) ? CommunityButton : null,
            _ => null,
        };
        var plain = (Style)Application.Current.Resources["SubtleButtonStyle"];
        var marked = (Style)Root.Resources["SidebarSelectedButtonStyle"];
        foreach (var button in new[] { NewSessionButton, BackgroundTasksButton, ProjectsButton, CommunityButton })
        {
            button.Style = button == selected ? marked : plain;
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(button, button == selected ? Loc.Get("Page_Current") : "");
        }
    }

    /// <summary>The daemon kept an archived session's worktree because it has changes (WorktreeKeptAlert on the Mac).</summary>
    public async void ShowWorktreeKept(string? path, string? reason)
    {
        try
        {
            if (Root.XamlRoot is null) return;
            var message = string.IsNullOrEmpty(reason) ? Loc.Get("WorktreeKept_Message") : Loc.Format("WorktreeKept_Reason", reason);
            if (!string.IsNullOrEmpty(path)) message += "\n\n" + path;
            var dialog = new ContentDialog
            {
                Title = Loc.Get("WorktreeKept_Title"),
                Content = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
                CloseButtonText = Loc.Get("Common_OK"),
                PrimaryButtonText = string.IsNullOrEmpty(path) ? "" : Loc.Get("Menu_RevealInExplorer"),
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.ActualTheme,
            };
            if (await D1V.Controls.UI.ShowDialogAsync(dialog) == ContentDialogResult.Primary && path is not null)
                AppServices.Get<IShellLauncher>().RevealInExplorer(path, select: false);
        }
        catch (Exception e)
        {
            Diagnostics.Log($"worktree kept notice: {e.Message}");
        }
    }

    /// <summary>
    /// Lets go of the shown conversation: its model stops listening to the store, so a session that
    /// was visited once does not keep mapping rows for the rest of the run.
    /// </summary>
    private void ReleaseConversation()
    {
        if (TranscriptHost.Content is D1V.Workbench.Conversation.ConversationTranscriptView transcript) transcript.Model.Dispose();
    }

    /// <summary>True when focus is in the content column, nowhere, or on the hamburger (where the system puts it at launch).</summary>
    private bool ContentHasFocus()
    {
        if (Root.XamlRoot is not { } xamlRoot) return true;
        var focused = FocusManager.GetFocusedElement(xamlRoot) as DependencyObject;
        if (focused is null || ReferenceEquals(focused, SidebarToggleButton) || focused is SplitterHandle) return true;
        for (var node = focused; node is not null; node = VisualTreeHelper.GetParent(node))
            if (ReferenceEquals(node, ContentLayer)) return true;
        return false;
    }

    private void UpdateTitleArea()
    {
        if (_session is not { } session) return;
        SetTitleItem(TitleSessionArea, true);
        AppTitleText.Text = Kind == ShellWindowKind.Main ? "D1V" : session.FolderName;
        EmojiText.Text = string.IsNullOrEmpty(session.Emoji) ? "💬" : session.Emoji;
        if (SessionTitleBox.FocusState == FocusState.Unfocused) SessionTitleBox.Text = session.Title;
        Title = $"{session.Title} – D1V";
        ToolTipService.SetToolTip(SessionTitleBox, session.Title);

        SetTitleItem(StateChip, true);
        var brush = SessionStatus.BrushFor(session, Root);
        StateDot.Fill = brush;
        StateText.Text = session.NeedsYou ? Loc.Get("State_NeedsYou") : SessionStatus.StateTitle(session);
        StateChip.Background = new SolidColorBrush(((SolidColorBrush)brush).Color) { Opacity = 0.14 };

        SetTitleItem(BranchChip, session.Branch is not null);
        BranchText.Text = session.Branch ?? "";
        BranchGlyph.Glyph = session.IsWorktree ? "" : "";
        ToolTipService.SetToolTip(BranchChip, Loc.Get(session.IsWorktree ? "Branch_Worktree" : "Branch_Plain") + " · " + session.Branch);

        SetTitleItem(FolderButton, true);
        ToolTipService.SetToolTip(FolderButton, session.Folder);

        SetTitleItem(InterruptButton, session.IsActive);
        DispatcherQueue.TryEnqueue(UpdateTitleBarRegions);
    }

    private void BuildFolderMenu(ShellSession session)
    {
        FolderMenu.Items.Clear();
        var launcher = AppServices.Get<IShellLauncher>();
        foreach (var (title, exe) in ProjectEditors.Installed())
        {
            var item = new MenuFlyoutItem { Text = Loc.Format("Menu_OpenWithEditor", title), Icon = new FontIcon { Glyph = "" } };
            item.Click += (_, _) => Guarded("open editor", () => ProjectEditors.Open(exe, session.Folder));
            FolderMenu.Items.Add(item);
            _ = ProjectEditors.LoadIconAsync(item, exe);
        }
        FolderMenu.Items.Add(MenuItem("Menu_OpenInTerminal", "", () => launcher.OpenInTerminal(session.Folder)));
        FolderMenu.Items.Add(new MenuFlyoutSeparator());
        FolderMenu.Items.Add(MenuItem("Menu_CopyPath", "", () => CopyText(session.Folder)));
        if (Kind == ShellWindowKind.Main)
            FolderMenu.Items.Add(MenuItem("Menu_OpenInNewWindow", "", () => App.Current?.OpenSessionWindow(session.Id)));
        FolderMenu.Items.Add(new MenuFlyoutSeparator());
        FolderMenu.Items.Add(MenuItem("Menu_RevealInExplorer", "", () => launcher.RevealInExplorer(session.Folder, select: false)));
    }

    private void OnTitleKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter) { CommitTitle(); Root.Focus(FocusState.Programmatic); e.Handled = true; }
        else if (e.Key == VirtualKey.Escape) { SessionTitleBox.Text = _session?.Title ?? ""; Root.Focus(FocusState.Programmatic); e.Handled = true; }
    }

    private void OnTitleLostFocus(object sender, RoutedEventArgs e) => CommitTitle();

    private void CommitTitle()
    {
        if (_session is not { } session) return;
        var title = SessionTitleBox.Text.Trim();
        if (title.Length == 0 || title == session.Title) { SessionTitleBox.Text = session.Title; return; }
        _ = _host.Catalog.RenameAsync(session.Id, title);
    }

    private void OnInterrupt(object sender, RoutedEventArgs e) => Interrupt();

    private void Interrupt()
    {
        if (_session is { IsActive: true } session) _ = _host.Catalog.InterruptAsync(session.Id);
    }

    private void OnNewSession(object sender, RoutedEventArgs e) => ShowNewSession(new NewSessionRequest(), bringToFront: false);
    private void OnImportSessions(object sender, RoutedEventArgs e) => D1V.Controls.AsyncHandler.Run(() => _host.ShowSessionImportAsync(this));

    private void OnBackgroundTasks(object sender, RoutedEventArgs e) => ShowBackgroundTasks(bringToFront: false);
    private void OnProjects(object sender, RoutedEventArgs e) => ShowCloudPage(CloudPage.Projects);
    private void OnCommunity(object sender, RoutedEventArgs e) => ShowCloudPage(CloudPage.Community);

    public void ShowBanner(string title, string message, InfoBarSeverity severity)
    {
        Banner.ActionButton = null;
        Banner.Title = title;
        Banner.Message = message;
        Banner.Severity = severity;
        Banner.IsOpen = true;
    }

    /// <summary>
    /// Something threw that nothing handled: the app keeps running, but what the window shows may be
    /// half-updated. A bar says so (not a dialog: work goes on) and offers to load the session again,
    /// which rebuilds its page from the store.
    /// </summary>
    public void ShowFailure(bool rebuildState = false)
    {
        // The page is rebuilt from the store right away, so no half-updated approval card stays
        // clickable (nothing is ever answered for the user). Once per half minute: a view that
        // fails while it is built would otherwise rebuild forever; then the bar's button does it.
        // When the failure came from the store or the reducer, the session's state itself is read
        // again from the daemon first (events.list).
        var now = Environment.TickCount64;
        if (_page == ShellPage.Session && _session is { } current && (rebuildState || now - _lastFailureReload > 30_000))
        {
            _lastFailureReload = now;
            if (rebuildState) _ = AppServices.Get<D1V.Workbench.Common.WorkbenchServices>().Store.RebuildTranscriptAsync(current.Id);
            ReloadSession(current.Id);
        }
        Banner.Title = Loc.Get("Failure_Title");
        Banner.Message = Loc.Get("Failure_Message");
        Banner.Severity = InfoBarSeverity.Error;
        if (_session is { } session)
        {
            var reload = new Button { Content = Loc.Get("Failure_Reload") };
            var id = session.Id;
            reload.Click += (_, _) =>
            {
                Banner.IsOpen = false;
                // Reload reads the session again from the daemon: whatever went wrong, it comes back whole.
                _ = AppServices.Get<D1V.Workbench.Common.WorkbenchServices>().Store.RebuildTranscriptAsync(id);
                ReloadSession(id);
            };
            Banner.ActionButton = reload;
        }
        else Banner.ActionButton = null;
        Banner.IsOpen = true;
    }

    private long _lastFailureReload = -60_000;

    /// <summary>Builds the session's page again from the store (after an unexpected error).</summary>
    public void ReloadSession(string sessionId)
    {
        if (_page != ShellPage.Session || SessionId != sessionId) return;
        ShowSession(sessionId, bringToFront: false);
    }

    // MARK: - Side panel

    public void OpenSidePane(InspectorPane pane)
    {
        if (_session is null)
        {
            if (_pendingSessionId is not null) _pendingPane = pane;
            return;
        }
        // In a window too narrow for the panel the pane is still selected; it shows once there is room.
        if (_panelMinimized || !_settings.Current.SidePanelVisible) SetPanelVisible(true, save: true);
        _inspector.Open(pane);
    }

    /// <summary>
    /// The Terminal pane: the session's shell (ConPTY) in its folder, one per session, kept in the
    /// pool when the tab closes so reopening it shows the same shell.
    /// </summary>
    private FrameworkElement? CreateTerminal(string sessionId)
    {
        if (_host.Catalog.Find(sessionId) is not { } session) return null;
        var folder = session.Folder;
        // Demo sessions live in folders that do not exist: their shell starts in the user's profile.
        if (!Directory.Exists(folder))
        {
            if (!_host.IsDemo) return null;
            folder = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        }
        var view = new TerminalView(_settings);
        view.Attach(AppServices.Get<TerminalPool>().Get(session.Id, folder));
        view.Loaded += (_, _) => view.FocusTerminal();
        return view;
    }

    // MARK: - Entry

    /// <summary>Shows the entry screen over the window while the workbench is not open (signed out, local-only not chosen).</summary>
    private void UpdateEntry()
    {
        var view = _host.CreateEntryView();
        EntryHost.Content = view;
        var covered = view is not null;
        EntryLayer.Visibility = covered ? Visibility.Visible : Visibility.Collapsed;
        SetCoveredByEntry(covered);
        // Nothing behind the entry screen can be used, title bar buttons included.
        PanelControls.Visibility = covered ? Visibility.Collapsed : Visibility.Visible;
        TitleAccessories.Visibility = covered ? Visibility.Collapsed : Visibility.Visible;
        SidebarToggleButton.Visibility = covered || Kind != ShellWindowKind.Main ? Visibility.Collapsed : Visibility.Visible;
        if (covered)
        {
            SetTitleItem(TitleSessionArea, false);
            AppTitleText.Text = "D1V";
        }
        else if (_session is not null) UpdateTitleArea();
        else AppTitleText.Text = _pageTitle;
        DispatcherQueue.TryEnqueue(UpdateTitleBarRegions);
    }

    /// <summary>
    /// Puts focus in the composer, or on the first control without a focus rectangle (programmatic
    /// focus draws none), so nothing looks keyboard-focused at launch.
    /// </summary>
    private void FocusContent()
    {
        if (EntryLayer.Visibility == Visibility.Visible && FocusManager.FindFirstFocusableElement(EntryHost) is Control entry) entry.Focus(FocusState.Programmatic);
        else if (ComposerHost.Content is D1V.Workbench.Composer.ConversationComposerView composer)
        {
            if (composer.IsLoaded) composer.FocusField();
            else
            {
                RoutedEventHandler? once = null;
                once = (_, _) => { composer.Loaded -= once; composer.FocusField(); };
                composer.Loaded += once;
            }
        }
        else if (PageHost.Content is FrameworkElement { IsLoaded: false } loading)
        {
            // Not in the tree yet: try again once it is.
            RoutedEventHandler? once = null;
            once = (_, _) => { loading.Loaded -= once; DispatcherQueue.TryEnqueue(FocusContent); };
            loading.Loaded += once;
        }
        else if (PageHost.Content is D1V.Workbench.NewSession.NewSessionPage newSession) newSession.FocusMessage();
        else if (PageHost.Content is DependencyObject page && FocusManager.FindFirstFocusableElement(page) is Control first) first.Focus(FocusState.Programmatic);
        else Root.Focus(FocusState.Programmatic);
    }

    // MARK: - Keyboard

    private void SetUpKeyboard()
    {
        void Add(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, args) =>
            {
                // Under the entry screen the workbench's shortcuts do nothing (its own keys still work).
                if (_coveredByEntry) return;
                action();
                args.Handled = true;
            };
            Root.KeyboardAccelerators.Add(accelerator);
        }
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control;
        const VirtualKeyModifiers ctrlShift = VirtualKeyModifiers.Control | VirtualKeyModifiers.Shift;
        Add(VirtualKey.N, ctrl, () => ShowNewSession(new NewSessionRequest(), bringToFront: false));
        Add(VirtualKey.K, ctrl, FocusSearch);
        Add(VirtualKey.F, ctrl, FocusSearch);
        Add(VirtualKey.J, ctrl, () => OpenSidePane(InspectorPane.Terminal));
        Add(VirtualKey.D, ctrlShift, () => OpenSidePane(InspectorPane.Changes));
        Add(VirtualKey.F, ctrlShift, () => OpenSidePane(InspectorPane.Files));
        Add((VirtualKey)190 /* VK_OEM_PERIOD */, ctrl, Interrupt);
        Add((VirtualKey)188 /* VK_OEM_COMMA */, ctrl, () => App.Current?.ShowSettings());
        Add(VirtualKey.B, ctrl, () => OnToggleSidebar(this, new RoutedEventArgs()));
        // Route before the terminal and text editors can consume the key.
        Root.PreviewKeyDown += (_, e) =>
        {
            if (_coveredByEntry || e.Handled) return;
            if (e.Key == VirtualKey.W && _session is { } session)
            {
                if (SidePanel.Visibility == Visibility.Visible && CloseChord())
                {
                    if (_inspector.HasSelectedTab) _inspector.HandleCloseShortcut(e);
                    else
                    {
                        e.Handled = true;
                        if (!e.KeyStatus.WasKeyDown) SetPanelVisible(false, save: true);
                    }
                }
                else if (CloseChord())
                {
                    e.Handled = true;
                    if (!e.KeyStatus.WasKeyDown)
                    {
                        if (Kind == ShellWindowKind.Session) Close();
                        else _sessionList?.CloseView(session.Id);
                    }
                }
                return;
            }
            if (e.Key != VirtualKey.Tab) return;
            var state = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control);
            if ((state & Windows.UI.Core.CoreVirtualKeyStates.Down) == 0) return;
            var shift = (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
            CycleSession(shift ? -1 : 1);
            e.Handled = true;
        };
    }

    private static bool CloseChord()
    {
        static bool Down(VirtualKey key) =>
            (InputKeyboardSource.GetKeyStateForCurrentThread(key) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        return Down(VirtualKey.Control) && !Down(VirtualKey.Shift) && !Down(VirtualKey.Menu)
            && !Down(VirtualKey.LeftWindows) && !Down(VirtualKey.RightWindows);
    }

    private void FocusSearch()
    {
        if (Kind != ShellWindowKind.Main) { App.Current?.OpenMainWindow(); App.Current?.MainWindow?.FocusSearch(); return; }
        if (Sidebar.Visibility != Visibility.Visible) OnToggleSidebar(this, new RoutedEventArgs());
        SearchBox.Focus(FocusState.Keyboard);
    }

    private void CycleSession(int step)
    {
        // The sidebar's order (folder groups, forks under their parent); its keyboard navigation shows the session.
        if (_sessionList is not null && _session is not null)
        {
            if (step > 0) _sessionList.SelectNext(); else _sessionList.SelectPrevious();
            return;
        }
        var ordered = _host.Catalog.Sessions.OrderByDescending(s => s.UpdatedAt).Select(s => s.Id).ToList();
        if (ordered.Count == 0) return;
        var index = _session is null ? -1 : ordered.IndexOf(_session.Id);
        var next = ordered[((index + step) % ordered.Count + ordered.Count) % ordered.Count];
        ShowSession(next, bringToFront: false);
    }
}

/// <summary>Runs an action once after a burst of triggers (on the UI thread).</summary>
public sealed class DispatcherQueueDebouncer(Microsoft.UI.Dispatching.DispatcherQueue queue, TimeSpan delay, Action action)
{
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _timer;

    public void Trigger()
    {
        if (!queue.HasThreadAccess) { queue.TryEnqueue(Trigger); return; }
        _timer ??= CreateTimer();
        _timer.Stop();
        _timer.Start();
    }

    private Microsoft.UI.Dispatching.DispatcherQueueTimer CreateTimer()
    {
        var timer = queue.CreateTimer();
        timer.Interval = delay;
        timer.IsRepeating = false;
        timer.Tick += (_, _) => action();
        return timer;
    }
}
