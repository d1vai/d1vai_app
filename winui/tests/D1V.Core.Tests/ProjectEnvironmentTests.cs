using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.Json;
using D1V.Core.Account;
using D1V.Core.Client;
using D1V.Core.Demo;
using D1V.Core.Environments;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using static D1V.Core.Tests.StoreTesting;

namespace D1V.Core.Tests;

/// <summary>Project environments of the New Session page, against a fake HTTP server on loopback and a fake <c>.env</c>.</summary>
public sealed class ProjectEnvironmentTests
{
    private const string Secret = "sk-fake-environment-secret-value";
    private const string Folder = "/work/shop";
    private const string CreatePath = "/api/projects/create-with-integrations";

    private sealed class FakeServer : IDisposable
    {
        private readonly HttpListener _listener;
        public readonly ConcurrentQueue<(string Method, string Path, string Body, string? Auth)> Calls = new();
        /// <summary>(status, body) for a path; awaited, so a test can hold a response back.</summary>
        public Func<string, Task<(int, string)>> Respond = DefaultAsync;
        public string Url { get; }

        public FakeServer()
        {
            int port;
            var probe = new TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();
            Url = $"http://localhost:{port}/";
            _listener = new HttpListener();
            _listener.Prefixes.Add(Url);
            _listener.Start();
            _ = Task.Run(Loop);
        }

        private async Task Loop()
        {
            while (_listener.IsListening)
            {
                HttpListenerContext context;
                try { context = await _listener.GetContextAsync(); }
                catch (Exception) { return; }
                _ = Task.Run(async () =>
                {
                    try
                    {
                        var path = context.Request.Url!.AbsolutePath;
                        var body = await new StreamReader(context.Request.InputStream, Encoding.UTF8).ReadToEndAsync();
                        Calls.Enqueue((context.Request.HttpMethod, path, body, context.Request.Headers["Authorization"]));
                        var (status, text) = await Respond(path);
                        context.Response.StatusCode = status;
                        var bytes = Encoding.UTF8.GetBytes(text);
                        await context.Response.OutputStream.WriteAsync(bytes);
                        context.Response.Close();
                    }
                    catch (Exception) { /* the client went away */ }
                });
            }
        }

        public int Count(string path) => Calls.Count(c => c.Path == path);

        public static (int, string) Ok(string data) => (200, $$"""{"code":0,"msg":"ok","data":{{data}}}""");

        public static string Project(string id, string name, string updated = "2026-12-01T00:00:00", string? tag = null, string summary = "") =>
            JsonSerializer.Serialize(new { id, project_name = name, project_description = summary, updated_at = updated, device_tag = tag });

        public static (int, string) Created(bool withVariables = true) => Ok($$"""
            {"project":{{Project("prj_new", "shop")}},"environment_variables":[
            {{(withVariables ? $$"""{"key":"D1V_PAI_API_KEY","value":"{{Secret}}"},{"key":"DATABASE_URL","value":"postgres://{{Secret}}"}""" : "")}}]}
            """);

        public static (int, string) Export() => Ok(JsonSerializer.Serialize(new { content = $"# generated\nD1V_PAI_API_KEY={Secret}\n", filename = ".env" }));

        public static Task<(int, string)> DefaultAsync(string path) => Task.FromResult(path switch
        {
            CreatePath => Created(),
            "/api/projects" => Ok($"[{Project("prj_old", "Old Shop", "2026-01-01T00:00:00", summary: "Café orders")},"
                + $"{Project("prj_device", "Local Workbench", tag: "abcd1234")},{Project("prj_blog", "Blog", "2026-11-01T00:00:00")}]"),
            _ when path.EndsWith("/env-vars/export", StringComparison.Ordinal) => Export(),
            _ => (404, """{"detail":"Not Found"}"""),
        });

        public void Dispose() => _listener.Close();
    }

    private sealed class FakeEnvFiles : IEnvFileStore
    {
        public readonly Dictionary<string, Dictionary<string, string>> Files = [];
        public readonly List<(string Folder, ValueList<LocalEnvMergeVariable> Variables, LocalEnvMergeMode Mode)> Merges = [];
        public Exception? MergeFailure;
        public Exception? StatusFailure;

