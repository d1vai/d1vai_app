using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using D1V.Core.Environments;
using D1V.Core.Demo;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;
using D1V.Workbench.Inspector;
using D1V.Workbench.NewSession;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Settings;
using D1V.Workbench.Sidebar;
using D1V.Workbench.Tasks;

namespace D1V.Workbench.Tests;

/// <summary>The store over the demo daemon (with the workbench's provider and grant stand-ins) on a single-threaded "UI" dispatcher.</summary>
internal sealed class SideFixture : IDisposable
{
    public required LocalAgentStore Store { get; init; }
    public required DemoLocalDaemon Daemon { get; init; }
    public required InMemorySettingsStore Settings { get; init; }
    public required DemoWorkbenchState State { get; init; }

    public static async Task<SideFixture> StartAsync(IUiDispatcher ui, InMemorySettingsStore? settings = null, double titleDelay = 0.05)
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), null, TimeSpan.FromSeconds(titleDelay));
        var state = new DemoWorkbenchState();
        settings ??= new InMemorySettingsStore();
        var store = LocalAgentStore.Scripted(() => new DemoWorkbenchTransport(daemon.Connect(), state), ui, settings: settings);
        store.Connect(launchDaemon: false);
        await Eventually(() => store.Connection.IsConnected && store.Sessions.Count == 5 && store.Tasks.Count > 0, "not connected");
        return new SideFixture { Store = store, Daemon = daemon, Settings = settings, State = state };
    }

    public static async Task Eventually(Func<bool> condition, string message = "condition not met", double timeout = 5)
    {
        var clock = Stopwatch.StartNew();
        while (!condition())
        {
            if (clock.Elapsed.TotalSeconds > timeout) Assert.Fail(message);
            await Task.Delay(5);
        }
    }

    public static async Task OnUi(Func<SingleThreadDispatcher, Task> body)
    {
        using var ui = new SingleThreadDispatcher("workbench side test");
        await ui.Run(() => body(ui));
    }

    public void Dispose()
    {
        Store.Disconnect();
        Daemon.Dispose();
    }
}

public sealed class SidebarModelTests
{
    [Fact]
    public Task GroupsSessionsByFolderWithNestedChildrenAndMarkers() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new SidebarModel(f.Store, f.Settings);
        await SideFixture.Eventually(() => { model.Refresh(); return f.Store.ActiveTaskCountBySession.Count > 0; });
        model.Refresh();

        var folders = model.Rows.OfType<SidebarFolderRow>().Select(r => r.Title).ToList();
        Assert.Contains("bloom-shop", folders);
        Assert.Contains("bloom-docs", folders);
        Assert.Contains("bloom-cli", folders);

