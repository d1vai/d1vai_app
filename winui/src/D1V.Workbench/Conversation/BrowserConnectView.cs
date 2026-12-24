using System.ComponentModel;
using System.Diagnostics;
using D1V.Controls;
using D1V.Controls.Theme;
using D1V.Core.Localization;
using D1V.Core.Protocol;
using D1V.Core.Store;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Win32;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Connects the D1V browser extension (port of LocalBrowserConnectView): in the transcript a card
/// with one button, in Settings every installed browser with its own. The status is read only
/// while the view is on screen.
/// </summary>
public sealed class BrowserConnectView : UserControl
{
    private readonly StackPanel _column = new() { Spacing = 8 };
    private readonly Border _box = new();
    private LocalBrowserConnection? _connection;
    private CancellationTokenSource? _watch;
    private int _attempt;

    /// <summary>The Settings form: no card around it, one row per installed browser.</summary>
    public bool IsSettings { get; init; }

    public BrowserConnectView()
    {
        IsTabStop = false;
        _box.Child = _column;
        Content = _box;
        Loaded += (_, _) => Start();
        Unloaded += (_, _) => Stop();
        ActualThemeChanged += (_, _) => Render();
    }

    public LocalBrowserConnection? Connection
    {
        get => _connection;
        set
        {
            if (ReferenceEquals(_connection, value)) return;
            Stop();
            _connection = value;
            if (IsLoaded) Start();
            else Render();
        }
    }

    private void Start()
    {
        Stop();
        if (_connection is not { } connection) return;
        if (ReferenceEquals(connection.Actions, LocalBrowserActions.None)) connection.Actions = SystemActions;
        connection.PropertyChanged += OnChanged;
        _attempt = connection.Attempt;
        Watch(connection);
        Render();
    }

    private void Stop()
    {
        if (_connection is not null) _connection.PropertyChanged -= OnChanged;
        _watch?.Cancel();
        _watch = null;
    }

    private void Watch(LocalBrowserConnection connection)
    {
        _watch?.Cancel();
        var watch = _watch = new CancellationTokenSource();
        D1V.Controls.AsyncHandler.Run(() => connection.WatchAsync(watch.Token));
    }

