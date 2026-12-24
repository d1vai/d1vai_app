using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace D1V.E2E;

/// <summary>
/// Makes the run fail closed: the app (and the d1vd it starts, which inherits the environment) gets this
/// loopback listener as its HTTP(S) proxy, so a request to anything but this PC is recorded and refused
/// here and never leaves the machine.
/// </summary>
public sealed class EgressGuard : IDisposable
{
    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly CancellationTokenSource _stop = new();

    public ConcurrentQueue<string> Blocked { get; } = new();

    public EgressGuard()
    {
        _listener.Start();
        _ = Task.Run(AcceptLoopAsync);
    }

    public void Apply(ProcessStartInfo start)
    {
        var proxy = $"http://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}";
        foreach (var name in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY" }) start.Environment[name] = proxy;
        start.Environment["NO_PROXY"] = "127.0.0.1,localhost,::1";
    }

    private async Task AcceptLoopAsync()
    {
        while (!_stop.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _listener.AcceptTcpClientAsync(_stop.Token); }
            catch (Exception) { return; }
            _ = Task.Run(() => RefuseAsync(client));
        }
    }

    private async Task RefuseAsync(TcpClient client)
    {
        using var _ = client;
        try
        {
            var stream = client.GetStream();
            var chunk = new byte[4096];
            var n = await stream.ReadAsync(chunk);
            if (n == 0) return;
            // "CONNECT host:443 HTTP/1.1" or "GET http://host/path HTTP/1.1": the request line only, no headers.
            var line = Encoding.ASCII.GetString(chunk, 0, n).Split("\r\n")[0];
            Blocked.Enqueue(line);
            Console.WriteLine($"egress refused: {line}");
            await stream.WriteAsync("HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"u8.ToArray());
        }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException) { }
    }

    public void Dispose()
    {
        _stop.Cancel();
        _listener.Stop();
    }
}
