using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using D1V.Core.Account;

namespace D1V.E2E;

/// <summary>
/// D1V.Core's <see cref="DemoAccountBackend"/> (the account routes in the real shapes, fake tokens)
/// served over HTTP on 127.0.0.1, so the real app can sign in against it with
/// <c>D1V_API_BASE_URL=http://127.0.0.1:&lt;port&gt;</c>. Nothing here is a real credential.
/// Test-only control routes: <c>GET /__test/revoke</c> revokes the demo account's sessions (the app
/// then sees an expired session), <c>GET /__test/calls</c> lists the requests seen so far.
/// </summary>
public sealed class FakeAccountServer : IDisposable
{
    private readonly TcpListener _listener;
    private readonly CancellationTokenSource _stop = new();

    public DemoAccountBackend Backend { get; } = new();

    /// <summary>Stands in for the hosted (PAI) models in every project's environment; a closed port unless given.</summary>
    private readonly string _modelBaseUrl;

    public FakeAccountServer(int port = 0, string? modelBaseUrl = null)
    {
        _modelBaseUrl = modelBaseUrl ?? "http://127.0.0.1:9/v1";
        _listener = new TcpListener(IPAddress.Loopback, port);
        _listener.Start();
        _ = Task.Run(AcceptLoopAsync);
    }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;
    public string BaseUrl => $"http://127.0.0.1:{Port}";

    private async Task AcceptLoopAsync()
    {
        while (!_stop.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _listener.AcceptTcpClientAsync(_stop.Token); }
            catch (Exception) { return; }
            _ = Task.Run(() => ServeAsync(client));
        }
    }

    private async Task ServeAsync(TcpClient client)
    {
        using var _ = client;
        try
        {
            var stream = client.GetStream();
            var (head, body) = await ReadAsync(stream);
            if (head.Length == 0) return;
            var lines = head.Split("\r\n");
            var parts = lines[0].Split(' ');
            var target = parts.Length > 1 ? parts[1] : "/";
            if (target.StartsWith("/__test/", StringComparison.Ordinal))
            {
                var text = target switch
                {
                    "/__test/revoke" => Revoke(),
                    "/__test/calls" => string.Join("\n", Backend.Calls),
                    _ => "unknown",
                };
                await WriteAsync(stream, 200, "text/plain", Encoding.UTF8.GetBytes(text));
                return;
            }
            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var line in lines.Skip(1))
            {
                var colon = line.IndexOf(':');
                if (colon > 0) headers[line[..colon].Trim()] = line[(colon + 1)..].Trim();
            }
            var method = parts[0].ToUpperInvariant() switch
            {
                "POST" => AccountHttpMethod.Post,
                "PUT" => AccountHttpMethod.Put,
                "PATCH" => AccountHttpMethod.Patch,
                "DELETE" => AccountHttpMethod.Delete,
                _ => AccountHttpMethod.Get,
            };
            var request = new AccountHttpRequest(method, new Uri(BaseUrl + target), headers, body.Length == 0 ? null : body, TimeSpan.FromSeconds(30));
            AccountHttpResponse response;
            try { response = await Backend.SendAsync(request); }
            catch (AccountTransportException) { return; }
            Console.WriteLine($"{parts[0]} {target.Split('?')[0]} -> {response.Status}");
            await WriteAsync(stream, response.Status, "application/json", Localize(target.Split('?')[0], response.Body));
        }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException) { }
    }

    /// <summary>
    /// The demo backend's create answer names an unreachable PAI host and its .env export names none, which
    /// d1vd reads as the real one. Both must name the local stand-in.
    /// </summary>
    private byte[] Localize(string path, byte[] body)
    {
        var text = Encoding.UTF8.GetString(body);
        if (path.EndsWith("/env-vars/export", StringComparison.Ordinal) && JsonNode.Parse(text) is JsonObject export && export["content"] is { } content)
        {
            export["content"] = $"{content.GetValue<string>()}\nD1V_PAI_BASE_URL={_modelBaseUrl}\n";
            return Encoding.UTF8.GetBytes(export.ToJsonString());
        }
        return Encoding.UTF8.GetBytes(text.Replace("https://pai.example.invalid/v1", _modelBaseUrl, StringComparison.Ordinal));
    }

    private string Revoke()
    {
        Backend.RevokeSessions(DemoAccountBackend.DemoEmail);
        return "revoked";
    }

    private static async Task<(string Head, byte[] Body)> ReadAsync(NetworkStream stream)
    {
        var buffer = new List<byte>();
        var chunk = new byte[8192];
        while (true)
        {
            var n = await stream.ReadAsync(chunk);
            if (n == 0) return ("", []);
            buffer.AddRange(chunk.AsSpan(0, n).ToArray());
            var all = buffer.ToArray();
            var end = -1;
            for (var i = 0; i + 4 <= all.Length; i++)
                if (all[i] == '\r' && all[i + 1] == '\n' && all[i + 2] == '\r' && all[i + 3] == '\n') { end = i; break; }
            if (end < 0) continue;
            var head = Encoding.UTF8.GetString(all, 0, end);
            var length = 0;
            foreach (var line in head.Split("\r\n"))
                if (line.StartsWith("content-length:", StringComparison.OrdinalIgnoreCase)) length = int.Parse(line[15..].Trim());
            if (all.Length >= end + 4 + length) return (head, all.AsSpan(end + 4, length).ToArray());
        }
    }

    private static async Task WriteAsync(NetworkStream stream, int status, string type, byte[] body)
    {
        var head = $"HTTP/1.1 {status} {(status < 400 ? "OK" : "Error")}\r\ncontent-type: {type}\r\ncontent-length: {body.Length}\r\nconnection: close\r\n\r\n";
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head));
        await stream.WriteAsync(body);
    }

    public void Dispose()
    {
        _stop.Cancel();
        _listener.Stop();
    }
}
