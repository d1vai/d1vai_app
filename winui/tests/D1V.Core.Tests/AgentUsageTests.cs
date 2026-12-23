using D1V.Core.Agents;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

public class AgentUsageTests
{
    private static LocalAgentUsage.Provider Agent(string id, string status, params LocalAgentUsage.Window[] windows) =>
        new(id, id, status, "default", ["default"], windows);

    [Fact]
    public void ReadsWhatTheDaemonReports()
    {
        var usage = Wire.Decode<LocalAgentUsage>("""{"providers":[{"id":"opencode","name":"OpenCode","account":"default","accounts":["default"],"status":"signed_in","windows":[],"connected":["opencode","opencode-go","x"],"week":{"tokens":1200,"cost":0.5},"command_dir":"C:\\bin"},{"id":"antigravity","name":"Google Antigravity","account":"default","accounts":["default"],"status":"ok","windows":[{"label":"5h","group":"Gemini","used":10},{"label":"7d","group":"Gemini","used":40},{"label":"5h","group":"GPT","used":0.2},{"label":"credits","used":50,"left":5,"total":10}]}]}""");
        var agents = usage.Providers.ToArray();
        Assert.Equal(["OpenCode", "OpenCode Go", "x"], agents[0].ConnectedNames);
        Assert.Equal(new LocalAgentUsage.WeekUsage(1200, 0.5), agents[0].Week);
        Assert.Equal(@"C:\bin", agents[0].CommandDir);
        Assert.Equal([0.4, 0.1], agents[1].Rings);
        Assert.Equal(["Gemini: 5h 10%, 7d 40%", "GPT: 5h <1%"], agents[1].GroupLines);
        Assert.Equal(5d, agents[1].Windows[3].Left);
    }

    [Fact]
    public void OffersASignInOnlyWhereThereIsNoUsage()
    {
        Assert.Equal(AgentLogin.Claude, Agent("claude", "no_credentials").Login);
        Assert.Equal(AgentLogin.ZCode, Agent("zcode", "not_installed").Login);
        Assert.Null(Agent("claude", "signed_in").Login);
        Assert.Null(Agent("claude", "rate_limited", new LocalAgentUsage.Window("5h", 1)).Login);
        Assert.True(Agent("claude", "rate_limited", new LocalAgentUsage.Window("5h", 1)).IsStale);
        Assert.False(Agent("claude", "denied").RequiresSignIn);
        Assert.True(Agent("codebuddy", "denied").RequiresSignIn);
        Assert.False(Agent("codex", "unavailable").RequiresSignIn);
    }

    [Fact]
    public void TheCardListsOnlyInstalledAgents()
    {
        LocalAgentUsage.Provider[] all = [Agent("copilot", "signed_in"), Agent("claude", "ok"), Agent("codex", "not_installed"), Agent("dsh", "not_installed")];
        Assert.Equal(["claude"], LocalAgentUsage.Tiles(all).Select(a => a.Id));
        Assert.Equal(["copilot"], LocalAgentUsage.Rows(all).Select(a => a.Id));
    }

    [Fact]
    public void ASignedOutAgentsModelsGiveWayToItsSignIn()
    {
        var catalog = Wire.Decode<LocalModelsListResult>("""{"providers":[{"id":"agent:claude","name":"Claude Code","kind":"agent","available":true,"protocol":"chat","models":[{"id":"default"}]},{"id":"agent:codex","name":"Codex","kind":"agent","available":true,"protocol":"chat","models":[{"id":"default"},{"id":"gpt"}]}]}""");
        var claude = catalog.Providers[0];
        var codex = catalog.Providers[1];
        Assert.NotNull(LocalAgentUsage.SignedOut(claude, [Agent("claude", "no_credentials")]));
        Assert.NotNull(LocalAgentUsage.SignedOut(claude, [Agent("claude", "denied")]));
        Assert.Null(LocalAgentUsage.SignedOut(codex, [Agent("codex", "denied")]));
        Assert.Null(LocalAgentUsage.SignedOut(codex, [Agent("codex", "unavailable")]));
        Assert.Null(LocalAgentUsage.SignedOut(codex, []));
    }

    [Fact]
    public void EveryAgentOfTheDaemonHasASignInAndAnInstaller()
    {
        foreach (var id in new[] { "codex", "claude", "copilot", "opencode", "codebuddy", "antigravity", "dsh", "mcode", "zcode" })
        {
            var login = Assert.NotNull(AgentLogins.Parse(id));
            Assert.Equal(id, login.Id());
            Assert.NotEmpty(login.Installer());
            Assert.Contains("Update-D1VPath", login.Script());
        }
        Assert.Null(AgentLogins.Parse("cursor"));
    }

