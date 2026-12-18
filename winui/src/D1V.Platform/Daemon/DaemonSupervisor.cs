using System.IO.Pipes;
using D1V.Core.Transport;
using D1V.Platform.Native;

namespace D1V.Platform.Daemon;

/// <summary>Opens a duplex <see cref="Stream"/> to the daemon; D1V.Core's client runs over it.</summary>
public interface IDaemonStreamFactory
{
    Task<Stream> ConnectAsync(CancellationToken cancellationToken = default);
}

/// <summary>Checks whether something listens on an endpoint.</summary>
public interface IDaemonProbe
{
    Task<bool> IsListeningAsync(DaemonEndpoint endpoint, CancellationToken cancellationToken = default);
}

/// <summary>Connects to the pipe and lets go: the daemon serves a new instance per client.</summary>
public sealed class NamedPipeProbe : IDaemonProbe
{
    public async Task<bool> IsListeningAsync(DaemonEndpoint endpoint, CancellationToken cancellationToken = default)
    {
        try
        {
            await using var pipe = NamedPipeStreams.Create(endpoint);
            await pipe.ConnectAsync(250, cancellationToken);
            return true;
        }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException) { return false; }
    }
}

public static class NamedPipeStreams
{
    /// <summary>
    /// A client for the daemon's pipe. CurrentUserOnly: the connection fails unless the pipe's server
    /// runs as this user, so another account cannot pose as the daemon.
    /// </summary>
    public static NamedPipeClientStream Create(DaemonEndpoint endpoint) =>
        new(endpoint.ServerName, endpoint.PipeName, PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
}

/// <summary>The daemon as the app sees it: start it when needed, connect, watch, restart.</summary>
public interface IDaemonService : IDaemonStreamFactory
{
    DaemonState State { get; }
    event Action<DaemonState>? StateChanged;

    /// <summary>Returns once the daemon answers, starting it first if needed (the Mac's ensureRunning).</summary>
    Task<DaemonEndpoint> EnsureRunningAsync(CancellationToken cancellationToken = default);

    /// <summary>A transport for D1V.Core's client over <see cref="IDaemonStreamFactory.ConnectAsync"/>.</summary>
    Task<ILocalTransport> ConnectTransportAsync(CancellationToken cancellationToken = default);

    /// <summary>The client lost its connection: watch for the daemon and bring it back with backoff.</summary>
    void ReportDisconnected();

    /// <summary>Asks the daemon to stop (its stop event), for "Restart daemon" in Settings.</summary>
    Task StopAsync(CancellationToken cancellationToken = default);
}

public sealed class DaemonSupervisor : IDaemonService, IDisposable
{
    private readonly DaemonOptions _options;
    private readonly IDaemonLocator _locator;
    private readonly IDaemonEndpointResolver _resolver;
    private readonly IDaemonProcessLauncher _launcher;
    private readonly IDaemonProbe _probe;
    private readonly Func<TimeSpan, CancellationToken, Task> _delay;
    private readonly SemaphoreSlim _startLock = new(1, 1);
    private readonly CancellationTokenSource _lifetime = new();
    private Task? _watcher;
    private DaemonState _state = DaemonState.Unknown;

    public DaemonSupervisor(DaemonOptions options, IDaemonLocator locator, IDaemonEndpointResolver resolver, IDaemonProcessLauncher launcher,
        IDaemonProbe probe, Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _options = options;
        _locator = locator;
        _resolver = resolver;
        _launcher = launcher;
        _probe = probe;
        _delay = delay ?? Task.Delay;
    }

    /// <summary>The real thing: bundled/installed d1vd, named pipes, detached process.</summary>
    public static DaemonSupervisor CreateDefault(DaemonOptions options)
    {
        var locator = new DaemonLocator();
        return new DaemonSupervisor(options, locator, new DaemonEndpointResolver(options, locator), new Win32DaemonProcessLauncher(), new NamedPipeProbe());
    }

    public DaemonState State => _state;
    public event Action<DaemonState>? StateChanged;

    private void SetState(DaemonState state)
    {
        _state = state;
        StateChanged?.Invoke(state);
    }