        public Task<LocalEnvStatus> StatusAsync(string folder)
        {
            if (StatusFailure is { } failure) return Task.FromException<LocalEnvStatus>(failure);
            if (!Files.TryGetValue(folder, out var file)) return Task.FromResult(new LocalEnvStatus(false));
            return Task.FromResult(new LocalEnvStatus(true, file.GetValueOrDefault("D1V_PROJECT_ID"), file.ContainsKey("D1V_PAI_API_KEY"),
                file.Keys.ToValueList()));
        }

        public Task<LocalEnvMergeResult> MergeAsync(string folder, ValueList<LocalEnvMergeVariable> variables, LocalEnvMergeMode mode)
        {
            if (MergeFailure is { } failure) return Task.FromException<LocalEnvMergeResult>(failure);
            Merges.Add((folder, variables, mode));
            if (!Files.TryGetValue(folder, out var file)) Files[folder] = file = [];
            foreach (var v in variables)
                if (!file.ContainsKey(v.Key) || mode == LocalEnvMergeMode.Replace) file[v.Key] = v.Value;
            return Task.FromResult(new LocalEnvMergeResult(variables.Select(v => v.Key).ToValueList(), ValueList<string>.Empty, ValueList<string>.Empty));
        }
    }

    private sealed class Fixture : IDisposable
    {
        public readonly FakeServer Server = new();
        public readonly CapturingAccountLog Log = new();
        public readonly FakeEnvFiles Files = new();
        public readonly AccountApiClient Client;
        public readonly SessionEnvironmentModel Model;
        public int Reloads;

        public Fixture()
        {
            Client = new AccountApiClient(new HttpClientAccountHttp(), new Uri(Server.Url), () => "en", Log) { Token = "test-token" };
            Model = new SessionEnvironmentModel(new ProjectEnvironmentApi(Client), Files) { EnvFileWritten = () => { Reloads++; return Task.CompletedTask; } };
        }

        public static async Task<Fixture> InFolder()
        {
            var fixture = new Fixture();
            await fixture.Model.SetFolderAsync(Folder);
            return fixture;
        }

        /// <summary>Nothing the user or a log can see carries a value.</summary>
        public void AssertNoSecrets()
        {
            Log.AssertClean(Secret);
            foreach (var text in new[] { Model.Error, Model.Notice, Model.Title, Model.ProgressText, Model.PendingMerge?.ToString() })
                Assert.DoesNotContain(Secret, text ?? "", StringComparison.Ordinal);
        }

        public void Dispose() => Server.Dispose();
    }

    private static readonly HashSet<EnvironmentService> PaiAndDatabase = [EnvironmentService.Pai, EnvironmentService.Database];
    private static readonly EnvironmentProject OldShop = new("prj_old", "Old Shop");

    [Fact]
    public async Task ListsProjectsNewestFirstAndSearchesWithoutDeviceDefaults()
    {
        using var f = new Fixture();
        await f.Model.Projects.LoadAsync();
        Assert.Equal(["prj_device", "prj_blog", "prj_old"], f.Model.Projects.All.Select(p => p.Id));
        Assert.Equal(["prj_blog", "prj_old"], f.Model.Projects.Search("").Select(p => p.Id));
        Assert.Equal(["prj_old"], f.Model.Projects.Search("cafe SHOP").Select(p => p.Id));
        Assert.Empty(f.Model.Projects.Search("zzz"));
        Assert.Equal("Bearer test-token", f.Server.Calls.First().Auth);
        await f.Model.Projects.LoadAsync();
        Assert.Equal(1, f.Server.Count("/api/projects"));
    }

    [Fact]
    public async Task AFailedRefreshKeepsTheListAndAFailedFirstLoadSaysWhy()
    {
        using var f = new Fixture();
        f.Server.Respond = _ => Task.FromResult((500, """{"detail":"Down for a moment"}"""));
        await f.Model.Projects.LoadAsync();
        Assert.Equal("Down for a moment", f.Model.Projects.Error);
        f.Server.Respond = FakeServer.DefaultAsync;
        await f.Model.Projects.LoadAsync();
        Assert.Null(f.Model.Projects.Error);
        f.Server.Respond = _ => Task.FromResult((500, ""));
        await f.Model.Projects.LoadAsync(force: true);
        Assert.Equal(3, f.Model.Projects.All.Count);
        Assert.Null(f.Model.Projects.Error);
    }