    [Fact]
    public void InstallsFirstOnlyWhereItShould()
    {
        Assert.Contains("claude.ai/install.ps1", AgentLogin.Claude.Script());
        Assert.DoesNotContain("install.ps1", AgentLogin.CodeBuddy.Script());
        Assert.Contains("install.ps1", AgentLogin.CodeBuddy.Script(installing: true));
        Assert.Contains("if ($true)", AgentLogin.Codex.Script(reinstalling: true));
        Assert.Contains("--version", AgentLogin.Codex.Script());
        Assert.DoesNotContain("--version", AgentLogin.Mcode.Script());
        Assert.DoesNotContain("ExecutionPolicy", AgentLogin.Claude.Script(installing: true));
    }

    [Fact]
    public void TheCommandFolderIsOnlyEverQuoted()
    {
        Assert.Equal("'a''; rm ‘‘x’’'", AgentLogins.Quote("a'; rm ‘x’"));
        var script = AgentLogin.Claude.Script(foundIn: @"C:\Users\O'Neil\bin");
        Assert.Contains(@"$env:Path = 'C:\Users\O''Neil\bin' + ';' + $env:Path", script);
    }

    private sealed class Terminal(string script) : IAgentTerminal
    {
        public string Script { get; } = script;
        public bool HasExited => ExitCode is not null;
        public int? ExitCode { get; private set; }
        public string Text { get; set; } = "";
        public bool Disposed { get; private set; }
        public void Send(string text) { }
        public void Dispose() => Disposed = true;
        public event Action<int>? Exited;
        public void Exit(int code) { ExitCode = code; Exited?.Invoke(code); }
    }

    private sealed class Rig
    {
        public LocalAgentUsage.Provider[] Answer = [Agent("codex", "no_credentials")];
        public readonly List<Terminal> Terminals = [];
        public readonly AgentUsageCenter Center;
        public int Ended;

        public Rig()
        {
            Center = new AgentUsageCenter(() => true, () => Task.FromResult(Answer), (_, _) => Task.CompletedTask)
            {
                StartTerminal = script => { var t = new Terminal(script); Terminals.Add(t); return t; },
            };
            Center.SignInEnded += () => Ended++;
        }
    }

    // The center marshals a terminal's exit to the context it was started on; the tests have none.
    private static void WithoutContext(Action test)
    {
        var before = SynchronizationContext.Current;
        SynchronizationContext.SetSynchronizationContext(null);
        try { test(); }
        finally { SynchronizationContext.SetSynchronizationContext(before); }
    }

    [Fact]
    public void UsageShowingUpEndsTheSignIn() => WithoutContext(() =>
    {
        var rig = new Rig();
        rig.Center.RefreshAsync().GetAwaiter().GetResult();
        rig.Center.SignIn(AgentLogin.Codex);
        rig.Center.SignIn(AgentLogin.Codex);
        Assert.Single(rig.Terminals);
        rig.Answer = [Agent("codex", "ok", new LocalAgentUsage.Window("5h", 1))];
        rig.Center.RefreshAsync().GetAwaiter().GetResult();
        Assert.Null(rig.Center.Terminal);
        Assert.True(rig.Terminals[0].Disposed);
        Assert.Equal(1, rig.Ended);
    });

    [Fact]
    public void ACommandThatCannotStartIsInstalledAgainOnce() => WithoutContext(() =>
    {
        var rig = new Rig();
        rig.Center.SignIn(AgentLogin.Codex);
        rig.Terminals[0].Text = "Error: Cannot find module 'x'";
        rig.Terminals[0].Exit(1);
        Assert.Equal(2, rig.Terminals.Count);
        Assert.True(rig.Center.Repairing);
        Assert.Contains("if ($true)", rig.Terminals[1].Script);
        rig.Terminals[1].Text = "Cannot find module";
        rig.Terminals[1].Exit(1);
        Assert.Equal(2, rig.Terminals.Count);
        Assert.NotNull(rig.Center.Terminal);
    });

    [Fact]
    public void ACancelledSignInIsNotRepaired() => WithoutContext(() =>
    {
        var rig = new Rig();
        rig.Center.SignIn(AgentLogin.Claude);
        rig.Terminals[0].Text = "Login cancelled";
        rig.Terminals[0].Exit(1);
        Assert.Single(rig.Terminals);
    });

    [Fact]
    public void TheDemoDaemonsAgentsDecode() =>
        Assert.Equal(9, Wire.Decode<LocalAgentUsage>(D1V.Core.Demo.DemoLocalDaemon.DemoUsage.ReplaceLineEndings("")).Providers.Count());
}
