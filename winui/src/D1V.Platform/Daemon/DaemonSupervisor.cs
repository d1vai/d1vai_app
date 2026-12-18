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
    /// A client for the daemon's pipe (D1V.Core's <see cref="NamedPipeTransport.CreateClient"/>):
    /// local pipes only, CurrentUserOnly (the connection fails unless the pipe's server runs as this
    /// user), and Identification, so the server can never impersonate the app's user.
    /// </summary>
    public static NamedPipeClientStream Create(DaemonEndpoint endpoint) => NamedPipeTransport.CreateClient(endpoint);
}

/// <summary>
/// After connecting, before anything is sent: the process serving the pipe must be the
/// <c>d1vd.exe</c> the app located (same full path) and run as this Windows user. A process that
/// grabbed the pipe name first (anything the user, or an agent's command, started) is refused.
/// </summary>
public static class DaemonServerVerifier
{
    /// <summary>The pure decision: null when the server is acceptable, else why not.</summary>
    public static string? Evaluate(string? serverImage, bool sameUser, string? expectedImage)
    {
        if (expectedImage is null) return "no bundled d1vd.exe to compare with";
        if (serverImage is null) return "the pipe's server process could not be identified";
        if (!sameUser) return "the pipe's server runs as another user";
        static string Normal(string path) => path.Replace('/', '\\').TrimEnd('\\');
        if (!string.Equals(Normal(serverImage), Normal(expectedImage), StringComparison.OrdinalIgnoreCase))
            return $"the pipe is served by {Path.GetFileName(serverImage)}, not the app's d1vd.exe";
        return null;
    }

    /// <summary>Checks the server of a connected pipe against what <paramref name="locator"/> finds.</summary>
    public static string? Check(NamedPipeClientStream pipe, IDaemonLocator locator)
    {
        if (!OperatingSystem.IsWindows()) return null;
        var expected = locator.Locate() is { } command ? FullPath(command.Executable) : null;
        var (image, sameUser) = ServerProcess(pipe);
        return Evaluate(image, sameUser, expected);
    }

    private static string FullPath(string path)
    {
        try { return Path.GetFullPath(path); } catch (Exception) { return path; }
    }

    private static (string? Image, bool SameUser) ServerProcess(NamedPipeClientStream pipe)
    {
        if (!GetNamedPipeServerProcessId(pipe.SafePipeHandle, out var pid)) return (null, false);
        var process = OpenProcess(ProcessQueryLimitedInformation, false, pid);
        if (process == IntPtr.Zero) return (null, false);
        try
        {
            var buffer = new System.Text.StringBuilder(32_768);
            var size = buffer.Capacity;
            var image = QueryFullProcessImageNameW(process, 0, buffer, ref size) ? buffer.ToString(0, size) : null;
            var sameUser = false;
            if (OpenProcessToken(process, TokenQuery, out var token))
            {
                try
                {
                    using var server = new System.Security.Principal.WindowsIdentity(token);
                    using var me = System.Security.Principal.WindowsIdentity.GetCurrent();
                    sameUser = server.User is { } user && me.User is { } mine && user.Equals(mine);
                }
                catch (Exception) { sameUser = false; }
                finally { Win32.CloseHandle(token); }
            }
            return (image, sameUser);
        }
        finally
        {
            Win32.CloseHandle(process);
        }
    }

    private const uint ProcessQueryLimitedInformation = 0x1000;
    private const uint TokenQuery = 0x0008;

    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetNamedPipeServerProcessId(Microsoft.Win32.SafeHandles.SafePipeHandle pipe, out uint processId);

    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
    private static extern bool QueryFullProcessImageNameW(IntPtr process, uint flags, System.Text.StringBuilder name, ref int size);

