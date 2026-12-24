using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Threading.Channels;
using D1V.Core.Demo;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Workbench.Common;

/// <summary>
/// Wraps a connection to D1V.Core's demo daemon with what the views need that it does not play:
/// provider profiles (providers.save, providers.remove, providers.test, and models.list showing
/// the saved ones), "Allow always" grants (grants.list, grants.revoke) and a way to push
/// notifications (the stress runs). Everything else goes to the demo daemon unchanged.
/// </summary>
public sealed class DemoWorkbenchTransport : ILocalTransport
{
    private readonly ScriptedLocalTransport _inner;
    private readonly DemoWorkbenchState _state;
    private readonly Channel<string> _out = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });
    private readonly HashSet<long> _modelLists = [];
    private readonly object _gate = new();
    private Task? _pump;

    public DemoWorkbenchTransport(ScriptedLocalTransport inner, DemoWorkbenchState state)
    {
        _inner = inner;
        _state = state;
    }

    /// <summary>Sends a line to the client as if the daemon had (task.changed bursts in the perf runs).</summary>
    public void Push(string line) => _out.Writer.TryWrite(line);

    public Task SendAsync(string line, CancellationToken cancellationToken = default)
    {
        LocalFrame frame;
        try { frame = LocalFrame.Classify(line); }
        catch (Exception) { return _inner.SendAsync(line, cancellationToken); }
        if (frame.Kind != LocalFrameKind.Request || frame.Method is not { } method) return _inner.SendAsync(line, cancellationToken);
        var id = frame.Id;
        switch (method)
        {
            case LocalMethod.ProvidersSave:
            {
                var parameters = LocalFrameReader.Params<LocalProvidersSaveParams>(line);
                var saved = _state.Save(parameters);
                Push(LocalFrameEncoder.Response(id, new LocalProvidersSaveResult(saved)));
                return Task.CompletedTask;
            }
            case LocalMethod.ProvidersRemove:
                _state.Remove(LocalFrameReader.Params<LocalProvidersRemoveParams>(line).Id);
                Push(LocalFrameEncoder.Response(id, LocalEmpty.Instance));
                return Task.CompletedTask;
            case LocalMethod.ProvidersTest:
                Push(LocalFrameEncoder.Response(id, DemoWorkbenchState.Test(LocalFrameReader.Params<LocalProvidersTestParams>(line))));
                return Task.CompletedTask;
            case LocalMethod.GrantsList:
                Push(LocalFrameEncoder.Response(id, new LocalGrantsListResult(_state.Grants)));
                return Task.CompletedTask;
            case LocalMethod.GrantsRevoke:
                _state.Revoke(LocalFrameReader.Params<LocalGrantsRevokeParams>(line).GrantId);
                Push(LocalFrameEncoder.Response(id, LocalEmpty.Instance));
                return Task.CompletedTask;
            case LocalMethod.ModelsList:
                lock (_gate) _modelLists.Add(id);
                return _inner.SendAsync(line, cancellationToken);
            default:
                return _inner.SendAsync(line, cancellationToken);
        }
    }

    public async IAsyncEnumerable<string> ReadLinesAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        lock (_gate) _pump ??= Task.Run(() => PumpAsync(cancellationToken), CancellationToken.None);
        await foreach (var line in _out.Reader.ReadAllAsync(cancellationToken)) yield return line;
    }

    private async Task PumpAsync(CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var line in _inner.ReadLinesAsync(cancellationToken)) _out.Writer.TryWrite(Rewrite(line));
            _out.Writer.TryComplete();
        }
        catch (Exception e)
        {
            _out.Writer.TryComplete(e);
        }
    }

    /// <summary>A models.list answer gets the demo profiles' addresses and the saved profiles.</summary>
    private string Rewrite(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            if (!root.TryGetProperty("id", out var idElement) || root.TryGetProperty("method", out _) || !root.TryGetProperty("result", out var result)) return line;
            var id = idElement.GetInt64();
            lock (_gate) if (!_modelLists.Remove(id)) return line;
            return LocalFrameEncoder.Response(id, _state.Catalog(LocalModelsListResult.Read(result)));
        }
        catch (Exception)
        {
            return line;
        }
    }

    public void Close() => _inner.Close();
}

/// <summary>What the demo workbench remembers across connections: saved provider profiles and grants.</summary>
public sealed class DemoWorkbenchState
{
    private readonly object _gate = new();
    private readonly List<LocalModelProvider> _profiles = [];
    private readonly HashSet<string> _removed = new(StringComparer.Ordinal);
    private readonly List<LocalGrant> _grants = [];
    private string? _defaultId;
    private int _counter;

