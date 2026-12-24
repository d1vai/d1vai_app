using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace D1V.E2E;

/// <summary>
/// A keyless OpenAI-compatible model server on 127.0.0.1 (like Ollama or a vLLM box on the LAN), in
/// the shape of d1v-daemon's tests/local_models.rs: <c>GET /v1/models</c> and streamed
/// <c>POST /v1/chat/completions</c>. A request that carries a key is refused, so a leaked key shows.
/// What it answers depends on the last user message:
/// <list type="bullet">
/// <item>"write" asks for the <c>write</c> tool (notes.txt), "background" for <c>shell</c> with
/// <c>run_in_background</c>; after a tool result it answers "Done: …".</item>
/// <item>"slow" streams for about 20 seconds (queueing, Send now, interrupt); "restart test please" for minutes the first time (the daemon is killed mid-answer), quickly after.</item>
/// <item>"steps please N" runs N <c>ls</c> calls, then answers (histories longer than one page).</item>
/// <item>Anything else streams "Hello from the fake model. You said: …" in a few chunks.</item>
/// </list>
/// Title requests get a JSON title. Every chat request body is kept for checks.
/// </summary>
public sealed class FakeModelServer : IDisposable
{
    public const string ModelId = "fake-coder";
    /// <summary>A made-up key for checks of PAI's model list (a scratch folder's <c>.env</c> names it).</summary>
    public const string PaiKey = "fake-test-key-not-real";
    private const string TitlePromptStart = "You write the sidebar title";

    private TcpListener _listener;
    private int _restartRequests;
    private readonly CancellationTokenSource _stop = new();
    private readonly List<JsonNode> _chats = [];
    private int _keyedRequests;

    public FakeModelServer(int port = 0)
    {
        _listener = new TcpListener(IPAddress.Loopback, port);
        _listener.Start();
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _ = Task.Run(AcceptLoopAsync);
    }

    /// <summary>Stops listening: connections to the port are refused (the model server is offline).</summary>
    public void GoOffline() => _listener.Stop();

    /// <summary>Listens on the same port again.</summary>
    public void GoOnline()
    {
        // A fresh listener: a stopped one does not reliably listen again.
        _listener = new TcpListener(IPAddress.Loopback, Port);
        _listener.Start();
        Console.WriteLine($"   model server listening again on {_listener.LocalEndpoint}");
        _ = Task.Run(AcceptLoopAsync);
    }

    public int Port { get; }
    public string BaseUrl => $"http://127.0.0.1:{Port}/v1";
    public int KeyedRequests => _keyedRequests;

    public IReadOnlyList<JsonNode> Chats
    {
        get { lock (_chats) return _chats.ToList(); }
    }