    [System.Runtime.InteropServices.DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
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
        IDaemonProbe probe, Func<TimeSpan, CancellationToken, Task>? delay = null, Func<bool>? isElevated = null)
    {
        // Tests and fakes run unelevated unless they say otherwise; the real supervisor checks the token.
        _isElevated = isElevated ?? (() => false);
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
        // Every daemon connection of this process (the supervisor's and D1V.Core's store) checks who serves the pipe.
        NamedPipeTransport.ServerVerifier ??= (pipe, _) => DaemonServerVerifier.Check(pipe, locator);
        if (options.AllowElevated) NamedPipeTransport.RequireCurrentUserOwner = false;
        return new DaemonSupervisor(options, locator, new DaemonEndpointResolver(options, locator), new Win32DaemonProcessLauncher(), new NamedPipeProbe(), isElevated: IsProcessElevated)
        {
            VerifyServer = pipe => DaemonServerVerifier.Check(pipe, locator),
        };
    }

    /// <summary>Checks the server of a connected pipe before the stream is handed out (null: no check, tests).</summary>
    public Func<NamedPipeClientStream, string?>? VerifyServer { get; init; }

    public DaemonState State => _state;
    public event Action<DaemonState>? StateChanged;

    private void SetState(DaemonState state)
    {
        _state = state;
        StateChanged?.Invoke(state);
    }

    private readonly Func<bool> _isElevated;

    /// <summary>True when this process runs with an elevated (administrator) token.</summary>
    public static bool IsProcessElevated()
    {
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            using var identity = System.Security.Principal.WindowsIdentity.GetCurrent();
            return new System.Security.Principal.WindowsPrincipal(identity).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
        }
        catch (Exception) { return false; }
    }

    /// <summary>
    /// The last lines the daemon wrote to its log (its stdout and stderr go there): why it exited, for
    /// the error the user sees. Read with sharing, since the daemon may still hold the file.
    /// </summary>
    public static string? LogTail(string? path, int maxChars = 400)
    {
        if (string.IsNullOrEmpty(path)) return null;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var length = (int)Math.Min(stream.Length, 4096);
            stream.Seek(-length, SeekOrigin.End);
            var buffer = new byte[length];
            stream.ReadExactly(buffer);
            var lines = System.Text.Encoding.UTF8.GetString(buffer).Replace("\r", "").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            var tail = string.Join(" ", lines.TakeLast(3));
            // Control characters out: the text is shown in the UI.
            tail = new string(tail.Where(c => !char.IsControl(c)).ToArray());
            return tail.Length == 0 ? null : tail.Length > maxChars ? "…" + tail[^maxChars..] : tail;
        }
        catch (Exception) { return null; }
    }

    public async Task<DaemonEndpoint> EnsureRunningAsync(CancellationToken cancellationToken = default)
    {
        // An elevated D1V cannot use the daemon (it refuses to run elevated and refuses elevated
        // clients): say so instead of a connection error.
        if (!_options.AllowElevated && _isElevated())
        {
            SetState(new DaemonState(DaemonStatus.Failed, null, "elevated"));
            throw new DaemonLaunchException(DaemonLaunchError.Elevated, "D1V is running as administrator.");
        }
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
            // The daemon reads --allow-elevated anywhere on its command line (the standalone d1vd only).
            var launch = _options.AllowElevated && !command.IsCli ? command with { Arguments = ["--allow-elevated"] } : command;
            using var process = _launcher.Start(launch, environment, _options.DataRoot, _options.LogPath);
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
                var reason = LogTail(_options.LogPath);
                throw new DaemonLaunchException(DaemonLaunchError.ExitedEarly,
                    $"{Path.GetFileName(command.Executable)} exited with code {process.ExitCode} before it answered" +
                    (reason is null ? $". See {_options.LogPath}." : $": {reason}"));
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
            if (VerifyServer?.Invoke(pipe) is { } problem)
                throw new DaemonLaunchException(DaemonLaunchError.SpawnFailed, $"Refusing the daemon pipe {endpoint}: {problem}");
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
