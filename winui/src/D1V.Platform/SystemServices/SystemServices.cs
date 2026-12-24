using System.Runtime.InteropServices;
using D1V.Platform.Native;
using Windows.Networking.Connectivity;

namespace D1V.Platform.SystemServices;

// MARK: - Power

/// <summary>Keeps the PC awake while turns run (opt-in). Reference counted: one hold per running turn.</summary>
public interface IPowerService
{
    /// <summary>Returns a hold; disposing it releases it. The PC may sleep once no hold is left.</summary>
    IDisposable KeepAwake(string reason);
    int ActiveHolds { get; }
}

/// <summary>PowerCreateRequest/PowerSetRequest(SystemRequired): the display may still turn off.</summary>
public sealed class PowerRequestService : IPowerService, IDisposable
{
    private readonly object _lock = new();
    private IntPtr _request;
    private int _holds;

    public int ActiveHolds { get { lock (_lock) return _holds; } }

    public IDisposable KeepAwake(string reason)
    {
        lock (_lock)
        {
            if (_holds++ == 0)
            {
                var text = Marshal.StringToHGlobalUni(reason);
                try
                {
                    var context = new Win32.REASON_CONTEXT { Version = Win32.POWER_REQUEST_CONTEXT_VERSION, Flags = Win32.POWER_REQUEST_CONTEXT_SIMPLE_STRING, SimpleReasonString = text };
                    _request = Win32.PowerCreateRequest(ref context);
                    if (_request != IntPtr.Zero && _request != Win32.INVALID_HANDLE_VALUE)
                        Win32.PowerSetRequest(_request, Win32.POWER_REQUEST_TYPE.PowerRequestSystemRequired);
                }
                finally { Marshal.FreeHGlobal(text); }
            }
        }
        return new Hold(this);
    }

    private void Release()
    {
        lock (_lock)
        {
            if (_holds == 0 || --_holds > 0) return;
            if (_request != IntPtr.Zero && _request != Win32.INVALID_HANDLE_VALUE)
            {
                Win32.PowerClearRequest(_request, Win32.POWER_REQUEST_TYPE.PowerRequestSystemRequired);
                Win32.CloseHandle(_request);
            }
            _request = IntPtr.Zero;
        }
    }

    public void Dispose()
    {
        lock (_lock) { if (_holds > 0) { _holds = 1; } }
        Release();
    }

    private sealed class Hold(PowerRequestService owner) : IDisposable
    {
        private int _released;
        public void Dispose() { if (Interlocked.Exchange(ref _released, 1) == 0) owner.Release(); }
    }
}

// MARK: - Connectivity

/// <summary>Whether the device has a usable network path (the Mac's NetworkPathSource).</summary>
public interface INetworkPathSource
{
    void Start(Action<bool> onChange);
    void Stop();
}

/// <summary>NetworkInformation: internet access on the current connection profile.</summary>
public sealed class SystemNetworkPath : INetworkPathSource
{
    private Action<bool>? _onChange;

    public void Start(Action<bool> onChange)
    {
        _onChange = onChange;
        NetworkInformation.NetworkStatusChanged += OnChanged;
        onChange(IsAvailable());
    }

    public void Stop()
    {
        NetworkInformation.NetworkStatusChanged -= OnChanged;
        _onChange = null;
    }

    private void OnChanged(object sender) => _onChange?.Invoke(IsAvailable());

    public static bool IsAvailable()
    {
        try
        {
            var level = NetworkInformation.GetInternetConnectionProfile()?.GetNetworkConnectivityLevel();
            // Constrained internet (captive portal) still counts as a path; the server probe decides.
            return level is NetworkConnectivityLevel.InternetAccess or NetworkConnectivityLevel.ConstrainedInternetAccess;
        }
        catch (Exception) { return true; }
    }
}

public sealed class FixedNetworkPath(bool available) : INetworkPathSource
{
    public void Start(Action<bool> onChange) => onChange(available);
    public void Stop() { }
}

/// <summary>
/// "Can this app reach D1V right now" — a port of the Mac's ConnectivityMonitor. Two inputs: the
/// network path, and what requests to the D1V server last said. A network error flips it offline even
/// while the path looks fine; any later answer flips it back. While the server is unreachable on a
/// usable path, <see cref="Probe"/> is retried with growing pauses.
/// </summary>
public sealed class ConnectivityMonitor : IDisposable
{
    private readonly INetworkPathSource _source;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay;
    private CancellationTokenSource? _probing;
    private bool _started;
    private bool _lastOnline = true;

    public ConnectivityMonitor(INetworkPathSource source, Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _source = source;
        _delay = delay ?? Task.Delay;
    }

    public bool PathAvailable { get; private set; } = true;
    /// <summary>True when the server last answered, false after a network error, null before any request.</summary>
    public bool? ServerReachable { get; private set; }
    public bool IsOnline => PathAvailable && ServerReachable != false;

    public Func<CancellationToken, Task<bool>>? Probe { get; set; }
    public IReadOnlyList<TimeSpan> ProbeDelays { get; set; } = [TimeSpan.FromSeconds(3), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(30), TimeSpan.FromSeconds(60)];

    /// <summary>Raised when <see cref="IsOnline"/> changes (on whatever thread noticed).</summary>
    public event Action<bool>? Changed;