        var checkout = model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == DemoLocalDaemon.CheckoutSession);
        Assert.True(checkout.NeedsYou);
        Assert.Equal("🛒", checkout.Emoji);
        Assert.True(checkout.HasChildren);
        Assert.True(checkout.RunningTasks > 0);
        var release = model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == DemoLocalDaemon.ReleaseSession);
        Assert.True(release.IsRunning);

        // The explore session is a child of checkout: hidden until checkout is expanded.
        model.SetSessionExpanded(DemoLocalDaemon.CheckoutSession, true);
        model.Refresh();
        var explore = model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == DemoLocalDaemon.ExploreSession);
        Assert.Equal(1, explore.Depth);
        model.SetSessionExpanded(DemoLocalDaemon.CheckoutSession, false);
        model.Refresh();
        Assert.DoesNotContain(model.Rows.OfType<SidebarSessionRow>(), r => r.Id == DemoLocalDaemon.ExploreSession);
    });

    [Fact]
    public Task SearchFiltersAndShowsNoMatches() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new SidebarModel(f.Store, f.Settings);
        model.Query = "docs";
        model.Refresh();
        var ids = model.Rows.OfType<SidebarSessionRow>().Select(r => r.Id).ToList();
        Assert.Contains(DemoLocalDaemon.DocsSession, ids);
        Assert.DoesNotContain(DemoLocalDaemon.ReleaseSession, ids);

        model.Query = "zzz-nothing";
        model.Refresh();
        var empty = Assert.Single(model.Rows);
        Assert.Equal(SidebarEmptyKind.NoMatches, Assert.IsType<SidebarEmptyRow>(empty).Kind);
    });

    [Fact]
    public Task CollapsedFoldersArePersistedAndSelectionIsRevealed() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new SidebarModel(f.Store, f.Settings);
        model.Refresh();
        var docs = model.Rows.OfType<SidebarFolderRow>().Single(r => r.Title == "bloom-docs");
        model.SetFolderExpanded(docs.Folder, false);
        model.Refresh();
        Assert.DoesNotContain(model.Rows.OfType<SidebarSessionRow>(), r => r.Id == DemoLocalDaemon.DocsSession);
        Assert.NotNull(f.Settings.Get(SidebarCollapseState.StorageKey));

        // A new model reads it back.
        var again = new SidebarModel(f.Store, f.Settings);
        again.Refresh();
        Assert.DoesNotContain(again.Rows.OfType<SidebarSessionRow>(), r => r.Id == DemoLocalDaemon.DocsSession);

        // Selecting a session in a collapsed folder opens the folder.
        f.Store.SelectedSessionId = DemoLocalDaemon.DocsSession;
        again.Refresh();
        Assert.Contains(again.Rows.OfType<SidebarSessionRow>(), r => r.Id == DemoLocalDaemon.DocsSession && r.IsSelected);
    });

    [Fact]
    public Task ArchivedFolderStaysHiddenUntilRestoredAndKeepsItsSessions() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        using var model = new SidebarModel(f.Store, f.Settings);
        model.Select(DemoLocalDaemon.DocsSession);
        model.Refresh();
        var docs = model.Rows.OfType<SidebarFolderRow>().Single(r => r.Title == "bloom-docs");
        Assert.True(model.ArchiveFolder(docs.Folder));

        using var reopened = new SidebarModel(f.Store, f.Settings);
        reopened.Query = "docs";
        reopened.Refresh();
        Assert.DoesNotContain(reopened.Rows.OfType<SidebarFolderRow>(), r => r.Folder == docs.Folder);
        Assert.NotNull(f.Store.Session(DemoLocalDaemon.DocsSession));

        reopened.RestoreFolder(docs.Folder);
        reopened.Refresh();
        Assert.Contains(reopened.Rows.OfType<SidebarFolderRow>(), r => r.Folder == docs.Folder);
    });

    [Fact]
    public Task ClosingViewsMovesToANeighborWithoutRemovingHistory() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        using var model = new SidebarModel(f.Store, f.Settings);
        model.Refresh();
        var ids = model.VisibleOrder.ToArray();
        Assert.Equal(ids[1], model.CloseView(ids[0]));
        Assert.Equal(ids[2], model.CloseView(ids[1]));
        Assert.All(ids, id => Assert.NotNull(f.Store.Session(id)));
        model.Refresh();
        Assert.DoesNotContain(ids[0], model.VisibleOrder);
        Assert.DoesNotContain(ids[1], model.VisibleOrder);
        using var restored = new SidebarModel(f.Store, f.Settings);
        restored.Refresh();
        Assert.DoesNotContain(ids[0], restored.VisibleOrder);
        restored.Select(ids[0]);
        restored.Refresh();
        Assert.Contains(ids[0], restored.VisibleOrder);
    });

    [Fact]
    public Task TitleGoesFromPlaceholderToGenerated() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui, titleDelay: 0.3);
        var model = new SidebarModel(f.Store, f.Settings);
        var session = await f.Store.StartSessionAsync(new LocalSessionsCreateParams { Cwd = DemoFiles.Cli }, "Make the release build faster with caching");
        model.Refresh();
        var first = model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == session.Id);
        Assert.True(first.IsPlaceholderTitle || first.Title != DemoLocalDaemon.PlaceholderTitle);
        await SideFixture.Eventually(() =>
        {
            model.Refresh();
            return model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == session.Id) is { IsPlaceholderTitle: false } row
                && row.Title != DemoLocalDaemon.PlaceholderTitle;
        }, "the generated title did not arrive");
    });

    [Fact]
    public Task RenameArchiveAndKeyboardOrder() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new SidebarModel(f.Store, f.Settings);
        model.Refresh();
        Assert.Equal(model.VisibleOrder[0], model.Nth(1));
        model.Select(model.VisibleOrder[0]);
        Assert.Equal(model.VisibleOrder[1], model.Next());

        model.BeginRename(DemoLocalDaemon.DocsSession);
        model.Refresh();
        Assert.True(model.Rows.OfType<SidebarSessionRow>().Single(r => r.Id == DemoLocalDaemon.DocsSession).IsRenaming);
        model.CommitRename("Docs links");
        await SideFixture.Eventually(() => f.Store.Session(DemoLocalDaemon.DocsSession)?.Title == "Docs links", "rename");

        model.Archive(DemoLocalDaemon.EmailsSession);
        await SideFixture.Eventually(() => { model.Refresh(); return !model.VisibleOrder.Contains(DemoLocalDaemon.EmailsSession); }, "archive");
        Assert.Equal("🚀", SidebarModel.FirstEmoji("x🚀y"));
        Assert.Null(SidebarModel.FirstEmoji("abc"));
    });
}