    [Fact]
    public async Task CreatesAndWritesIntoAFolderWithoutEnvThenStarts()
    {
        using var f = await Fixture.InFolder();
        Assert.Equal(SessionEnvironmentKind.CreateNew, f.Model.Choice?.Kind);
        Assert.Equal(SessionStartStep.Create, f.Model.StartStep);
        Assert.True(f.Model.ShowsCreatesOnStartNote);

        var outcome = await f.Model.CreateAsync("  shop  ", PaiAndDatabase, thenStart: true);

        Assert.Equal(new EnvironmentOutcome(EnvironmentOutcomeKind.Written, StartSession: true), outcome);
        var (folder, variables, mode) = Assert.Single(f.Files.Merges);
        Assert.Equal((Folder, LocalEnvMergeMode.Fill), (folder, mode));
        Assert.Equal(["D1V_PAI_API_KEY", "DATABASE_URL", "D1V_PROJECT_ID"], variables.Select(v => v.Key));
        using var body = JsonDocument.Parse(f.Server.Calls.Single(c => c.Path == CreatePath).Body);
        var root = body.RootElement;
        Assert.Equal("shop", root.GetProperty("project_name").GetString());
        Assert.Equal("dev_environment", root.GetProperty("project_kind").GetString());
        Assert.True(root.GetProperty("wait_for_integrations").GetBoolean());
        Assert.True(root.GetProperty("enable_newapi").GetBoolean());
        Assert.True(root.GetProperty("enable_database").GetBoolean());
        Assert.False(root.GetProperty("enable_pay").GetBoolean());
        Assert.False(root.GetProperty("enable_d1v_login").GetBoolean());
        Assert.False(root.TryGetProperty("device_tag", out _));
        Assert.Equal(SessionEnvironmentKind.Folder, f.Model.Choice?.Kind);
        Assert.Equal(SessionStartStep.None, f.Model.StartStep);
        Assert.Equal("shop: 3 keys added, 0 replaced, 0 kept.", f.Model.Notice);
        Assert.Equal("shop", f.Model.Title);
        Assert.Equal(Path.Combine(Folder, ".env"), f.Model.EnvFilePath);
        Assert.Equal(1, f.Reloads);
        Assert.False(f.Model.IsBusy);
        f.AssertNoSecrets();
    }

    [Fact]
    public async Task AnExistingEnvAsksFirstAndCancelWritesNothing()
    {
        using var f = new Fixture();
        f.Files.Files[Folder] = new() { ["LOCAL"] = "1", ["DATABASE_URL"] = "mine" };
        await f.Model.SetFolderAsync(Folder);

        var outcome = await f.Model.CreateAsync("shop", PaiAndDatabase, thenStart: true);

        Assert.Equal(EnvironmentOutcomeKind.NeedsMergeChoice, outcome.Kind);
        var pending = f.Model.PendingMerge!;
        Assert.Equal(["LOCAL", "DATABASE_URL"], pending.ExistingKeys);
        Assert.Equal(["D1V_PAI_API_KEY", "D1V_PROJECT_ID"], pending.Preview(LocalEnvMergeMode.Fill).Added);
        Assert.Equal(["DATABASE_URL"], pending.Preview(LocalEnvMergeMode.Replace).Replaced);
        f.AssertNoSecrets();
        f.Model.DismissMerge();
        Assert.Empty(f.Files.Merges);
        Assert.Null(f.Model.PendingMerge);
        // The project exists now: Send binds it, it does not create a second one.
        Assert.Equal(SessionStartStep.Bind, f.Model.StartStep);
        Assert.Null(f.Model.IsolationWarning);

        Assert.Equal(EnvironmentOutcomeKind.NeedsMergeChoice, (await f.Model.BindAsync(f.Model.Choice!.Project!, thenStart: true)).Kind);
        outcome = await f.Model.MergeAsync(LocalEnvMergeMode.Replace);
        Assert.True(outcome.StartSession);
        Assert.Equal(LocalEnvMergeMode.Replace, Assert.Single(f.Files.Merges).Mode);
        Assert.Equal(1, f.Server.Count(CreatePath));
    }