    /// <param name="codeRoot">The folder the demo projects live in (a Windows path in the Windows app's demo).</param>
    public DemoWorkbenchState(string codeRoot = D1V.Core.Demo.DemoLocalDaemon.DefaultCodeRoot)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        // Windows has no standing shell grants (each command is approved), so its demo shows file grants only.
        var windows = codeRoot.Contains('\\');
        var shop = codeRoot + (windows ? "\\" : "/") + "bloom-shop";
        var docs = codeRoot + (windows ? "\\" : "/") + "bloom-docs";
        _grants.Add(new LocalGrant("grant_1", null, shop, windows ? "write" : "bash", windows ? "tests/**" : "npm test*", now - 86_400_000));
        _grants.Add(new LocalGrant("grant_2", DemoLocalDaemon.CheckoutSession, shop, "edit", "src/checkout/**", now - 3_600_000));
        _grants.Add(new LocalGrant("grant_3", null, docs, windows ? "edit" : "bash", windows ? "docs/**" : "npx markdownlint*", now - 7_200_000));
    }

    /// <summary>Starts with Ollama on this PC, so the providers page and the model menus show a local model.</summary>
    public DemoWorkbenchState WithOllama()
    {
        lock (_gate)
            _profiles.Add(new LocalModelProvider
            {
                Id = "ollama", Name = "Ollama", Kind = LocalProviderKind.Profile, Protocol = LocalWireProtocol.Chat, BaseUrl = "http://localhost:11434/v1",
                Models = [new LocalModelInfo("qwen2.5-coder:14b"), new LocalModelInfo("llama3.1:8b")],
            });
        return this;
    }

    public ValueList<LocalGrant> Grants
    {
        get { lock (_gate) return _grants.ToValueList(); }
    }

    public void Revoke(string id)
    {
        lock (_gate) _grants.RemoveAll(g => g.Id == id);
    }

    public string Save(LocalProvidersSaveParams p)
    {
        lock (_gate)
        {
            var id = p.Id ?? Slug(p.Name);
            _removed.Remove(id);
            _profiles.RemoveAll(x => x.Id == id);
            var models = p.Models is { IsEmpty: false } pinned ? pinned.Select(m => new LocalModelInfo(m)).ToValueList() : ModelsFor(p.BaseUrl);
            _profiles.Add(new LocalModelProvider
            {
                Id = id, Name = p.Name, Kind = LocalProviderKind.Profile, BaseUrl = p.BaseUrl, Models = models,
                Protocol = p.Protocol == LocalProviderProtocolChoice.Anthropic ? LocalWireProtocol.Anthropic : LocalWireProtocol.Chat,
                RequestedProtocol = p.Protocol, PinnedModels = p.Models ?? ValueList<string>.Empty,
            });
            if (p.MakeDefault == true) _defaultId = id;
            else if (p.MakeDefault == false && _defaultId == id) _defaultId = null;
            return id;
        }
    }

    private string Slug(string name)
    {
        var slug = new string(name.ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) ? c : '-').ToArray()).Trim('-');
        return (slug.Length == 0 ? "provider" : slug) + "-" + ++_counter;
    }

    public void Remove(string id)
    {
        lock (_gate)
        {
            _profiles.RemoveAll(p => p.Id == id);
            _removed.Add(id);
            if (_defaultId == id) _defaultId = null;
        }
    }

    private static ValueList<LocalModelInfo> ModelsFor(string baseUrl) =>
        baseUrl.Contains(":11434", StringComparison.Ordinal) ? [new LocalModelInfo("qwen2.5-coder:14b"), new LocalModelInfo("llama3.1:8b")]
        : baseUrl.Contains(":1234", StringComparison.Ordinal) ? [new LocalModelInfo("lmstudio-community/qwen2.5-7b-instruct")]
        : [new LocalModelInfo("model-a"), new LocalModelInfo("model-b")];

    /// <summary>
    /// providers.test as a server would answer: local and LAN addresses answer with their models,
    /// "unreachable" in the address fails, other hosts need a key.
    /// </summary>
    public static LocalProvidersTestResult Test(LocalProvidersTestParams p)
    {
        if (p.BaseUrl.Contains("unreachable", StringComparison.OrdinalIgnoreCase))
            return new LocalProvidersTestResult(false, ValueList<LocalModelInfo>.Empty, Error: "Could not connect to the server (connection refused).");
        var host = KnownProviderHost(p.BaseUrl);
        var local = host is not null && Core.Options.LocalNetworkAddress.IsLocal(host);
        if (!local && string.IsNullOrEmpty(p.ApiKey) && p.Id is null)
            return new LocalProvidersTestResult(false, ValueList<LocalModelInfo>.Empty, Error: "401 Unauthorized: an API key is required.");
        return new LocalProvidersTestResult(true, ModelsFor(p.BaseUrl), LocalWireProtocol.Chat);
    }

    private static string? KnownProviderHost(string url) => Core.Options.KnownProvider.HostOf(url);

    public LocalModelsListResult Catalog(LocalModelsListResult demo)
    {
        lock (_gate)
        {
            var providers = new List<LocalModelProvider>();
            foreach (var provider in demo.Providers)
            {
                if (provider.Id is { } id && _removed.Contains(id)) continue;
                var withAddress = provider.Id switch
                {
                    "openrouter" => provider with { BaseUrl = "https://openrouter.ai/api/v1" },
                    "work-anthropic" => provider with { BaseUrl = "https://api.anthropic.com/v1" },
                    _ => provider,
                };
                providers.Add(provider.Id == _defaultId && provider.Id is not null ? withAddress with { IsDefault = true } : withAddress);
            }
            foreach (var profile in _profiles)
                providers.Add(profile.Id == _defaultId ? profile with { IsDefault = true } : profile);
            return new LocalModelsListResult(providers.ToValueList(), demo.Default);
        }
    }
}