public sealed class InspectorAndFilesTests
{
    [Fact]
    public void TabsAreKeptPerSessionAndPersisted()
    {
        var settings = new InMemorySettingsStore();
        var tabs = new InspectorTabStore(settings);
        tabs.Open(InspectorPane.Files, "a");
        tabs.Open(InspectorPane.Tasks, "b");
        tabs.Close(InspectorPane.Terminal, "b");
        var reread = new InspectorTabStore(settings);
        Assert.Equal(InspectorPane.Files, reread.TabsFor("a").Selected);
        Assert.Contains(InspectorPane.Files, reread.TabsFor("a").Tabs);
        Assert.DoesNotContain(InspectorPane.Files, reread.TabsFor("b").Tabs);
        Assert.DoesNotContain(InspectorPane.Terminal, reread.TabsFor("b").Tabs);
        Assert.Equal(InspectorPane.Tasks, reread.TabsFor("b").Selected);
    }

    [Fact]
    public Task FilesTreeLoadsLazilyAndFilters() => SideFixture.OnUi(async ui =>
    {
        var fs = DemoFiles.Create();
        var model = new FilesBrowserModel(DemoFiles.Shop, fs, ui);
        Assert.False(model.IsRootLoaded);
        Assert.Equal(0, fs.ListingCount(DemoFiles.Shop));
        model.LoadRootIfNeeded();
        await SideFixture.Eventually(() => model.IsRootLoaded, "root");
        Assert.Equal(1, fs.ListingCount(DemoFiles.Shop));
        // Children are not read until a folder opens; .git is hidden.
        Assert.Equal(0, fs.ListingCount(DemoFiles.Shop + "/src"));
        Assert.DoesNotContain(model.VisibleRows, r => r.Node.Name == ".git");
        var src = model.VisibleRows.Single(r => r.Node.Name == "src");
        model.Toggle(src.Node);
        await SideFixture.Eventually(() => model.ChildrenOf("src") is not null, "src");
        Assert.Equal(1, fs.ListingCount(DemoFiles.Shop + "/src"));
        Assert.Contains(model.VisibleRows, r => r.Depth == 1);

        model.Query = "payment";
        await SideFixture.Eventually(() => model.Results is not null, "search");
        Assert.NotEmpty(model.Results!);
        Assert.All(model.Results!, n => Assert.Contains("payment", n.RelativePath, StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(model.Results!, n => n.RelativePath.StartsWith("node_modules", StringComparison.Ordinal));
        model.Query = "";
        Assert.Null(model.Results);
    });

    [Fact]
    public void NaturalOrderAndSizes()
    {
        Assert.True(FilesBrowserModel.NaturalCompare("file2", "file10") < 0);
        Assert.True(FilesBrowserModel.Matches("src/lib/PayButtons.svelte", "paybut"));
        ViewStrings.Reset();
        Assert.Equal("2 KB", FilesBrowserModel.FormatSize(2048));
    }

    [Fact]
    public Task ChangesAndTabTitlesFollowTheTranscript() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        f.Store.Open(DemoLocalDaemon.DocsSession);
        var changes = new ChangesModel(f.Store, DemoLocalDaemon.DocsSession);
        await SideFixture.Eventually(() => changes.Rows.Count > 0, "no changes");
        var row = changes.Rows.First();
        Assert.True(row.Added > 0);
        changes.Toggle(row.Path);
        Assert.True(changes.Rows.First(r => r.Path == row.Path).IsExpanded);
        var inspector = new InspectorModel(f.Store, f.Settings);
        Assert.StartsWith(InspectorPane.Changes.Title(), inspector.Title(InspectorPane.Changes, DemoLocalDaemon.DocsSession));
        Assert.Contains(inspector.AddMenu(DemoLocalDaemon.DocsSession), i => i.IsNewSideChat);
    });
}

