using System.Text.Json.Nodes;

namespace D1V.E2E;

/// <summary>
/// A stdio MCP server with one tool, <c>echo</c>: newline-delimited JSON-RPC on stdin and stdout
/// (<c>D1V.E2E.exe mcp-serve</c>, named by the scratch project's <c>.mcp.json</c>).
/// </summary>
public static class FakeMcpServer
{
    public static int Run()
    {
        var input = new StreamReader(Console.OpenStandardInput(), new System.Text.UTF8Encoding(false));
        var output = new StreamWriter(Console.OpenStandardOutput(), new System.Text.UTF8Encoding(false)) { AutoFlush = true, NewLine = "\n" };
        while (input.ReadLine() is { } line)
        {
            if (line.Length == 0 || JsonNode.Parse(line) is not JsonObject request || request["id"] is not { } id) continue;
            JsonNode result = request["method"]?.ToString() switch
            {
                "initialize" => new JsonObject
                {
                    ["protocolVersion"] = request["params"]?["protocolVersion"]?.ToString() ?? "2025-06-18",
                    ["capabilities"] = new JsonObject { ["tools"] = new JsonObject() },
                    ["serverInfo"] = new JsonObject { ["name"] = "fake", ["version"] = "1.0" },
                },
                "tools/list" => new JsonObject
                {
                    ["tools"] = new JsonArray(new JsonObject
                    {
                        ["name"] = "echo", ["description"] = "Echoes the text.",
                        ["inputSchema"] = new JsonObject { ["type"] = "object", ["properties"] = new JsonObject { ["text"] = new JsonObject { ["type"] = "string" } } },
                    }),
                },
                "tools/call" => new JsonObject
                {
                    ["content"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = "echo: " + request["params"]?["arguments"]?["text"] }),
                },
                _ => new JsonObject(),
            };
            output.WriteLine(new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["result"] = result }.ToJsonString());
        }
        return 0;
    }
}