    [Fact]
    public async Task CreatedButUnreadableVariablesWriteNothingAndRetryDoesNotCreateAgain()
    {
        using var f = await Fixture.InFolder();
        f.Server.Respond = path => Task.FromResult(path == CreatePath ? FakeServer.Created(withVariables: false) : (503, ""));

        var outcome = await f.Model.CreateAsync("shop", PaiAndDatabase, thenStart: true);

        Assert.Equal(EnvironmentOutcomeKind.Failed, outcome.Kind);
        Assert.Empty(f.Files.Merges);
        Assert.StartsWith("shop was created, but its variables could not be read", f.Model.Error);
        Assert.True(f.Model.CanRetry);
        f.Server.Respond = FakeServer.DefaultAsync;
        outcome = await f.Model.RetryAsync();
        Assert.Equal(new EnvironmentOutcome(EnvironmentOutcomeKind.Written, true), outcome);
        Assert.Null(f.Model.Error);
        Assert.Equal(1, f.Server.Count(CreatePath));
        f.AssertNoSecrets();
    }

    [Fact]
    public async Task APlanLimitShowsTheServersWordsAndCanBeRetried()
    {
        using var f = await Fixture.InFolder();
        f.Server.Respond = _ => Task.FromResult((200, """{"code":40301,"msg":"Project limit reached","data":null}"""));
        await f.Model.CreateAsync("shop", PaiAndDatabase);
        Assert.Equal("Could not create the environment: Project limit reached", f.Model.Error);
        Assert.Equal(SessionStartStep.Create, f.Model.StartStep);
        f.Server.Respond = FakeServer.DefaultAsync;
        Assert.Equal(EnvironmentOutcomeKind.Written, (await f.Model.RetryAsync()).Kind);
    }