public sealed class TaskViewModelTests
{
    [Fact]
    public Task SessionPaneShowsOnlyThatSessionsTasks() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var docs = new SessionTasksModel(f.Store, DemoLocalDaemon.DocsSession);
        docs.Refresh();
        var tasks = docs.Rows.OfType<TaskItemRow>().Select(r => r.Task).ToList();
        Assert.NotEmpty(tasks);
        Assert.All(tasks, t => Assert.Equal(DemoLocalDaemon.DocsSession, t.Origin.SessionId));
        // The failed lint is folded under Finished with its failed count.
        var finished = docs.Rows.OfType<TaskFinishedToggleRow>().Single();
        Assert.Equal(1, finished.FailedCount);
        Assert.False(finished.IsExpanded);
        docs.ToggleFinished();
        docs.Refresh();
        Assert.Contains(docs.Rows.OfType<TaskItemRow>(), r => r.Task.State == LocalTaskState.Failed);

        var page = new TaskBoardPageModel(f.Store);
        page.Refresh();
        Assert.Contains(page.Rows.OfType<TaskItemRow>(), r => r.Task.Origin.SessionId == DemoLocalDaemon.CheckoutSession);
        page.Filter = page.Filter with { SessionId = DemoLocalDaemon.DocsSession };
        page.Refresh();
        Assert.All(page.Rows.OfType<TaskItemRow>(), r => Assert.Equal(DemoLocalDaemon.DocsSession, r.Task.Origin.SessionId));
    });

    [Fact]
    public Task StoppingATaskFinishesIt() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var checkout = new SessionTasksModel(f.Store, DemoLocalDaemon.CheckoutSession);
        checkout.Refresh();
        var running = checkout.Summary.Running.Count;
        Assert.True(running > 1);
        checkout.Stop("task_dev_shop");
        await SideFixture.Eventually(() => { checkout.Refresh(); return checkout.Summary.Running.Count == running - 1; }, "stop");
    });
}

public sealed class ProvidersAndEntryTests
{
    [Fact]
    public Task AddTestAndRemoveALocalProvider() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var providers = new ProvidersModel(f.Store);
        await providers.ReloadAsync();
        var before = providers.Providers.Count;

        var draft = ProvidersModel.DraftFor(ProvidersModel.OnThisPc.First(k => k.Id == "ollama"));
        var test = await providers.TestAsync(draft);
        Assert.True(test.Ok, test.Error);
        Assert.NotEmpty(test.Models);
        Assert.Contains("models", ProvidersModel.TestSummary(test));

        Assert.Null(await providers.SaveAsync(draft));
        Assert.Equal(before + 1, providers.Providers.Count);
        var added = providers.Providers.Single(p => p.Name == "Ollama");
        Assert.True(added.IsLocal);

