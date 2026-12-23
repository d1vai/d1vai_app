using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>
/// Port of NewSessionOptionsTests.swift: the pure rules of the New Session page and the session
/// option menus, and the wire shapes of models.list, env.status, env.merge and the new session
/// fields (old and new daemons).
/// </summary>
public class NewSessionOptionsTests
{
    private readonly InMemorySettingsStore _settings = new();

    private static JsonValue Encoded<TValue>(TValue value) where TValue : IWire<TValue> => JsonValue.Parse(Wire.Encode(value));

    [Fact]
    public void FreeModelsAreReadAndAbsentMeansNotFree()
    {
        var catalog = Wire.Decode<LocalModelsListResult>("""{"providers":[{"id":null,"name":"PAI","kind":"pai","available":true,"protocol":"chat","models":[{"id":"a","free":true},{"id":"b"}]}]}""");
        var models = Assert.Single(catalog.Providers).Models;
        Assert.True(models[0].Free);
        Assert.False(models[1].Free);
    }

    [Fact]
    public void ModeChangesApplyFromTheNextTurnOnlyForARunningAgent()
    {
        Assert.True(ComposerOptions.PresetAppliesNextTurn("agent:codex", LocalSessionState.Running));
        Assert.True(ComposerOptions.PresetAppliesNextTurn("agent:codex", LocalSessionState.Waiting));
        Assert.False(ComposerOptions.PresetAppliesNextTurn("agent:codex", LocalSessionState.Idle));
        Assert.False(ComposerOptions.PresetAppliesNextTurn(null, LocalSessionState.Running));
    }

    [Fact]
    public void AgentChoiceTravelsWithMessageAndUsageIsIndependent()
    {
        Assert.True(Encoded(new LocalModelsListParams(null))["include_agents"]?.BoolValue);
        var catalog = Wire.Decode<LocalModelsListResult>("""{"providers":[{"id":"agent:opencode","name":"OpenCode","kind":"agent","available":true,"protocol":"chat","models":[{"id":"deepseek/chat"}]}]}""");
        var provider = Assert.Single(catalog.Providers);
        Assert.Equal(LocalProviderKind.Agent, provider.Kind);
        var target = new LocalModelDefault(provider.Id, Assert.Single(provider.Models).Id);
        var message = new LocalSessionsSendParams("s", "continue") { Target = target };
        Assert.Equal(target, Wire.Decode<LocalSessionsSendParams>(Wire.Encode(message)).Target);
        var usage = Wire.Decode<LocalAgentUsage>("""{"providers":[{"id":"codex","name":"Codex","account":"default","accounts":["default"],"status":"ok","windows":[{"label":"5h","used":0}]}]}""");
        Assert.Equal(0d, Assert.Single(Assert.Single(usage.Providers).Windows).Used);
    }

    // MARK: Permission modes

