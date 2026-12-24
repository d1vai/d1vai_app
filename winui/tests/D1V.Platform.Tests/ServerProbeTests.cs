using System.Net;
using System.Net.Sockets;
using System.Text;
using D1V.Platform.SystemServices;

namespace D1V.Platform.Tests;

/// <summary>
/// The server probe (the Mac's APIClient.probe) against a fake server on localhost, and the connectivity
/// monitor using it: the pauses between probes match the Mac's, and a returning path is probed at once.
/// </summary>
public sealed class ServerProbeTests
{
    private static readonly TimeSpan Wait = TimeSpan.FromSeconds(10);

    /// <summary>A minimal HTTP server on 127.0.0.1. It records each request's head and answers with a status, or never answers.</summary>
    private sealed class FakeServer : IAsyncDisposable
    {
        private readonly TcpListener _listener;
        private readonly CancellationTokenSource _stop = new();
        private readonly Task _loop;

        private FakeServer(TcpListener listener, int status, bool hang, int port)
        {
            _listener = listener;
            Port = port;
            _loop = Task.Run(() => RunAsync(status, hang));
        }

        public int Port { get; }
        public List<string> Requests { get; } = [];

        public static FakeServer Start(int status = 200, bool hang = false, int port = 0)
        {
            var listener = new TcpListener(IPAddress.Loopback, port);
            listener.Start();
            return new FakeServer(listener, status, hang, ((IPEndPoint)listener.LocalEndpoint).Port);
        }

        public Uri Url => new($"http://127.0.0.1:{Port}/");

        private async Task RunAsync(int status, bool hang)
        {
            while (!_stop.IsCancellationRequested)
            {
                TcpClient client;
                try { client = await _listener.AcceptTcpClientAsync(_stop.Token); }
                catch (Exception) { return; }
                _ = Task.Run(async () =>
                {
                    using (client)
                    {
                        var stream = client.GetStream();
                        var head = new StringBuilder();
                        var buffer = new byte[1];
                        while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
                        {
                            if (await stream.ReadAsync(buffer.AsMemory(0, 1)) == 0) break;
                            head.Append((char)buffer[0]);
                        }
                        lock (Requests) Requests.Add(head.ToString());
                        if (hang)
                        {
                            await Task.Delay(Timeout.Infinite, _stop.Token).ContinueWith(_ => { });
                            return;
                        }
                        var reply = Encoding.ASCII.GetBytes($"HTTP/1.1 {status} X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                        await stream.WriteAsync(reply);
                    }
                });
            }
        }

        public async ValueTask DisposeAsync()
        {
            _stop.Cancel();
            _listener.Stop();
            try { await _loop; } catch (Exception) { }
        }
    }

    /// <summary>A free localhost port: nothing listens on it once this returns.</summary>
    private static int FreePort()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }

    /// <summary>A path source the test drives: Raise(...) is the system reporting a change.</summary>
    private sealed class ManualPath : INetworkPathSource
    {
        private Action<bool>? _onChange;
        public void Start(Action<bool> onChange) => _onChange = onChange;
        public void Stop() => _onChange = null;
        public void Raise(bool available) => _onChange?.Invoke(available);
    }

    [Theory]
    [InlineData(200)]
    [InlineData(503)]
    public async Task AnyHttpAnswerCountsAsReachable(int status)
    {
        await using var server = FakeServer.Start(status);
        var probe = ServerProbe.For(server.Url);
        Assert.True(await probe(CancellationToken.None));
    }

    [Fact]
    public async Task NothingListeningIsUnreachable()
    {
        var probe = ServerProbe.For(new Uri($"http://127.0.0.1:{FreePort()}/"));
        Assert.False(await probe(CancellationToken.None));
    }

    [Fact]
    public async Task AServerThatNeverAnswersTimesOut()
    {
        await using var server = FakeServer.Start(hang: true);
        var probe = ServerProbe.For(server.Url, timeout: TimeSpan.FromMilliseconds(300));
        var started = DateTime.UtcNow;
        Assert.False(await probe(CancellationToken.None));
        Assert.True(DateTime.UtcNow - started < TimeSpan.FromSeconds(5));
    }

    [Fact]
    public async Task TheProbeSendsNoTokenOrCookie()
    {
        await using var server = FakeServer.Start();
        await ServerProbe.For(server.Url)(CancellationToken.None);
        var request = Assert.Single(server.Requests);
        Assert.StartsWith("GET / HTTP/1.1", request);
        Assert.Contains("User-Agent: d1vai_app", request);
        Assert.DoesNotContain("Authorization", request, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Cookie", request, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task UnreachableServerIsFoundAndThenNoticedWhenItAnswers()
    {
        var port = FreePort();
        var delays = new List<TimeSpan>();
        var probes = 0;
        var monitor = new ConnectivityMonitor(new FixedNetworkPath(true), (delay, _) =>
        {
            lock (delays) delays.Add(delay);
            return Task.CompletedTask;
        });
        FakeServer? server = null;
        monitor.Probe = async ct =>
        {
            // The server comes up before the third probe.
            if (++probes == 3) server = FakeServer.Start(port: port);
            return await ServerProbe.For(new Uri($"http://127.0.0.1:{port}/"))(ct);
        };
        monitor.Start();
        monitor.ReportNetworkError();
        Assert.False(monitor.IsOnline);

        var deadline = DateTime.UtcNow + Wait;
        while (!monitor.IsOnline && DateTime.UtcNow < deadline) await Task.Delay(20);
        try
        {
            Assert.True(monitor.IsOnline);
            Assert.Equal(3, probes);
            // The Mac's pauses: 3, 10, 30 seconds before the probes that followed.
            List<TimeSpan> pauses;
            lock (delays) pauses = delays.Take(3).ToList();
            Assert.Equal([TimeSpan.FromSeconds(3), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(30)], pauses);
        }
        finally
        {
            if (server is not null) await server.DisposeAsync();
        }
    }

    [Fact]
    public async Task AReturningPathIsProbedAtOnce()
    {
        var path = new ManualPath();
        var probes = 0;
        // The regular pause never ends on its own, so only the immediate probe can answer.
        var monitor = new ConnectivityMonitor(path, (_, ct) => Task.Delay(Timeout.Infinite, ct));
        monitor.Probe = _ => { Interlocked.Increment(ref probes); return Task.FromResult(true); };
        monitor.Start();
        path.Raise(true);
        monitor.ReportNetworkError();
        Assert.False(monitor.IsOnline);

        // The path drops and returns: the server is asked straight away, with no pause, and its answer decides.
        path.Raise(false);
        path.Raise(true);
        // The path's return makes the server "unknown" (online) at once, so wait for the probe's own answer.
        var deadline = DateTime.UtcNow + Wait;
        while (monitor.ServerReachable != true && DateTime.UtcNow < deadline) await Task.Delay(20);
        Assert.True(monitor.IsOnline);
        Assert.Equal(1, Volatile.Read(ref probes));
        monitor.Dispose();
    }

    [Fact]
    public void AReturningPathWithAReachableServerNeedsNoProbe()
    {
        var path = new ManualPath();
        var probes = 0;
        var monitor = new ConnectivityMonitor(path, (_, _) => Task.CompletedTask);
        monitor.Probe = _ => { Interlocked.Increment(ref probes); return Task.FromResult(true); };
        monitor.Start();
        path.Raise(true);
        path.Raise(false);
        path.Raise(true);
        Assert.True(monitor.IsOnline);
        Assert.Equal(0, probes);
        monitor.Dispose();
    }
}