/// <summary>The demo's folders as files: the demo daemon's sessions live in macOS paths that do not exist on this PC.</summary>
public static class DemoFiles
{
    public const string Shop = "/Users/avery/code/bloom-shop";
    public const string Docs = "/Users/avery/code/bloom-docs";
    public const string Cli = "/Users/avery/code/bloom-cli";

    public static InMemoryFileSystem Create() => Create(D1V.Core.Demo.DemoLocalDaemon.DefaultCodeRoot);

    /// <summary>The demo folders under <paramref name="codeRoot"/> (the demo daemon's code root).</summary>
    public static InMemoryFileSystem Create(string codeRoot)
    {
        var root = codeRoot.Replace('\\', '/').TrimEnd('/');
        string Shop = root + "/bloom-shop", Docs = root + "/bloom-docs", Cli = root + "/bloom-cli";
        var fs = new InMemoryFileSystem();
        fs.AddFolder(Shop + "/.git")
          .AddFile(Shop + "/package.json", "{\n  \"name\": \"bloom-shop\",\n  \"private\": true,\n  \"scripts\": {\n    \"dev\": \"vite\",\n    \"build\": \"vite build\",\n    \"test\": \"vitest\"\n  }\n}\n")
          .AddFile(Shop + "/README.md", "# Bloom Shop\n\nThe storefront of Bloom Florist: catalogue, cart and checkout.\n\n```sh\nnpm install\nnpm run dev\n```\n")
          .AddFile(Shop + "/vite.config.ts", "import { defineConfig } from 'vite'\nimport react from '@vitejs/plugin-react'\n\nexport default defineConfig({ plugins: [react()] })\n")
          .AddFile(Shop + "/.env", "D1V_PROJECT_ID=prj_bloom\n")
          .AddFile(Shop + "/src/main.tsx", "import { createRoot } from 'react-dom/client'\nimport { App } from './App'\n\ncreateRoot(document.getElementById('root')!).render(<App />)\n")
          .AddFile(Shop + "/src/App.tsx", "export function App() {\n  return <Checkout />\n}\n")
          .AddFile(Shop + "/src/checkout/Checkout.tsx",
              "import { ApplePayButton } from './ApplePayButton'\n\nexport function Checkout() {\n  return (\n    <section>\n      <h1>Checkout</h1>\n      <ApplePayButton />\n    </section>\n  )\n}\n")
          .AddFile(Shop + "/src/checkout/ApplePayButton.tsx", "export function ApplePayButton() {\n  return <button className=\"apple-pay\">Pay</button>\n}\n")
          .AddFile(Shop + "/src/checkout/payment.test.ts", "import { describe, it, expect } from 'vitest'\n\ndescribe('payment', () => {\n  it('totals the cart', () => expect(1 + 1).toBe(2))\n})\n")
          .AddFile(Shop + "/src/styles/app.css", "body { font-family: system-ui; }\n.apple-pay { background: black; color: white; }\n")
          .AddFile(Shop + "/public/logo.png", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
          .AddFile(Shop + "/node_modules/react/package.json", "{ \"name\": \"react\" }\n")
          .AddFile(Docs + "/README.md", "# Bloom Docs\n")
          .AddFile(Docs + "/.env", "SITE_URL=https://docs.bloom.example\n")
          .AddFile(Docs + "/guide/install.md", "# Install\n\nSee [the guide]().\n")
          .AddFile(Docs + "/guide/deploy.md", "# Deploy\n# Production\n")
          .AddFile(Cli + "/Cargo.toml", "[package]\nname = \"bloom-cli\"\nversion = \"0.4.0\"\n")
          .AddFile(Cli + "/src/main.rs", "fn main() {\n    println!(\"bloom\");\n}\n");
        return fs;
    }
}