    private async Task AcceptLoopAsync()
    {
        while (!_stop.IsCancellationRequested)
        {
            TcpClient client;
            var listener = _listener;
            try { client = await listener.AcceptTcpClientAsync(_stop.Token); }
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
            var (head, body) = await ReadRequestAsync(stream);
            if (head.Length == 0) return;
            var requestLine = head.Split("\r\n")[0];
            // The made-up key of the PAI stand-in (see PaiKey) is the only one accepted.
            if (head.Contains("authorization:", StringComparison.OrdinalIgnoreCase) && !head.Contains("Bearer " + PaiKey, StringComparison.Ordinal))
            {
                Interlocked.Increment(ref _keyedRequests);
                await WriteAsync(stream, "HTTP/1.1 400 Bad Request\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
            }
            else if (requestLine.StartsWith("GET /api/public/models", StringComparison.Ordinal))
            {
                // PAI's public catalog: which of the listed models are free of charge.
                const string catalog = """{"data":[{"id":"fake-coder","free":true},{"id":"fake-pro"},{"id":"fake-mini","free":true}]}""";
                await WriteAsync(stream, $"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {catalog.Length}\r\nconnection: close\r\n\r\n{catalog}");
            }
            else if (requestLine.StartsWith("GET /v1/models", StringComparison.Ordinal) && head.Contains("Bearer " + PaiKey, StringComparison.Ordinal))
            {
                const string listed = """{"object":"list","data":[{"id":"fake-coder","object":"model"},{"id":"fake-pro","object":"model"},{"id":"fake-mini","object":"model"}]}""";
                await WriteAsync(stream, $"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {listed.Length}\r\nconnection: close\r\n\r\n{listed}");
            }
            else if (requestLine.StartsWith("GET /v1/models", StringComparison.Ordinal))
            {
                var list = $$"""{"object":"list","data":[{"id":"{{ModelId}}","object":"model"}]}""";
                await WriteAsync(stream, $"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {Encoding.UTF8.GetByteCount(list)}\r\nconnection: close\r\n\r\n{list}");
            }
            else if (requestLine.StartsWith("POST /v1/chat/completions", StringComparison.Ordinal))
            {
                var request = JsonNode.Parse(body) ?? new JsonObject();
                lock (_chats) _chats.Add(request);
                Console.WriteLine(Summarize(request));
                await AnswerAsync(stream, request);
            }
            else
            {
                await WriteAsync(stream, "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
            }
        }
        catch (Exception e) when (e is IOException or SocketException or JsonException or ObjectDisposedException)
        {
            // The daemon hung up (an interrupt): nothing to do.
        }
    }

    /// <summary>One line per request: the last user message's text and every attachment part (type, media type, size).</summary>
    public static string Summarize(JsonNode request)
    {
        var messages = request["messages"]?.AsArray() ?? [];
        var last = messages.LastOrDefault(m => m?["role"]?.GetValue<string>() == "user");
        var parts = new List<string>();
        if (last?["content"] is JsonArray array)
            foreach (var part in array)
            {
                var type = part?["type"]?.ToString() ?? "?";
                if (type == "text") { parts.Add("text:" + Short(part?["text"]?.ToString() ?? "")); continue; }
                var url = part?["image_url"]?["url"]?.ToString() ?? part?["file"]?.ToJsonString() ?? "";
                var media = url.StartsWith("data:", StringComparison.Ordinal) ? url[5..Math.Max(5, url.IndexOf(';'))] : "";
                var comma = url.IndexOf(',');
                var bytes = comma > 0 ? (url.Length - comma - 1) * 3 / 4 : url.Length;
                var size = "";
                if (comma > 0 && media == "image/png")
                {
                    try
                    {
                        var data = Convert.FromBase64String(url[(comma + 1)..]);
                        size = $" {(data[16] << 24) | (data[17] << 16) | (data[18] << 8) | data[19]}x{(data[20] << 24) | (data[21] << 16) | (data[22] << 8) | data[23]}";
                    }
                    catch (FormatException) { }
                }
                parts.Add($"{type}:{media}{size} ~{bytes} bytes");
            }
        else parts.Add("text:" + Short(last?["content"]?.ToString() ?? ""));
        return $"chat tools={request["tools"]?.AsArray().Count ?? 0} messages={messages.Count} last user: {string.Join(" | ", parts)}";
    }

    private static string Short(string s) => (s.Length > 80 ? s[..80] + "…" : s).Replace("\n", " ");

    private static async Task<(string Head, string Body)> ReadRequestAsync(NetworkStream stream)
    {
        var buffer = new List<byte>();
        var chunk = new byte[8192];
        while (true)
        {
            var n = await stream.ReadAsync(chunk);
            if (n == 0) return ("", "");
            buffer.AddRange(chunk.AsSpan(0, n).ToArray());
            var all = buffer.ToArray();
            var end = IndexOf(all, "\r\n\r\n"u8.ToArray());
            if (end < 0) continue;
            var head = Encoding.UTF8.GetString(all, 0, end);
            var length = 0;
            foreach (var line in head.Split("\r\n"))
                if (line.StartsWith("content-length:", StringComparison.OrdinalIgnoreCase)) length = int.Parse(line[15..].Trim());
            if (all.Length >= end + 4 + length) return (head, Encoding.UTF8.GetString(all, end + 4, length));
        }
    }

    private static int IndexOf(byte[] haystack, byte[] needle)
    {
        for (var i = 0; i + needle.Length <= haystack.Length; i++)
            if (haystack.AsSpan(i, needle.Length).SequenceEqual(needle)) return i;
        return -1;
    }

    private static Task WriteAsync(NetworkStream stream, string text) => stream.WriteAsync(Encoding.UTF8.GetBytes(text)).AsTask();

    private async Task AnswerAsync(NetworkStream stream, JsonNode request)
    {
        var messages = request["messages"]?.AsArray() ?? [];
        var streaming = request["stream"]?.GetValue<bool>() ?? false;
        var system = messages.FirstOrDefault(m => m?["role"]?.GetValue<string>() == "system")?["content"]?.ToString() ?? "";
        var last = messages.LastOrDefault();
        var lastRole = last?["role"]?.GetValue<string>() ?? "";
        var lastUser = messages.LastOrDefault(m => m?["role"]?.GetValue<string>() == "user");
        var userText = TextOf(lastUser?["content"]);

        if (system.StartsWith(TitlePromptStart, StringComparison.Ordinal) || userText.StartsWith(TitlePromptStart, StringComparison.Ordinal))
        {
            await ReplyTextAsync(stream, streaming, """{"emoji":"🧪","title":"E2E check"}""", chunks: 1, delay: TimeSpan.Zero);
            return;
        }
        var lower = userText.ToLowerInvariant();
        // Tool results since the user's message: the step of a multi-step scenario.
        var lastUserIndex = messages.ToList().FindLastIndex(m => m?["role"]?.GetValue<string>() == "user");
        var toolResults = messages.Skip(lastUserIndex + 1).Count(m => m?["role"]?.GetValue<string>() == "tool");
        if (lower.Contains("plan please") && await PlanStepAsync(stream, toolResults)) return;
        if (lower.Contains("steps please"))
        {
            // steps please N: N quiet tool calls one after another, for histories longer than one page.
            var wanted = int.TryParse(lower.Split(' ').LastOrDefault(), out var steps) ? steps : 12;
            // A different pattern each time: the daemon stops a model that repeats one call.
            if (toolResults < wanted) await ReplyToolAsync(stream, "grep", new JsonObject { ["pattern"] = $"needle-{toolResults}" });
            else await ReplyTextAsync(stream, streaming, $"Steps finished: {userText.Trim()}", chunks: 2, delay: TimeSpan.Zero);
            return;
        }
        if (lastRole == "tool")
        {
            var tool = messages.Reverse().Select(m => m?["tool_calls"]?.AsArray().FirstOrDefault()?["function"]?["name"]?.ToString())
                .FirstOrDefault(n => n is not null) ?? "tool";
            await ReplyTextAsync(stream, streaming, $"Done: the {tool} tool finished.", chunks: 3, delay: TimeSpan.FromMilliseconds(120));
            return;
        }
        if (userText.Contains("Background task \"", StringComparison.Ordinal))
        {
            // The note a finished background task leaves (after the daemon's system prefix): it mentions
            // "background" but asks for nothing.
            await ReplyTextAsync(stream, streaming, "Noted.", chunks: 1, delay: TimeSpan.Zero);
            return;
        }
        if (userText.StartsWith("call ", StringComparison.Ordinal))
        {
            // call <tool> <json arguments>: exactly that tool call (permission checks, refusals).
            var rest = userText[5..];
            var space = rest.IndexOf(' ');
            var arguments = space < 0 ? new JsonObject() : JsonNode.Parse(rest[(space + 1)..])!.AsObject();
            await ReplyToolAsync(stream, space < 0 ? rest : rest[..space], arguments);
            return;
        }
        if (lower.Contains("markdown please"))
        {
            await ReplyTextAsync(stream, streaming, Markdown, chunks: 12, delay: TimeSpan.FromMilliseconds(80));
            return;
        }
        if (lower.Contains("chinese please"))
        {
            await ReplyTextAsync(stream, streaming, "你好！这是中文回答。\n\n第二段：输入法测试通过了吗？", chunks: 6, delay: TimeSpan.FromMilliseconds(100));
            return;
        }
        if (lower.Contains("think please"))
        {
            await ReplyReasoningAsync(stream, "Let me think about this step by step.\nFirst, the question.\nThen the answer.", "Thought it through: the answer is 42.");
            return;
        }
        if (lower.Contains("shell please"))
        {
            await ReplyToolAsync(stream, "shell", new JsonObject { ["command"] = "echo shell-ran" });
            return;
        }
        if (lower.Contains("long please"))
        {
            // long please N: N paragraphs at once, for long transcripts.
            var count = int.TryParse(lower.Split(' ').LastOrDefault(), out var n) ? n : 40;
            var text = string.Join("\n\n", Enumerable.Range(1, count).Select(i => $"Paragraph {i}: " + string.Concat(Enumerable.Repeat("lorem ipsum dolor sit amet ", 8))));
            await ReplyTextAsync(stream, streaming, text, chunks: 4, delay: TimeSpan.Zero);
            return;
        }
        if (lower.Contains("stars please"))
        {
            // stars please N: one paragraph of N "*a " units (quadratic for a naive inline parser), then a marker.
            var count = int.TryParse(lower.Split(' ').LastOrDefault(), out var n) ? n : 30000;
            var text = string.Concat(Enumerable.Repeat("*a [b <c ", count)) + "\n\nstars done";
            await ReplyTextAsync(stream, streaming, text, chunks: 20, delay: TimeSpan.FromMilliseconds(50));
            return;
        }
        if (lower.Contains("soak please"))
        {
            // soak please S: streams small pieces for S seconds (memory and handle checks).
            var seconds = int.TryParse(lower.Split(' ').LastOrDefault(), out var sec) ? sec : 60;
            var pieces = seconds * 20;
            await ReplyTextAsync(stream, streaming, string.Concat(Enumerable.Range(0, pieces).Select(i => i % 40 == 39 ? "word\n\n" : "word ")), chunks: pieces, delay: TimeSpan.FromMilliseconds(50));
            return;
        }
        if (lower.Contains("fail please"))
        {
            const string error = "{\"error\":\"fake failure\"}";
            await WriteAsync(stream, $"HTTP/1.1 500 Internal Server Error\r\ncontent-type: application/json\r\ncontent-length: {error.Length}\r\nconnection: close\r\n\r\n{error}");
            return;
        }
        if (lower.Contains("write"))
        {
            await ReplyToolAsync(stream, "write", new JsonObject { ["path"] = "notes.txt", ["content"] = "Notes written by the fake model.\nSecond line.\n" });
            return;
        }
        if (lower.Contains("background"))
        {
            await ReplyToolAsync(stream, "shell", new JsonObject { ["command"] = "sleep 120", ["run_in_background"] = true });
            return;
        }
        if (lower.Contains("offline retry please"))
        {
            await ReplyTextAsync(stream, streaming, "Back online: offline-done", chunks: 2, delay: TimeSpan.FromMilliseconds(100));
            return;
        }
        if (lower.Contains("restart test please"))
        {
            // Ends with "restart-done". The first answer takes about two minutes, so the daemon is certainly killed
            // mid-answer however long the screen takes to be read; the Retry answers in about 2 seconds.
            var first = Interlocked.Increment(ref _restartRequests) == 1;
            var words = Enumerable.Range(1, 20).Select(i => $"part{i} ");
            await ReplyTextAsync(stream, streaming, "Restart answer: " + string.Concat(words) + "restart-done", chunks: 22, delay: TimeSpan.FromMilliseconds(first ? 5000 : 100));
            return;
        }
        if (lower.Contains("slow"))
        {
            var words = Enumerable.Range(1, 50).Select(i => $"word{i} ");
            await ReplyTextAsync(stream, streaming, "Slow answer: " + string.Concat(words), chunks: 50, delay: TimeSpan.FromMilliseconds(400));
            return;
        }
        await ReplyTextAsync(stream, streaming, $"Hello from the fake model. You said: {userText.Trim()}", chunks: 6, delay: TimeSpan.FromMilliseconds(150));
    }

    private const string Markdown = """
        # A heading

        First paragraph with **bold**, `code` and a [web link](https://example.com/docs), a [mail link](mailto:someone@example.com),
        a [file link](file:///C:/Windows/win.ini) and a [script link](javascript:alert(1)).

        Second paragraph, so a selection can run across paragraphs.

        - one
        - two

        ```csharp
        var answer = 42;
        Console.WriteLine(answer);
        ```

        | Name | Value |
        | --- | --- |
        | a | 1 |
        """;

    /// <summary>
    /// "plan please": a todo list, then ls, read, a todo update, a shell step and a final todo, a second
    /// or two apart, so the plan card ticks and the steps group. False once the scenario is done.
    /// </summary>
    private static async Task<bool> PlanStepAsync(NetworkStream stream, int step)
    {
        static JsonObject Todo(params string[] states) => new()
        {
            ["todos"] = new JsonArray(states.Select((state, i) => (JsonNode)new JsonObject { ["content"] = $"Step {i + 1}", ["status"] = state }).ToArray()),
        };
        await Task.Delay(TimeSpan.FromSeconds(1.5));
        switch (step)
        {
            case 0: await ReplyToolAsync(stream, "todo", Todo("in_progress", "pending", "pending")); return true;
            case 1: await ReplyToolAsync(stream, "ls", new JsonObject { ["path"] = "." }); return true;
            case 2: await ReplyToolAsync(stream, "todo", Todo("completed", "in_progress", "pending")); return true;
            case 3: await ReplyToolAsync(stream, "read", new JsonObject { ["path"] = "README.md" }); return true;
            case 4: await Task.Delay(TimeSpan.FromSeconds(3)); await ReplyToolAsync(stream, "todo", Todo("completed", "completed", "in_progress")); return true;
            case 5: await Task.Delay(TimeSpan.FromSeconds(2)); await ReplyToolAsync(stream, "todo", Todo("completed", "completed", "completed")); return true;
            default: return false;
        }
    }

    private static async Task ReplyReasoningAsync(NetworkStream stream, string reasoning, string text)
    {
        await WriteAsync(stream, "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncache-control: no-cache\r\nconnection: close\r\n\r\n");
        foreach (var piece in reasoning.Split(' '))
        {
            await SendEventAsync(stream, new JsonObject
            {
                ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject { ["role"] = "assistant", ["reasoning_content"] = piece + " " } }),
            });
            await Task.Delay(150);
        }
        await SendEventAsync(stream, new JsonObject
        {
            ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject { ["content"] = text } }),
        });
        await SendEventAsync(stream, new JsonObject
        {
            ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject(), ["finish_reason"] = "stop" }),
            ["usage"] = new JsonObject { ["prompt_tokens"] = 10, ["completion_tokens"] = 5 },
        });
        await WriteAsync(stream, "data: [DONE]\n\n");
    }

    private static string TextOf(JsonNode? content) => content switch
    {
        null => "",
        JsonArray parts => string.Join("\n", parts.Select(p => p?["text"]?.ToString()).Where(t => t is not null)),
        _ => content.ToString(),
    };

    private static async Task ReplyTextAsync(NetworkStream stream, bool streaming, string text, int chunks, TimeSpan delay)
    {
        if (!streaming)
        {
            var body = new JsonObject
            {
                ["id"] = "fake", ["object"] = "chat.completion", ["model"] = ModelId,
                ["choices"] = new JsonArray(new JsonObject
                {
                    ["index"] = 0, ["finish_reason"] = "stop",
                    ["message"] = new JsonObject { ["role"] = "assistant", ["content"] = text },
                }),
                ["usage"] = new JsonObject { ["prompt_tokens"] = 10, ["completion_tokens"] = 5 },
            }.ToJsonString();
            await WriteAsync(stream, $"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {Encoding.UTF8.GetByteCount(body)}\r\nconnection: close\r\n\r\n{body}");
            return;
        }
        await WriteAsync(stream, "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncache-control: no-cache\r\nconnection: close\r\n\r\n");
        var size = Math.Max(1, (int)Math.Ceiling(text.Length / (double)chunks));
        for (var i = 0; i < text.Length; i += size)
        {
            var piece = text.Substring(i, Math.Min(size, text.Length - i));
            await SendEventAsync(stream, new JsonObject
            {
                ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject { ["role"] = "assistant", ["content"] = piece } }),
            });
            if (delay > TimeSpan.Zero) await Task.Delay(delay);
        }
        await SendEventAsync(stream, new JsonObject
        {
            ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject(), ["finish_reason"] = "stop" }),
            ["usage"] = new JsonObject { ["prompt_tokens"] = 10, ["completion_tokens"] = 5 },
        });
        await WriteAsync(stream, "data: [DONE]\n\n");
    }

    private static async Task ReplyToolAsync(NetworkStream stream, string name, JsonObject arguments)
    {
        await WriteAsync(stream, "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncache-control: no-cache\r\nconnection: close\r\n\r\n");
        await SendEventAsync(stream, new JsonObject
        {
            ["choices"] = new JsonArray(new JsonObject
            {
                ["index"] = 0,
                ["delta"] = new JsonObject
                {
                    ["role"] = "assistant",
                    ["tool_calls"] = new JsonArray(new JsonObject
                    {
                        ["index"] = 0, ["id"] = "call_" + Guid.NewGuid().ToString("N")[..8], ["type"] = "function",
                        ["function"] = new JsonObject { ["name"] = name, ["arguments"] = arguments.ToJsonString() },
                    }),
                },
            }),
        });
        await SendEventAsync(stream, new JsonObject
        {
            ["choices"] = new JsonArray(new JsonObject { ["index"] = 0, ["delta"] = new JsonObject(), ["finish_reason"] = "tool_calls" }),
            ["usage"] = new JsonObject { ["prompt_tokens"] = 10, ["completion_tokens"] = 5 },
        });
        await WriteAsync(stream, "data: [DONE]\n\n");
    }

    private static Task SendEventAsync(NetworkStream stream, JsonObject chunk) => WriteAsync(stream, $"data: {chunk.ToJsonString()}\n\n");

    public void Dispose()
    {
        _stop.Cancel();
        _listener.Stop();
    }
}