    public void Start()
    {
        if (_started) return;
        _started = true;
        _source.Start(available =>
        {
            var cameBack = available && !PathAvailable;
            // The Mac asks the server at once when a path comes back while the server was unreachable.
            var askNow = cameBack && ServerReachable == false;
            PathAvailable = available;
            // A path that came back gets a fresh chance: the next request decides.
            if (cameBack) ServerReachable = null;
            Update();
            if (askNow) ProbeNow();
        });
    }

    /// <summary>One probe straight away (no pause), its answer reported like any other request's.</summary>
    private void ProbeNow()
    {
        var probe = Probe;
        if (probe is null) return;
        _ = Task.Run(async () =>
        {
            bool answered;
            try { answered = await probe(CancellationToken.None); } catch (Exception) { answered = false; }
            if (answered) ReportServerAnswered(); else ReportNetworkError();
        });
    }

    /// <summary>A request to the server got an answer (any HTTP status).</summary>
    public void ReportServerAnswered()
    {
        ServerReachable = true;
        Update();
    }

    /// <summary>A request failed with a network error (no connection, DNS, timeout).</summary>
    public void ReportNetworkError()
    {
        ServerReachable = false;
        Update();
    }

    private void Update()
    {
        var online = IsOnline;
        if (PathAvailable && ServerReachable == false) StartProbing(); else StopProbing();
        if (online == _lastOnline) return;
        _lastOnline = online;
        Changed?.Invoke(online);
    }

    private void StartProbing()
    {
        if (_probing is not null || Probe is null) return;
        var cts = new CancellationTokenSource();
        _probing = cts;
        _ = Task.Run(async () =>
        {
            var attempt = 0;
            while (!cts.IsCancellationRequested)
            {
                var pause = ProbeDelays[Math.Min(attempt++, ProbeDelays.Count - 1)];
                try { await _delay(pause, cts.Token); } catch (OperationCanceledException) { return; }
                bool answered;
                try { answered = await Probe(cts.Token); } catch (Exception) { answered = false; }
                if (cts.IsCancellationRequested) return;
                if (answered)
                {
                    _probing = null;
                    ReportServerAnswered();
                    return;
                }
            }
        });
    }

    private void StopProbing()
    {
        _probing?.Cancel();
        _probing = null;
    }

    public void Dispose()
    {
        StopProbing();
        _source.Stop();
    }
}

/// <summary>
/// The probe the Mac uses (<c>APIClient.probe</c>): a GET of the server's root with an 8 second timeout.
/// Any HTTP answer, even an error status, means the server is reachable; a network error or the timeout
/// means it is not. No token, cookie or account data is sent, only the app's name as the User-Agent.
/// </summary>
public static class ServerProbe
{
    /// <summary>The same name the account client sends (<c>AccountApiClient.ClientName</c>).</summary>
    public const string UserAgent = "d1vai_app";

    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(8);

    /// <summary>A probe of <paramref name="server"/>; the returned function is safe to call again and again.</summary>
    public static Func<CancellationToken, Task<bool>> For(Uri server, TimeSpan? timeout = null)
    {
        var client = new HttpClient { Timeout = timeout ?? DefaultTimeout };
        return async cancellationToken =>
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, server);
            request.Headers.TryAddWithoutValidation("User-Agent", UserAgent);
            try
            {
                using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
                return true;
            }
            catch (Exception) when (!cancellationToken.IsCancellationRequested)
            {
                return false;
            }
        };
    }
}

// MARK: - Updates

public sealed record UpdateInfo(string Version, Uri? ReleaseNotes, bool IsMandatory);

/// <summary>
/// The seam for app updates. MSIX installs from an .appinstaller file update themselves (Windows
/// checks the file on launch); winget users run <c>winget upgrade</c>. A future in-app flow plugs in here.
/// </summary>
public interface IUpdateService
{
    Task<UpdateInfo?> CheckAsync(CancellationToken cancellationToken = default);
    Task ApplyAsync(UpdateInfo update, CancellationToken cancellationToken = default);
}

public sealed class NoUpdateService : IUpdateService
{
    public Task<UpdateInfo?> CheckAsync(CancellationToken cancellationToken = default) => Task.FromResult<UpdateInfo?>(null);
    public Task ApplyAsync(UpdateInfo update, CancellationToken cancellationToken = default) => Task.CompletedTask;
}

/// <summary>Packaged builds installed from an .appinstaller: asks Windows whether an update is waiting.</summary>
public sealed class AppInstallerUpdateService : IUpdateService
{
    public async Task<UpdateInfo?> CheckAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            var package = Windows.ApplicationModel.Package.Current;
            var result = await package.CheckUpdateAvailabilityAsync();
            if (result.Availability is Windows.ApplicationModel.PackageUpdateAvailability.Available or Windows.ApplicationModel.PackageUpdateAvailability.Required)
                return new UpdateInfo("", null, result.Availability == Windows.ApplicationModel.PackageUpdateAvailability.Required);
        }
        catch (Exception) { }
        return null;
    }

    public async Task ApplyAsync(UpdateInfo update, CancellationToken cancellationToken = default)
    {
        var info = Windows.ApplicationModel.Package.Current.GetAppInstallerInfo();
        if (info?.Uri is null) return;
        var manager = new Windows.Management.Deployment.PackageManager();
        await manager.AddPackageByAppInstallerFileAsync(info.Uri, Windows.Management.Deployment.AddPackageByAppInstallerOptions.ForceTargetAppShutdown,
            manager.GetDefaultPackageVolume());
    }
}
