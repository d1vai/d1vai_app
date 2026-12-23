using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Store;

/// <summary>What opens pages and folders for a browser connection; the views supply it.</summary>
/// <param name="OpenStore">Opens the store page in the browser with this id (the default one when null).</param>
/// <param name="ShowFolder">Shows the unpacked extension's folder.</param>
/// <param name="DefaultBrowserId">The user's default browser, as a daemon browser id.</param>
public sealed record LocalBrowserActions(Action<string, string?> OpenStore, Action<string> ShowFolder, Func<string?> DefaultBrowserId)
{
    public static readonly LocalBrowserActions None = new((_, _) => { }, _ => { }, () => null);

    /// <summary>The daemon's browser id of a Windows URL handler (the ProgId behind https links).</summary>
    public static string? BrowserIdOfProgId(string? progId) => progId switch
    {
        null => null,
        _ when progId.StartsWith("ChromeHTML", StringComparison.OrdinalIgnoreCase) => "chrome",
        _ when progId.StartsWith("ChromeBHTML", StringComparison.OrdinalIgnoreCase) => "chrome-beta",
        _ when progId.StartsWith("ChromeDHTML", StringComparison.OrdinalIgnoreCase) => "chrome-dev",
        _ when progId.StartsWith("ChromeSSHTM", StringComparison.OrdinalIgnoreCase) => "chrome-canary",
        _ when progId.StartsWith("ChromiumHTM", StringComparison.OrdinalIgnoreCase) => "chromium",
        _ when progId.StartsWith("MSEdge", StringComparison.OrdinalIgnoreCase) => "edge",
        _ when progId.StartsWith("BraveHTML", StringComparison.OrdinalIgnoreCase) => "brave",
        _ => null,
    };
}

/// <summary>
/// The browser connection as the transcript card and Settings show it (port of
/// LocalBrowserConnection in LocalBrowser.swift). It is read only while one of them is on screen
/// (<see cref="WatchAsync"/>). Lives on the store's dispatcher.
/// </summary>
public sealed class LocalBrowserConnection : INotifyPropertyChanged
{
    private readonly LocalClient _client;
    private readonly IUiDispatcher _ui;
    /// <summary>Connections there were at the last Connect, while another is still expected.</summary>
    private int? _awaitingMoreThan;

    internal LocalBrowserConnection(LocalClient client, IUiDispatcher ui)
    {
        _client = client;
        _ui = ui;
    }

    public LocalBrowserActions Actions { get; set; } = LocalBrowserActions.None;

    public LocalBrowserStatus? Status { get; private set; }

    /// <summary>False once the daemon answered <c>method_not_found</c> (an older one): nothing is shown, no errors.</summary>
    public bool IsSupported { get; private set; } = true;

    /// <summary>The extension has to be loaded by hand; set after a Connect without a store listing.</summary>
    public bool ShowsManualSteps { get; private set; }

    public bool IsConnecting { get; private set; }
    public string? Error { get; private set; }

    /// <summary>Counts Connect presses, so a view that stopped watching starts again.</summary>
    public int Attempt { get; private set; }

    public IReadOnlyList<string> Connected => Status?.Connected ?? ValueList<string>.Empty;

    public event PropertyChangedEventHandler? PropertyChanged;

    public async Task RefreshAsync()
    {
        try
        {
            var status = await OnUi(_client.CallAsync<LocalEmpty, LocalBrowserStatus>(LocalMethod.ChromeStatus, LocalEmpty.Instance));
            var changed = Apply(status) || !IsSupported;
            IsSupported = true;
            if (changed) Raise();
        }
        catch (Exception e)
        {
            // A background read: only an older daemon matters.
            if (e.IsMethodNotFound() && IsSupported) { IsSupported = false; Raise(); }
        }
    }

    /// <summary>Reads the status until a browser is connected (and the one asked for, if any), or the view that shows it goes.</summary>
    public async Task WatchAsync(CancellationToken cancellationToken, TimeSpan? every = null)
    {
        while (!cancellationToken.IsCancellationRequested)
        {
            await RefreshAsync();
            if (!IsSupported || (Connected.Count > 0 && _awaitingMoreThan is null)) return;
            try { await Task.Delay(every ?? TimeSpan.FromSeconds(2), cancellationToken).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
            finally { await _ui.SwitchTo(); }
        }
    }

    /// <summary>
    /// Registers a browser with the daemon, then opens the store page or shows the extension's
    /// folder. Null picks the default browser, else the first installed one not connected.
    /// </summary>
    public async Task ConnectAsync(string? browserId = null)
    {
        if (IsConnecting) return;
        IsConnecting = true;
        Raise();
        var target = browserId ?? Preferred();
        try
        {
            var before = Connected.Count;
            var reply = await OnUi(_client.CallAsync<LocalBrowserConnectParams, LocalBrowserStatus>(LocalMethod.ChromeConnect, new(target)));
            Error = null;
            _awaitingMoreThan = before;
            Apply(reply);
            if (reply.StoreUrl is { Length: > 0 } url) Actions.OpenStore(url, target);
            else if (reply.ExtensionPath is { Length: > 0 } path)
            {
                ShowsManualSteps = true;
                Actions.ShowFolder(path);
            }
            Attempt++;
        }
        catch (Exception e)
        {
            if (e.IsMethodNotFound()) IsSupported = false;
            else Error = LocalAgentStore.Message(e);
        }
        finally
        {
            IsConnecting = false;
            Raise();
        }
    }

    public void ShowExtensionFolder()
    {
        if (Status?.ExtensionPath is { Length: > 0 } path) Actions.ShowFolder(path);
    }

    private bool Apply(LocalBrowserStatus status)
    {
        var changed = Status != status;
        Status = status;
        if (_awaitingMoreThan is { } before && status.Connected.Count > before)
        {
            _awaitingMoreThan = null;
            ShowsManualSteps = false;
            changed = true;
        }
        return changed;
    }

    private string? Preferred()
    {
        if (Status is not { } status) return null;
        var candidates = status.Browsers.Where(b => b.Installed && !status.IsConnected(b)).ToList();
        var usual = Actions.DefaultBrowserId();
        return (candidates.FirstOrDefault(b => b.Id == usual) ?? candidates.FirstOrDefault())?.Id;
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));

    private async Task<T> OnUi<T>(Task<T> task)
    {
        try { return await task.ConfigureAwait(false); }
        finally { await _ui.SwitchTo(); }
    }
}

public sealed partial class LocalAgentStore
{
    private LocalBrowserConnection? _browser;

    /// <summary>Browsers connected through the D1V extension; read by the connect card and Settings.</summary>
    public LocalBrowserConnection Browser => _browser ??= new LocalBrowserConnection(_client, _ui);
}