    public async Task<DaemonEndpoint> EnsureRunningAsync(CancellationToken cancellationToken = default)
    {
        var endpoint = await _resolver.ResolveAsync(cancellationToken) ?? throw new DaemonLaunchException(DaemonLaunchError.NotInstalled, "No daemon endpoint");
        if (await _probe.IsListeningAsync(endpoint, cancellationToken))
        {
            if (_state.Status != DaemonStatus.Running) SetState(new DaemonState(DaemonStatus.Running, endpoint));
            return endpoint;
        }
        // Two callers can overlap (badge and workbench): the later waits for the daemon the earlier starts.
        await _startLock.WaitAsync(cancellationToken);
        try
        {
            if (await _probe.IsListeningAsync(endpoint, cancellationToken))
            {
                SetState(new DaemonState(DaemonStatus.Running, endpoint));
                return endpoint;
            }
            var command = _locator.Locate();
            if (command is null)
            {
                SetState(new DaemonState(DaemonStatus.NotInstalled, endpoint, "d1vd.exe was not found"));
                throw new DaemonLaunchException(DaemonLaunchError.NotInstalled, "Neither a bundled d1vd.exe nor the d1v CLI was found.");
            }
            SetState(new DaemonState(DaemonStatus.Starting, endpoint));
            var environment = new Dictionary<string, string> { [DefaultDaemonEndpointResolver.RootVariable] = _options.DataRoot };
            using var process = _launcher.Start(command, environment, _options.DataRoot, _options.LogPath);
            await WaitForEndpointAsync(endpoint, process, command, cancellationToken);
            SetState(new DaemonState(DaemonStatus.Running, endpoint));
            return endpoint;
        }
        catch (DaemonLaunchException e)
        {
            if (_state.Status != DaemonStatus.NotInstalled) SetState(new DaemonState(DaemonStatus.Failed, endpoint, e.Message));
            throw;
        }
        finally
        {
            _startLock.Release();
        }
    }

    /// <summary>Polls every 20 ms for the first second, then every 100 ms; gives up at once when the process exits.</summary>
    private async Task WaitForEndpointAsync(DaemonEndpoint endpoint, IDaemonProcess process, DaemonCommand command, CancellationToken cancellationToken)
    {
        var started = DateTime.UtcNow;
        while (DateTime.UtcNow - started < _options.StartTimeout)
        {
            var elapsed = DateTime.UtcNow - started;
            await _delay(elapsed < TimeSpan.FromSeconds(1) ? TimeSpan.FromMilliseconds(20) : TimeSpan.FromMilliseconds(100), cancellationToken);
            if (await _probe.IsListeningAsync(endpoint, cancellationToken)) return;
            if (process.HasExited)
            {
                // A daemon that found another one already serving the pipe exits too.
                if (await _probe.IsListeningAsync(endpoint, cancellationToken)) return;
                throw new DaemonLaunchException(DaemonLaunchError.ExitedEarly,
                    $"{Path.GetFileName(command.Executable)} exited with code {process.ExitCode} before it answered. See {_options.LogPath}.");
            }
        }
        throw new DaemonLaunchException(DaemonLaunchError.Timeout, $"The daemon did not answer within {_options.StartTimeout.TotalSeconds:0} s.");
    }

    public async Task<Stream> ConnectAsync(CancellationToken cancellationToken = default)
    {
        var endpoint = await EnsureRunningAsync(cancellationToken);
        var pipe = NamedPipeStreams.Create(endpoint);
        try
        {
            await pipe.ConnectAsync(5000, cancellationToken);
            return pipe;
        }
        catch
        {
            await pipe.DisposeAsync();
            throw;
        }
    }

    public async Task<ILocalTransport> ConnectTransportAsync(CancellationToken cancellationToken = default) =>
        new StreamTransport(await ConnectAsync(cancellationToken));

    public void ReportDisconnected()
    {
        if (_lifetime.IsCancellationRequested) return;
        lock (_lifetime)
        {
            if (_watcher is { IsCompleted: false }) return;
            _watcher = Task.Run(() => RecoverAsync(_lifetime.Token));
        }
    }

    /// <summary>Brings the daemon back with growing pauses; keeps checking it afterwards.</summary>
    private async Task RecoverAsync(CancellationToken cancellationToken)
    {
        var attempt = 0;
        while (!cancellationToken.IsCancellationRequested)
        {
            try
            {
                await EnsureRunningAsync(cancellationToken);
                attempt = 0;
                await _delay(_options.HealthInterval, cancellationToken);
            }
            catch (OperationCanceledException) { return; }
            catch (DaemonLaunchException e) when (e.Error == DaemonLaunchError.NotInstalled) { return; }
            catch (Exception e)
            {
                SetState(new DaemonState(DaemonStatus.Reconnecting, _state.Endpoint, e.Message, attempt + 1));
                try { await _delay(Backoff.Delay(_options.RestartBackoff, attempt++), cancellationToken); }
                catch (OperationCanceledException) { return; }
            }
        }
    }

    public async Task StopAsync(CancellationToken cancellationToken = default)
    {
        var endpoint = await _resolver.ResolveAsync(cancellationToken);
        var stopEvent = $@"Local\d1vd-stop-{DefaultDaemonEndpointResolver.EndpointKey(_options.DataRoot)}";
        var handle = Win32.OpenEventW(Win32.EVENT_MODIFY_STATE, false, stopEvent);
        if (handle == IntPtr.Zero) return;
        try { Win32.SetEvent(handle); } finally { Win32.CloseHandle(handle); }
        for (var i = 0; i < 50 && endpoint is not null && await _probe.IsListeningAsync(endpoint, cancellationToken); i++)
            await _delay(TimeSpan.FromMilliseconds(100), cancellationToken);
        SetState(new DaemonState(DaemonStatus.Stopped, endpoint));
    }

    public void Dispose()
    {
        _lifetime.Cancel();
        _startLock.Dispose();
    }
}