        // A remote server without a key fails the test with the server's answer.
        var remote = new D1V.Core.Options.ProviderDraft { Address = "https://api.example.com/v1" };
        Assert.False((await providers.TestAsync(remote)).Ok);

        await providers.RemoveAsync(added);
        Assert.Equal(before, providers.Providers.Count);
    });

    [Fact]
    public Task GrantsCanBeRevoked() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var grants = new GrantsModel(f.Store);
        await grants.ReloadAsync();
        var count = grants.Grants.Count;
        Assert.True(count > 0);
        await grants.RevokeAsync(grants.Grants[0]);
        Assert.Equal(count - 1, grants.Grants.Count);
    });

    [Fact]
    public Task LocalOnlyIsRememberedAndCloudItemsAreGated() => SideFixture.OnUi(async ui =>
    {
        var settings = new InMemorySettingsStore();
        using var f = await SideFixture.StartAsync(ui, settings);
        var online = new ManualOnlineState(true);
        var entry = new EntryModel(settings, online, f.Store);
        Assert.Equal(EntryPhase.SignIn, entry.Phase);
        Assert.Equal(OnlineGate.Enabled, entry.SignInGate);
        entry.ChooseLocalOnly();
        Assert.Equal(EntryPhase.Workbench, entry.Phase);
        Assert.True(entry.IsLocalOnly);

        // Remembered: the next start goes straight to the workbench.
        var again = new EntryModel(settings, online, f.Store);
        Assert.Equal(EntryPhase.Workbench, again.Phase);
        Assert.Equal(OnlineGate.NeedsAccount, again.Gate());
        Assert.Equal(OnlineGate.Enabled, again.Gate(requiresCloud: false));

        online.IsOnline = false;
        Assert.Equal(OnlineGate.Offline, again.Gate());
        Assert.Equal(OnlineGate.Offline, again.SignInGate);
        Assert.True(again.Gate().IsBlocked());
        Assert.NotNull(again.Gate().Message());

        again.LeaveLocalOnly();
        Assert.Equal(EntryPhase.SignIn, again.Phase);
        Assert.False(new EntryModel(settings, online, f.Store).RememberedLocalOnly);
    });

    [Fact]
    public Task NewSessionDefaultsAndOfflineEnvironment() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), cloudAvailable: true, isOnline: true);
        await model.SelectFolderAsync(DemoFiles.Shop);
        Assert.True(model.HasOwnEnvironment);
        Assert.Equal(SessionEnvironmentKind.Folder, model.EnvironmentChoice);

        // bloom-docs has a .env without a D1V key: a new environment by default, none while the cloud is unavailable.
        await model.SelectFolderAsync(DemoFiles.Docs);
        Assert.Equal(SessionEnvironmentKind.CreateNew, model.EnvironmentChoice);
        model.SetCloudAvailable(false);
        Assert.Equal(SessionEnvironmentKind.None, model.EnvironmentChoice);
        Assert.False(model.ChooseEnvironment(SessionEnvironmentChoice.CreateNew));
        Assert.True(model.NewEnvironmentGate.IsBlocked());
        model.SetCloudAvailable(true);
        Assert.Equal(SessionEnvironmentKind.CreateNew, model.EnvironmentChoice);

        // Bypass asks once.
        Assert.False(model.PickPreset(LocalPermissionPreset.FullAccess));
        model.ConfirmBypass();
        Assert.Equal(LocalPermissionPreset.FullAccess, model.Preset);
    });

    [Fact]
    public Task NewSessionStartsAndRemembersTheFolder() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), cloudAvailable: false, isOnline: true);
        await model.SelectFolderAsync(DemoFiles.Shop);
        model.Text = "Add a gift message field";
        Assert.True(model.CanStart, model.Blocker?.Message);
        var id = await model.StartAsync();
        Assert.NotNull(id);
        Assert.Equal(DemoFiles.Shop, model.StoredRecents[0]);
        Assert.Equal("", model.Text);
    });
}