    [Fact]
    public void BypassIsConfirmedOnceThenBecomesTheDefault()
    {
        var memory = new PermissionPresetMemory(_settings);
        Assert.False(memory.BypassAccepted);
        Assert.Equal(LocalPermissionPreset.Ask, memory.DefaultPreset);

        Assert.Equal(PermissionPresetOutcome.ConfirmBypass, memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: true));
        Assert.Equal(LocalPermissionPreset.Ask, memory.DefaultPreset); // an unconfirmed pick changes nothing
        Assert.Equal(PermissionPresetOutcome.ConfirmBypass, memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: false)); // a session's composer asks too

        memory.ConfirmBypass();
        Assert.True(memory.BypassAccepted);
        Assert.True(_settings.GetBool("localWorkbench.bypassPermissionsAccepted"));
        Assert.Equal(LocalPermissionPreset.FullAccess, memory.DefaultPreset); // new sessions start in Bypass from then on
        Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.FullAccess), memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: false)); // never asked again

        Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.AcceptEdits), memory.Choose(LocalPermissionPreset.AcceptEdits, forNewSession: true));
        Assert.Equal(LocalPermissionPreset.AcceptEdits, memory.DefaultPreset); // the last explicit pick for a new session is the default
        Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.ReadOnly), memory.Choose(LocalPermissionPreset.ReadOnly, forNewSession: false));
        Assert.Equal(LocalPermissionPreset.AcceptEdits, memory.DefaultPreset); // a running session's pick is not
        Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.FullAccess), memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: true));
        Assert.Equal(LocalPermissionPreset.FullAccess, memory.DefaultPreset);
    }

    [Fact]
    public void BypassAnnouncesItselfAndOffersSystemAccessOnce()
    {
        var memory = new PermissionPresetMemory(_settings);
        var posts = 0;
        EventHandler handler = (sender, _) => { if (ReferenceEquals(sender, memory)) posts++; };
        PermissionPresetMemory.BypassChosen += handler;
        try
        {
            Assert.Equal(PermissionPresetOutcome.ConfirmBypass, memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: false));
            Assert.Equal(0, posts); // nothing is in effect before the confirmation
            memory.ConfirmBypass();
            Assert.Equal(1, posts);
            Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.AcceptEdits), memory.Choose(LocalPermissionPreset.AcceptEdits, forNewSession: false));
            Assert.Equal(1, posts);
            Assert.Equal(PermissionPresetOutcome.Apply(LocalPermissionPreset.FullAccess), memory.Choose(LocalPermissionPreset.FullAccess, forNewSession: false));
            Assert.Equal(2, posts); // a later switch back announces itself too
        }
        finally
        {
            PermissionPresetMemory.BypassChosen -= handler;
        }

        // The system-access offer is taken once. (The macOS permission probes are not ported.)
        Assert.True(memory.TakeSystemAccessOffer());
        Assert.False(memory.TakeSystemAccessOffer()); // once only
    }

    [Fact]
    public void StoredBypassWithoutAcceptanceFallsBackToAsk()
    {
        _settings.Set(PermissionPresetMemory.DefaultPresetKey, "full_access");
        Assert.Equal(LocalPermissionPreset.Ask, new PermissionPresetMemory(_settings).DefaultPreset);
        _settings.Set(PermissionPresetMemory.DefaultPresetKey, "bogus");
        Assert.Equal(LocalPermissionPreset.Ask, new PermissionPresetMemory(_settings).DefaultPreset);
    }

    [Fact]
    public void CycleSkipsBypassUntilAccepted()
    {
        Assert.Equal([LocalPermissionPreset.ReadOnly, LocalPermissionPreset.Ask, LocalPermissionPreset.AcceptEdits, LocalPermissionPreset.FullAccess],
            PermissionPresets.Offered);
        Assert.Equal(LocalPermissionPreset.AcceptEdits, LocalPermissionPreset.Ask.Next(bypassAllowed: false));
        Assert.Equal(LocalPermissionPreset.ReadOnly, LocalPermissionPreset.AcceptEdits.Next(bypassAllowed: false));
        Assert.Equal(LocalPermissionPreset.FullAccess, LocalPermissionPreset.AcceptEdits.Next(bypassAllowed: true));
        Assert.Equal(LocalPermissionPreset.ReadOnly, LocalPermissionPreset.FullAccess.Next(bypassAllowed: true));
        Assert.Equal(LocalPermissionPreset.Ask, LocalPermissionPreset.ReadOnly.Next(bypassAllowed: true));
        Assert.Equal(LocalPermissionPreset.Ask, LocalPermissionPreset.FullAccess.Next(bypassAllowed: false)); // not in the cycle: back to Ask
        Assert.Equal(LocalPermissionPreset.Ask, LocalPermissionPreset.Unknown.Next(bypassAllowed: true));
    }

    // MARK: Model choice

    private static readonly LocalModelsListResult Catalog = new([
        new LocalModelProvider { Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Models = [new("kimi-k2.6", SupportsEffort: true), new("d1v-coder")] },
        new LocalModelProvider { Id = "openrouter", Name = "OpenRouter", Models = [new("gpt-5.1", SupportsEffort: true), new("qwen3-coder")] },
        new LocalModelProvider { Id = "anthropic", Name = "Anthropic", Available = false, Reason = "no key", Models = [new("sonnet", SupportsEffort: true)] },
    ], new LocalModelDefault(null, "kimi-k2.6"));

    [Fact]
    public void InitialChoiceIsTheDaemonDefaultWithMediumEffort()
    {
        var memory = new ModelChoiceMemory(_settings);
        Assert.Equal(new LocalModelChoice(null, "kimi-k2.6", LocalEffort.Medium), memory.InitialChoice(Catalog));
    }

    [Fact]
    public void RemembersTheLastChoicePerProvider()
    {
        var memory = new ModelChoiceMemory(_settings);
        memory.Remember(new LocalModelChoice(null, "kimi-k2.6", LocalEffort.High));
        memory.Remember(new LocalModelChoice("openrouter", "qwen3-coder"));
        Assert.Equal("openrouter", memory.LastProvider);
        Assert.Equal(new LocalModelChoice("openrouter", "qwen3-coder", null), memory.InitialChoice(Catalog));

        // Back on PAI, its own last model and effort come back.
        var pai = Catalog.Providers[0];
        Assert.Equal(new LocalModelChoice(null, "kimi-k2.6", LocalEffort.High), memory.Choice(pai, Catalog));
        // Picking a model keeps the current effort when it has one, drops it when it has none.
        Assert.Equal(new LocalModelChoice(null, "kimi-k2.6", LocalEffort.Low), memory.Pick(pai.Models[0], pai, LocalEffort.Low));
        Assert.Equal(new LocalModelChoice(null, "d1v-coder", null), memory.Pick(pai.Models[1], pai, LocalEffort.Low));
        var router = Catalog.Providers[1];
        Assert.Equal(LocalEffort.Medium, memory.Pick(router.Models[0], router, null).Effort);
    }

    [Fact]
    public void UnavailableOrVanishedMemoryFallsBack()
    {
        var memory = new ModelChoiceMemory(_settings);
        memory.Remember(new LocalModelChoice("anthropic", "sonnet", LocalEffort.Low));
        Assert.Equal("kimi-k2.6", memory.InitialChoice(Catalog)?.Model); // an unavailable provider is not restored
        memory.Remember(new LocalModelChoice("openrouter", "gone"));
        // A model no longer listed falls back to the provider's first.
        Assert.Equal(new LocalModelChoice("openrouter", "gpt-5.1", LocalEffort.Medium), memory.InitialChoice(Catalog));

        // Nothing usable at all: the default is kept so the page can say why.
        var dead = new LocalModelsListResult([new LocalModelProvider { Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Available = false }],
            new LocalModelDefault(null, "kimi-k2.6"));
        Assert.Equal(new LocalModelChoice(null, "kimi-k2.6"), new ModelChoiceMemory(new InMemorySettingsStore()).InitialChoice(dead));
    }

    [Fact]
    public void EffortTitles()
    {
        Assert.Equal([LocalEffort.Low, LocalEffort.Medium, LocalEffort.High], LocalEffortTitles.Offered);
        Assert.Equal("Medium", LocalEffort.Medium.Title());
        Assert.Equal("Default", LocalEffort.Unknown.Title());
    }

    // MARK: Folders

    private static LocalSessionInfo Session(string id, string folder, long updated, string? branch = "main") => new()
    {
        Id = id, Title = id, Cwd = folder, State = LocalSessionState.Idle, Model = "m", UpdatedAt = updated, ProjectRoot = folder, Branch = branch,
    };

    [Fact]
    public void RecentFoldersAreNewestFirstWithoutDuplicates()
    {
        LocalSessionInfo[] sessions = [Session("a", "/code/old", 1), Session("b", "/code/new", 9), Session("c", "/code/shop", 5)];
        var recents = NewSessionFolders.Recents(["/code/shop/", "/code/gone", "/code/docs"], sessions, p => p != "/code/gone", limit: 4);
        Assert.Equal(["/code/shop", "/code/docs", "/code/new", "/code/old"], recents);
    }

    [Fact]
    public void InitialFolder()
    {
        LocalSessionInfo[] sessions = [Session("a", "/a", 1), Session("b", "/b", 9)];
        Assert.Equal("/r", NewSessionFolders.Initial("/r/", "/l", sessions[0], sessions));
        Assert.Equal("/l", NewSessionFolders.Initial(null, "/l", sessions[0], sessions));
        Assert.Equal("/a", NewSessionFolders.Initial(null, null, sessions[0], sessions));
        Assert.Equal("/b", NewSessionFolders.Initial(null, null, null, sessions));
        Assert.Null(NewSessionFolders.Initial(null, null, null, []));
    }

    [Fact]
    public void GitRepositoryDetection()
    {
        var files = new HashSet<string> { "/code/shop/.git" };
        Assert.True(NewSessionFolders.IsGitRepository("/code/shop", fileExists: files.Contains));
        Assert.True(NewSessionFolders.IsGitRepository("/code/shop/packages/web", fileExists: files.Contains)); // inside a repository
        Assert.False(NewSessionFolders.IsGitRepository("/code/notes", fileExists: files.Contains));
        Assert.True(NewSessionFolders.IsGitRepository("/code/notes", [Session("a", "/code/notes", 0)], _ => false)); // a session there reports a branch
        Assert.False(NewSessionFolders.IsGitRepository("/code/notes", [Session("a", "/code/notes", 0, branch: null)], _ => false));
    }

    [Fact]
    public void GitRepositoryDetectionOnWindowsPaths()
    {
        var files = new HashSet<string> { @"C:\code\shop\.git" };
        Assert.True(NewSessionFolders.IsGitRepository(@"C:\code\shop\packages\web\", fileExists: files.Contains));
        Assert.False(NewSessionFolders.IsGitRepository(@"C:\code\notes", fileExists: files.Contains));
        Assert.Equal(@"C:\", NewSessionFolders.Normalize(@"C:\"));
        Assert.Equal(@"C:\code", NewSessionFolders.Normalize(@" C:\code\ "));
    }

    // MARK: Send

    private static readonly LocalModelProvider Pai = new() { Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Models = [new("kimi")] };

    [Fact]
    public void WhySendIsDisabled()
    {
        var state = new NewSessionDraftState
        {
            IsConnected = true, Folder = "/code/shop", Text = "Fix it", Env = new LocalEnvStatus(true, "p1", HasPaiKey: true), Provider = Pai,
        };
        Assert.Null(state.Blocker);

        state = state with { Text = "  \n" };
        Assert.Equal(NewSessionBlocker.EmptyText, state.Blocker);
        state = state with { Text = "Fix it", Worktree = true };
        Assert.Equal(NewSessionBlocker.WorktreeNeedsGit, state.Blocker);
        state = state with { IsGitRepository = true };
        Assert.Null(state.Blocker);

        state = state with { Env = new LocalEnvStatus(false) };
        Assert.Equal(NewSessionBlocker.NoEnvironment, state.Blocker); // no environment and no profile
        state = state with { Provider = new LocalModelProvider { Id = "openrouter", Name = "OpenRouter", Models = [new("x")] } };
        Assert.Null(state.Blocker); // a provider profile needs no environment
        state = state with { Provider = new LocalModelProvider { Id = "anthropic", Name = "Anthropic", Available = false, Reason = "no key" } };
        Assert.Equal(NewSessionBlocker.ProviderUnavailable("Anthropic", "no key"), state.Blocker);

        // An older daemon: no model list, environment unknown.
        state = state with { Provider = null, Env = null };
        Assert.Null(state.Blocker);
        state = state with { Env = new LocalEnvStatus(true, HasPaiKey: false) };
        Assert.Equal(NewSessionBlocker.NoEnvironment, state.Blocker);

        state = state with { Folder = null };
        Assert.Equal(NewSessionBlocker.NoFolder, state.Blocker);
        state = state with { IsConnected = false };
        Assert.Equal(NewSessionBlocker.NotConnected, state.Blocker);
        state = state with { IsSending = true };
        Assert.Equal(NewSessionBlocker.Sending, state.Blocker);
        Assert.NotEmpty(NewSessionBlocker.NoEnvironment.Message);
        Assert.Equal("Anthropic is unavailable: no key", NewSessionBlocker.ProviderUnavailable("Anthropic", "no key").Message);
        Assert.Equal("Anthropic is unavailable. Pick another model.", NewSessionBlocker.ProviderUnavailable("Anthropic", null).Message);
    }

    // MARK: Environment

    [Fact]
    public void MergePreviewListsKeyNames()
    {
        string[] existing = ["PUBLIC_URL", "D1V_PAI_API_KEY", "DATABASE_URL"];
        string[] incoming = ["D1V_PROJECT_ID", "D1V_PAI_API_KEY", "DATABASE_URL", "D1V_PROJECT_ID"];
        Assert.Equal(new EnvMergePreview(["D1V_PROJECT_ID"], [], existing), EnvMergePreview.Make(existing, incoming, LocalEnvMergeMode.Fill));
        Assert.Equal(new EnvMergePreview(["D1V_PROJECT_ID"], ["D1V_PAI_API_KEY", "DATABASE_URL"], ["PUBLIC_URL"]),
            EnvMergePreview.Make(existing, incoming, LocalEnvMergeMode.Replace));
        Assert.Equal(new EnvMergePreview(["A"], [], []), EnvMergePreview.Make([], ["A"], LocalEnvMergeMode.Fill));
    }

    [Fact]
    public void CloudVariablesCarryTheProjectIdAndNeverPrintValues()
    {
        var variables = CloudEnvironmentVariables.FromExport("# dev\nD1V_PAI_API_KEY=sk-secret\nexport DATABASE_URL=\"postgres://x\"\nD1V_PAI_API_KEY=sk-newer\n", "p1");
        Assert.Equal(["D1V_PAI_API_KEY", "DATABASE_URL", "D1V_PROJECT_ID"], variables.Select(v => v.Key));
        Assert.Equal("sk-newer", variables[0].Value);
        Assert.Equal("postgres://x", variables[1].Value);
        Assert.Equal("p1", variables[2].Value);
        var already = CloudEnvironmentVariables.Variables([new LocalEnvMergeVariable("D1V_PROJECT_ID", "p0")], "p1");
        Assert.Equal([new LocalEnvMergeVariable("D1V_PROJECT_ID", "p0")], already); // the export's own id wins

        var printed = $"{variables[0]} {variables} {string.Join(",", DotEnv.Parse("A=sk-newer"))}";
        Assert.DoesNotContain("sk-newer", printed);
        Assert.Contains("D1V_PAI_API_KEY", printed);
    }

    [Fact]
    public void DotEnvParsing()
    {
        var entries = DotEnv.Parse("\r\n# c\nlower=1 # note\nQ='quoted # kept'\n1BAD=x\nnoequals\r\nexport  E = v \n");
        Assert.Equal(["LOWER", "Q", "E"], entries.Select(e => e.Key));
        Assert.Equal(["1", "quoted # kept", "v"], entries.Select(e => e.Value));
        Assert.True(DotEnv.IsValidKey("A_B-C1"));
        Assert.False(DotEnv.IsValidKey("1A"));
        Assert.False(DotEnv.IsValidKey(""));
        Assert.False(DotEnv.IsValidKey("Ä"));
    }

    // MARK: Wire shapes

    [Fact]
    public void SessionInfoFromOlderAndNewerDaemons()
    {
        const string old = """{"id":"s1","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}""";
        var info = Wire.Decode<LocalSessionInfo>(old);
        Assert.Null(info.Effort);
        Assert.False(info.Worktree);

        const string @new = """{"id":"s1","title":"T","cwd":"/x/.d1v/worktrees/s1","state":"idle","preset":"full_access","engine":"native","model":"kimi","color":4,"last_seq":0,"created_at":1,"updated_at":2,"effort":"high","worktree":true}""";
        var newer = Wire.Decode<LocalSessionInfo>(@new);
        Assert.Equal(LocalEffort.High, newer.Effort);
        Assert.True(newer.Worktree);
        Assert.Equal(LocalPermissionPreset.FullAccess, newer.Preset);
        Assert.Null(Wire.Decode<LocalSessionInfo>(@new.Replace("\"high\"", "null")).Effort);
        Assert.Equal(LocalEffort.Unknown, Wire.Decode<LocalSessionInfo>(@new.Replace("\"high\"", "\"max\"")).Effort);
    }

    [Fact]
    public void CreateAndUpdateParamsLeaveNewFieldsOutUnlessSet()
    {
        var plain = Encoded(new LocalSessionsCreateParams { Cwd = "/x" });
        Assert.Null(plain["effort"]);
        Assert.Null(plain["worktree"]); // an older daemon reads the same request as before
        var full = Encoded(new LocalSessionsCreateParams
        {
            Cwd = "/x", Preset = LocalPermissionPreset.FullAccess, Provider = "openrouter", Model = "gpt", Effort = LocalEffort.Low, Worktree = true,
        });
        Assert.Equal("low", full["effort"]?.StringValue);
        Assert.Equal(true, full["worktree"]?.BoolValue);
        Assert.Equal("full_access", full["preset"]?.StringValue);

        var update = Encoded(new LocalSessionsUpdateParams("s1", Provider: "", Model: "kimi", Effort: LocalEffort.High));
        Assert.Equal("", update["provider"]?.StringValue); // an empty provider switches back to PAI
        Assert.Equal("high", update["effort"]?.StringValue);
        Assert.Null(Encoded(new LocalSessionsUpdateParams("s1", Preset: LocalPermissionPreset.Ask))["effort"]);
    }

    [Fact]
    public void ModelsListShapes()
    {
        const string json = """
            {"providers":[
              {"id":null,"name":"D1V PAI","kind":"pai","available":false,"reason":"no .env","protocol":"chat","models":[{"id":"kimi-k2.6","name":null,"supports_effort":true}]},
              {"id":"or","name":"OpenRouter","kind":"profile","available":true,"reason":null,"protocol":"responses","models":[{"id":"gpt"}]},
              {"id":"x","name":"X","kind":"future","protocol":"grpc"}
            ],"default":{"provider":"or","model":"gpt"}}
            """;
        var result = Wire.Decode<LocalModelsListResult>(json);
        Assert.Equal(3, result.Providers.Count);
        Assert.True(result.Providers[0].IsPai);
        Assert.Equal(LocalProviderKind.Pai, result.Providers[0].Kind);
        Assert.False(result.Providers[0].Available);
        Assert.Equal("no .env", result.Providers[0].Reason);
        Assert.Equal("kimi-k2.6", result.Providers[0].Models[0].DisplayName);
        Assert.True(result.Providers[0].Models[0].SupportsEffort);
        Assert.False(result.Providers[1].Models[0].SupportsEffort); // supports_effort defaults to false
        Assert.Equal(LocalWireProtocol.Responses, result.Providers[1].Protocol);
        Assert.Equal(LocalProviderKind.Unknown, result.Providers[2].Kind);
        Assert.Equal(LocalWireProtocol.Unknown, result.Providers[2].Protocol);
        Assert.True(result.Providers[2].Available && result.Providers[2].Models.IsEmpty);
        Assert.Equal(new LocalModelDefault("or", "gpt"), result.Default);
        Assert.Equal("OpenRouter", result.Provider("or")?.Name);
        Assert.Null(Wire.Decode<LocalModelsListResult>("{}").Default);

        Assert.Equal("/code", Encoded(new LocalModelsListParams("/code"))["cwd"]?.StringValue);
    }

    [Fact]
    public void EnvShapes()
    {
        var status = Wire.Decode<LocalEnvStatus>("""{"env_file":true,"project_id":"p1","has_pai_key":true,"keys":["A","B"]}""");
        Assert.Equal(new LocalEnvStatus(true, "p1", true, ["A", "B"]), status);
        Assert.True(status.IsBound);
        var empty = Wire.Decode<LocalEnvStatus>("""{"env_file":false}""");
        Assert.False(empty.IsBound || empty.HasPaiKey);
        Assert.True(empty.KeyNames.IsEmpty);

        var merge = Encoded(new LocalEnvMergeParams("/x", [new LocalEnvMergeVariable("K", "v")], LocalEnvMergeMode.Replace));
        Assert.Equal("replace", merge["mode"]?.StringValue);
        Assert.Equal(JsonValue.Parse("""{"key":"K","value":"v"}"""), merge["variables"]?.ArrayValue?[0]);
        Assert.Equal(new LocalEnvMergeResult(["K"], [], ["A"]), Wire.Decode<LocalEnvMergeResult>("""{"added":["K"],"replaced":[],"kept":["A"]}"""));
        Assert.Equal(new LocalEnvMergeResult(["K"], [], []), Wire.Decode<LocalEnvMergeResult>("""{"added":["K"]}"""));
    }

    [Fact]
    public void ArchiveResultShapes()
    {
        Assert.Equal(new LocalArchiveResult(true, "/w", "it has uncommitted changes"),
            LocalFrameReader.Result<LocalArchiveResult>("""{"jsonrpc":"2.0","id":1,"result":{"id":"s1","worktree_kept":true,"path":"/w","reason":"it has uncommitted changes"}}"""));
        const string session = """{"id":"s1","title":"T","cwd":"/x","state":"archived","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}""";
        Assert.Equal(new LocalArchiveResult(), LocalFrameReader.Result<LocalArchiveResult>($$"""{"jsonrpc":"2.0","id":1,"result":{{session}}}""")); // an older daemon returns the session
        Assert.Equal(new LocalArchiveResult(), Wire.Decode<LocalArchiveResult>("[]"));
    }

    [Fact]
    public void MethodNotFoundIsRecognised()
    {
        Assert.True(LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.MethodNotFound, "models.list")).IsMethodNotFound());
        Assert.False(LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.InvalidParams, "")).IsMethodNotFound());
        Assert.False(LocalClientException.TimedOut("x").IsMethodNotFound());
    }
}