    [Fact]
    public async Task AnUnreadableCreateAnswerWarnsThatTheProjectMayExistAndOffersNoBlindRetry()
    {
        using var f = await Fixture.InFolder();
        f.Server.Respond = path => path == CreatePath ? Task.FromResult((200, "<html>")) : FakeServer.DefaultAsync(path);
        await f.Model.CreateAsync("shop", PaiAndDatabase);
        Assert.Contains("may still have been created", f.Model.Error);
        Assert.False(f.Model.CanRetry);
        Assert.Empty(f.Files.Merges);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task CancelStopsTheRequestAndWritesNothing(bool creating)
    {
        using var f = await Fixture.InFolder();
        var release = new TaskCompletionSource();
        f.Server.Respond = async path => { await release.Task; return await FakeServer.DefaultAsync(path); };
        var work = creating ? f.Model.CreateAsync("shop", PaiAndDatabase, thenStart: true) : f.Model.BindAsync(OldShop, thenStart: true);
        await Eventually(() => !f.Server.Calls.IsEmpty, "no request");
        Assert.True(f.Model.CanCancel);
        Assert.Equal(creating ? "Creating shop…" : "Binding Old Shop…", f.Model.Title);
        Assert.Equal(EnvironmentOutcomeKind.Ignored, (await f.Model.BindAsync(OldShop)).Kind);

        f.Model.Cancel();

        Assert.Equal(new EnvironmentOutcome(EnvironmentOutcomeKind.Cancelled), await work);
        release.SetResult();
        Assert.Empty(f.Files.Merges);
        Assert.Null(f.Model.Error);
        Assert.False(f.Model.IsBusy);
        Assert.Equal(creating, f.Model.Notice is not null);
    }

    [Fact]
    public async Task AFailedWriteCanBeRetriedAndAnOldAgentIsNamed()
    {
        using var f = await Fixture.InFolder();
        f.Files.MergeFailure = new IOException("could not write .env: permission denied");
        Assert.Equal(EnvironmentOutcomeKind.Failed, (await f.Model.BindAsync(OldShop, thenStart: true)).Kind);
        Assert.StartsWith("Could not write .env:", f.Model.Error);
        f.AssertNoSecrets();
        f.Files.MergeFailure = null;
        Assert.True((await f.Model.RetryAsync()).StartSession);
        Assert.Equal(1, f.Server.Count("/api/projects/prj_old/env-vars/export"));

        f.Files.MergeFailure = LocalClientException.FromRpc(new LocalRpcError(LocalErrorCode.MethodNotFound, "unknown method"));
        await f.Model.SetFolderAsync("/work/other");
        await f.Model.BindAsync(OldShop);
        Assert.False(f.Model.IsSupported);
        Assert.Contains("Update d1v", f.Model.Error);
    }

    [Fact]
    public async Task AFailedStatusReadNeverMergesBlind()
    {
        using var f = await Fixture.InFolder();
        f.Files.StatusFailure = LocalClientException.NotConnected();
        Assert.Equal(EnvironmentOutcomeKind.Failed, (await f.Model.BindAsync(OldShop)).Kind);
        Assert.Empty(f.Files.Merges);
        f.Files.StatusFailure = null;
        Assert.Equal(EnvironmentOutcomeKind.Written, (await f.Model.RetryAsync()).Kind);
    }

    [Fact]
    public async Task AnExpiredTokenIsRefreshedAndTheRequestRetried()
    {
        using var f = await Fixture.InFolder();
        f.Server.Respond = path => path switch
        {
            "/api/user/token/refresh" => Task.FromResult(FakeServer.Ok("\"fresh-token\"")),
            _ when f.Server.Calls.Last().Auth == "Bearer test-token" => Task.FromResult((401, """{"detail":"expired"}""")),
            _ => FakeServer.DefaultAsync(path),
        };
        Assert.Equal(EnvironmentOutcomeKind.Written, (await f.Model.CreateAsync("shop", PaiAndDatabase)).Kind);
        Assert.Equal("fresh-token", f.Client.Token);
        Assert.Equal("Bearer fresh-token", f.Server.Calls.Last(c => c.Path == CreatePath).Auth);
    }

    [Fact]
    public async Task SwitchingFoldersDuringCreationWritesTheFirstFolderAndStartsNothing()
    {
        using var f = await Fixture.InFolder();
        var release = new TaskCompletionSource();
        f.Server.Respond = async path => { await release.Task; return await FakeServer.DefaultAsync(path); };
        var work = f.Model.CreateAsync("shop", PaiAndDatabase, thenStart: true);
        await f.Model.SetFolderAsync("/work/other");
        release.SetResult();

        Assert.Equal(new EnvironmentOutcome(EnvironmentOutcomeKind.Written, StartSession: false), await work);
        Assert.Equal(Folder, Assert.Single(f.Files.Merges).Folder);
        Assert.Equal(SessionEnvironmentKind.CreateNew, f.Model.Choice?.Kind);
    }

    [Fact]
    public async Task SigningOutDuringCreationWritesNothing()
    {
        using var f = await Fixture.InFolder();
        var release = new TaskCompletionSource();
        f.Server.Respond = async path => { await release.Task; return await FakeServer.DefaultAsync(path); };
        var work = f.Model.CreateAsync("shop", PaiAndDatabase, thenStart: true);
        f.Model.Reset();
        release.SetResult();
        Assert.Equal(EnvironmentOutcomeKind.Cancelled, (await work).Kind);
        Assert.Empty(f.Files.Merges);
        Assert.Empty(f.Model.Projects.All);
        Assert.Null(f.Model.Notice);
    }

    [Fact]
    public async Task ChoiceRulesMatchTheMac()
    {
        using var f = await Fixture.InFolder();
        var model = f.Model;
        Assert.False(model.Choose(SessionEnvironmentChoice.Folder));
        Assert.True(model.ShowsNoneOption);

        // A folder without an environment only records the picked project, with a warning.
        await model.PickProjectAsync(OldShop);
        Assert.Equal(OldShop, model.IsolationWarning);
        Assert.Equal("prj_old", model.SelectedProjectId);
        Assert.Empty(f.Server.Calls);

        model.SetCloudAvailable(false);
        Assert.Equal(SessionEnvironmentKind.None, model.Choice?.Kind);
        Assert.False(model.Choose(SessionEnvironmentChoice.CreateNew));
        Assert.Equal(EnvironmentOutcomeKind.Ignored, (await model.CreateAsync("shop", PaiAndDatabase)).Kind);
        model.SetCloudAvailable(true);
        Assert.Equal(SessionEnvironmentKind.Existing, model.Choice?.Kind);

        // A folder with its own environment keeps it and binds a picked project at once.
        f.Files.Files["/work/bound"] = new() { ["D1V_PROJECT_ID"] = "prj_blog", ["D1V_PAI_API_KEY"] = "x" };
        await model.SetFolderAsync("/work/bound");
        Assert.Equal(SessionEnvironmentKind.Folder, model.Choice?.Kind);
        Assert.True(model.ShowsFolderOption);
        Assert.False(model.ShowsNoneOption);
        Assert.Equal("Project prj_blog", model.Title);
        await model.Projects.LoadAsync();
        Assert.Equal("Blog", model.Title);
        Assert.Equal(EnvironmentOutcomeKind.NeedsMergeChoice, (await model.PickProjectAsync(OldShop)).Kind);
    }

    [Fact]
    public async Task SendIsNotBlockedByTheKeyTheEnvironmentStepWillWrite()
    {
        using var f = await Fixture.InFolder();
        var pai = new LocalModelProvider { Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Available = false, Protocol = LocalWireProtocol.Chat, Models = [] };
        var state = new NewSessionDraftState { IsConnected = true, Folder = Folder, Text = "hi", Env = f.Model.Status, Provider = pai };
        Assert.NotNull(state.Blocker);
        Assert.Null(f.Model.ForSend(state).Blocker);
        f.Model.Choose(SessionEnvironmentChoice.WithoutEnvironment);
        Assert.NotNull(f.Model.ForSend(state).Blocker);
    }

    [Fact]
    public void TheFormKeepsOneCoreServiceAndSuggestsTheFolderName()
    {
        var form = new CreateEnvironmentForm(Path.Combine("work", "shop") + Path.DirectorySeparatorChar);
        Assert.Equal("shop", form.Name);
        Assert.Equal(6, form.Selected.Count);
        foreach (var service in EnvironmentServices.All) form.Set(service, false);
        Assert.Single(form.Selected);
        Assert.NotEqual(EnvironmentService.D1vLogin, form.Selected.Single());
        Assert.False(form.CanToggle(form.Selected.Single()));
        Assert.True(form.CanCreate);
        form.Name = "  ";
        Assert.False(form.CanCreate);
        form.Query = "postgres database";
        Assert.Equal([EnvironmentService.Database], form.Shown);
        Assert.Equal("Project Environment", new CreateEnvironmentForm(null).Name);
    }

    [Fact]
    public void EveryStringIsTranslated()
    {
        static List<string> All()
        {
            var texts = typeof(EnvironmentStrings).GetProperties(BindingFlags.Public | BindingFlags.Static).Select(p => (string)p.GetValue(null)!).ToList();
            foreach (var method in typeof(EnvironmentStrings).GetMethods(BindingFlags.Public | BindingFlags.Static).Where(m => !m.IsSpecialName))
                texts.Add((string)method.Invoke(null, method.GetParameters().Select(p => p.ParameterType == typeof(int) ? (object)1 : "x").ToArray())!);
            texts.AddRange(EnvironmentServices.All.Select(s => s.Detail()));
            texts.AddRange(EnvironmentServices.All.Where(s => s != EnvironmentService.Pai).Select(s => s.Title()));
            return texts;
        }
        List<string> english, chinese;
        using (L.Use("en")) english = All();
        using (L.Use("zh-Hans")) chinese = All();
        Assert.Empty(english.Zip(chinese).Where(pair => pair.First == pair.Second).Select(pair => pair.First));
    }

    [Fact]
    public Task WritesThroughTheLocalAgent() => StoreTesting.OnUi(async ui =>
    {
        using var server = new FakeServer();
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01));
        var store = LocalAgentStore.Scripted(daemon.Connect, ui);
        store.Connect(launchDaemon: false);
        await Eventually(() => store.Connection.IsConnected, "not connected");
        var client = new AccountApiClient(new HttpClientAccountHttp(), new Uri(server.Url), () => "en") { Token = "test-token" };
        var model = new SessionEnvironmentModel(new ProjectEnvironmentApi(client), new AgentEnvFileStore(store));
        await model.SetFolderAsync("/demo/no-env-folder");

        var outcome = await model.CreateAsync("shop", PaiAndDatabase, thenStart: true);

        Assert.True(outcome.StartSession);
        Assert.Equal("prj_new", model.Status?.ProjectId);
        Assert.True(model.Status?.HasPaiKey);
    });
}