public sealed class ViewStringsTests
{
    private static string Root([System.Runtime.CompilerServices.CallerFilePath] string path = "") =>
        Path.GetFullPath(Path.Combine(Path.GetDirectoryName(path)!, "..", "..", "src", "D1V.Workbench"));

    [Fact]
    public void EveryKeyUsedHasEnglishAndChinese()
    {
        var root = Root();
        var dirs = new[] { "Common", "Sidebar", "NewSession", "Inspector", "Settings", "Onboarding", "Tasks" };
        var used = new HashSet<string>(StringComparer.Ordinal);
        foreach (var dir in dirs)
            foreach (var file in Directory.EnumerateFiles(Path.Combine(root, dir), "*.cs", SearchOption.AllDirectories))
                foreach (Match m in Regex.Matches(File.ReadAllText(file), "\"([A-Z][a-zA-Z]+_[A-Za-z]+)\""))
                    // Acct_ keys live in Account.resw (AccountStrings), checked by AccountWorkbenchTests.
                    if (!m.Groups[1].Value.StartsWith("Acct_", StringComparison.Ordinal)) used.Add(m.Groups[1].Value);
        Assert.NotEmpty(used);
        foreach (var language in new[] { "en-US", "zh-Hans" })
        {
            var table = ViewStrings.Table(language);
            var missing = used.Where(k => !table.ContainsKey(k)).ToList();
            Assert.True(missing.Count == 0, language + " misses " + string.Join(", ", missing));
            // Placeholders match the English text.
            var english = ViewStrings.Table("en-US");
            foreach (var key in used)
                Assert.Equal(Regex.Matches(english[key], @"\{\d\}").Count, Regex.Matches(table[key], @"\{\d\}").Count);
        }
        Assert.Contains("会话", ViewStrings.Table("zh-Hans")["Sidebar_NewSession"]);
    }
}

public sealed class FloodTests
{
    /// <summary>2,000 task changes a second reach the models as a handful of store notifications, not one per change.</summary>
    [Fact]
    public Task TaskFloodIsCoalesced() => SideFixture.OnUi(async ui =>
    {
        var daemon = new DemoLocalDaemon(TimeSpan.FromSeconds(0.01), null, TimeSpan.FromSeconds(0.05));
        DemoWorkbenchTransport? transport = null;
        var store = LocalAgentStore.Scripted(() => transport = new DemoWorkbenchTransport(daemon.Connect(), new DemoWorkbenchState()), ui);
        store.Connect(launchDaemon: false);
        await SideFixture.Eventually(() => store.Connection.IsConnected && store.Tasks.Count > 0, "connect");
        var page = new TaskBoardPageModel(store);
        var invalidations = 0;
        page.Invalidated += () => invalidations++;
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var clock = Stopwatch.StartNew();
        await Task.Run(() =>
        {
            for (var i = 0; i < 2000; i++)
                transport!.Push(LocalFrameEncoder.Notification(LocalNotificationMethod.TaskChanged, new LocalTaskInfo
                {
                    Id = $"flood_{i % 500}", Kind = LocalTaskKind.Shell, Title = "job", Origin = new LocalOrigin(DemoLocalDaemon.CheckoutSession),
                    State = LocalTaskState.Running, CreatedAt = now, StartedAt = now, Cpu = i % 100,
                }));
        });
        await SideFixture.Eventually(() => store.Board["flood_499"] is not null, "flood");
        await Task.Delay(100);
        clock.Stop();
        page.Refresh();
        Assert.True(invalidations < 200, $"{invalidations} invalidations for 2,000 changes");
        Assert.Contains(page.Rows.OfType<TaskItemRow>(), r => r.Task.Id == "flood_499");
        Console.WriteLine($"flood: 2000 changes in {clock.ElapsedMilliseconds} ms, {invalidations} invalidations");
        store.Disconnect();
        daemon.Dispose();
    });
}