    private void OnChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (_connection is not { } connection) return;
        if (connection.Attempt != _attempt)
        {
            _attempt = connection.Attempt;
            Watch(connection);
        }
        Render();
    }

    private void Render()
    {
        _column.Children.Clear();
        Visibility = _connection is null or { IsSupported: false } ? Visibility.Collapsed : Visibility.Visible;
        if (_connection is not { IsSupported: true } connection) return;
        var p = D1VPalette.For(ActualTheme);
        _box.Padding = IsSettings ? new Thickness(0) : new Thickness(12, 10, 12, 10);
        _box.Background = IsSettings || p.IsHighContrast ? null : p.Surface;
        _box.BorderBrush = p.Divider;
        _box.BorderThickness = new Thickness(IsSettings ? 0 : 1);
        _box.CornerRadius = new CornerRadius(8);
        _box.HorizontalAlignment = IsSettings ? HorizontalAlignment.Stretch : HorizontalAlignment.Left;
        _box.MaxWidth = IsSettings ? double.PositiveInfinity : 560;

        var connected = connection.Connected;
        if (!IsSettings)
        {
            _column.Children.Add(UI.Row(8, UI.Icon(Glyph.Globe, 14, p.SecondaryText),
                UI.Text(L.T("Connect your browser"), D1VTypography.Body, p.Text, D1VTypography.Medium)));
        }
        if (connected.Count > 0)
            _column.Children.Add(UI.Text(L.T("Connected: {0}", string.Join(", ", connected)), D1VTypography.Caption, p.Success, wrap: true));
        if (connection.Status is { } status)
        {
            var installed = status.Browsers.Where(b => b.Installed).ToList();
            if (installed.Count == 0)
                _column.Children.Add(UI.Text(L.T("No supported browser was found on this PC."), D1VTypography.Caption, p.SecondaryText, wrap: true));
            else if (IsSettings)
                foreach (var browser in installed)
                    _column.Children.Add(BrowserRow(connection, status, browser, p));
            else if (connected.Count == 0)
                _column.Children.Add(ConnectButton(connection, null, p));
        }
        if (connection.ShowsManualSteps)
        {
            foreach (var step in new[]
            {
                L.T("1. Open your browser's extensions page."),
                L.T("2. Turn on Developer mode."),
                L.T("3. Click Load unpacked and choose the folder shown in File Explorer."),
            })
                _column.Children.Add(UI.Text(step, D1VTypography.Caption, p.SecondaryText, wrap: true));
            var folder = UI.Outline(L.T("Show Folder"), p);
            folder.Click += (_, _) =>
            {
                try { connection.ShowExtensionFolder(); }
                catch (InvalidOperationException error)
                {
                    AsyncHandler.Report(error);
                    _column.Children.Add(UI.Text(error.Message, D1VTypography.Caption, p.Failure, wrap: true, selectable: true));
                }
            };
            _column.Children.Add(folder);
        }
        if (IsSettings)
            _column.Children.Add(UI.Text(L.T("Several browsers can be connected; a task stays in the browser it started in."), D1VTypography.Caption, p.TertiaryText, wrap: true));
        if (connection.Error is { } error)
            _column.Children.Add(UI.Text(error, D1VTypography.Caption, p.Failure, wrap: true, selectable: true));
    }

    private static FrameworkElement BrowserRow(LocalBrowserConnection connection, LocalBrowserStatus status, LocalBrowser browser, D1VPalette p)
    {
        var name = UI.Text(browser.Name, D1VTypography.Caption, p.Text);
        name.VerticalAlignment = VerticalAlignment.Center;
        FrameworkElement state = status.IsConnected(browser)
            ? UI.Text(L.T("Connected"), D1VTypography.Caption, p.Success)
            : ConnectButton(connection, browser.Id, p);
        AutomationProperties.SetName(state, browser.Name);
        return UI.Columns("*,auto", 8, name, state);
    }

    private static Button ConnectButton(LocalBrowserConnection connection, string? browserId, D1VPalette p)
    {
        // In the transcript it is the card's one action; in Settings, one of a list.
        var button = browserId is null ? UI.Filled(L.T("Connect"), p) : UI.Outline(L.T("Connect"), p);
        button.IsEnabled = !connection.IsConnecting;
        button.Click += (_, _) => D1V.Controls.AsyncHandler.Run(() => connection.ConnectAsync(browserId));
        return button;
    }

    // MARK: Windows

    private static readonly LocalBrowserActions SystemActions = new(OpenStore, ShowFolder, DefaultBrowser);

    private static void OpenStore(string url, string? browserId)
    {
        // Only a web page is ever handed to the shell or a browser.
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps) return;
        var program = browserId switch
        {
            "chrome" => "chrome.exe",
            "edge" => "msedge.exe",
            "brave" => "brave.exe",
            _ => null,
        };
        if (program is not null)
        {
            try
            {
                Process.Start(new ProcessStartInfo(program, uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();
                return;
            }
            catch (Win32Exception) { }
        }
        // Thrown to ConnectAsync, which shows it on the card.
        try { Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true })?.Dispose(); }
        catch (Win32Exception error) { throw new InvalidOperationException(ConversationStrings.Format("BrowserOpenFailed", uri.AbsoluteUri), error); }
    }

    private static void ShowFolder(string path)
    {
        var failed = ConversationStrings.Format("FolderOpenFailed", path);
        if (!Directory.Exists(path)) throw new InvalidOperationException(failed);
        var start = new ProcessStartInfo("explorer.exe") { UseShellExecute = false };
        start.ArgumentList.Add(path);
        try { Process.Start(start)?.Dispose(); }
        catch (Win32Exception error) { throw new InvalidOperationException(failed, error); }
    }

    private static string? DefaultBrowser()
    {
        if (!OperatingSystem.IsWindows()) return null;
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice");
        return LocalBrowserActions.BrowserIdOfProgId(key?.GetValue("ProgId") as string);
    }
}
