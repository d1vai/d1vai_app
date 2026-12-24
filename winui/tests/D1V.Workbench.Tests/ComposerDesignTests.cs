using D1V.Core.Composer;
using D1V.Core.Environments;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Workbench.Common;
using D1V.Workbench.Composer;
using D1V.Workbench.Conversation;
using D1V.Workbench.NewSession;

namespace D1V.Workbench.Tests;

/// <summary>The model picker's columns, search and keys.</summary>
public sealed class ModelPickerStateTests
{
    private static LocalModelInfo Model(string id) => new(id, id.ToUpperInvariant(), false, true);

    private static LocalModelProvider Provider(string? id, string name, bool available = true, params string[] models) => new()
    {
        Id = id, Name = name, Available = available, Kind = id is null ? LocalProviderKind.Pai : LocalProviderKind.Profile,
        Models = models.Select(Model).ToValueList(),
    };

    private static LocalModelsListResult Catalog() => new(new[]
    {
        Provider(null, "PAI", true, "kimi", "glm"),
        Provider("off", "Broken", false, "old"),
        Provider("local", "Ollama", true, "qwen", "llama"),
    }.ToValueList(), null);

    [Fact]
    public void OpensOnTheCurrentModelAndArrowsSkipDisabledRows()
    {
        var state = new ModelPickerState(Catalog(), null, "glm");
        Assert.Equal("glm", state.Selected!.Model.Id);
        Assert.Equal(5, state.Results.Count);
        state.Key(ModelPickerKey.Down);
        Assert.Equal("qwen", state.Selected!.Model.Id);
        state.Key(ModelPickerKey.Up);
        Assert.Equal("glm", state.Selected!.Model.Id);
    }

    [Fact]
    public void TypingFiltersByProviderAndModelAndEnterPicks()
    {
        var state = new ModelPickerState(Catalog(), null, "glm");
        state.SetQuery("OLL qwe");
        Assert.Equal("qwen", Assert.Single(state.Results).Model.Id);
        Assert.Equal(ModelPickerKeyResult.Pick, state.Key(ModelPickerKey.Enter));
        state.SetQuery("nothing");
        Assert.Equal(ModelPickerPane.NoMatches, state.Pane);
        Assert.Equal(ModelPickerKeyResult.Handled, state.Key(ModelPickerKey.Enter));
    }

    [Fact]
    public void LeftAndRightChangeColumnOnlyAtTheEndsOfTheQuery()
    {
        var state = new ModelPickerState(Catalog(), null, "glm");
        Assert.Equal(ModelPickerKeyResult.PassThrough, state.Key(ModelPickerKey.Left, caretAtStart: false));
        Assert.Equal(ModelPickerKeyResult.Handled, state.Key(ModelPickerKey.Left));
        Assert.Equal(ModelPickerColumn.Providers, state.Column);
        state.Key(ModelPickerKey.Down);
        Assert.Equal(0, state.Scope);
        state.Key(ModelPickerKey.Down);
        state.Key(ModelPickerKey.Down);
        Assert.Equal(2, state.Scope);
        Assert.Equal(2, state.Results.Count);
        Assert.Equal(ModelPickerKeyResult.Handled, state.Key(ModelPickerKey.Enter));
        Assert.Equal(ModelPickerColumn.Models, state.Column);
        Assert.Equal(ModelPickerKeyResult.PassThrough, state.Key(ModelPickerKey.Right));
    }

    [Fact]
    public void LoadingFailedSignedOutAndOfflineAreTheirOwnStates()
    {
        Assert.Equal(ModelPickerPane.Loading, new ModelPickerState(null, null, null).Pane);
        Assert.Equal(ModelPickerPane.Failed, new ModelPickerState(null, null, null, failed: true).Pane);

        var signedOut = new ModelPickerState(Catalog(), "local", "qwen", signedOut: p => p.Id == "local");
        Assert.Equal(ModelPickerPane.SignIn, signedOut.Pane);
        signedOut.ShowAnyway(signedOut.ScopeProvider!);
        Assert.Equal(ModelPickerPane.Models, signedOut.Pane);

        var offline = new ModelPickerState(Catalog(), null, "glm", isOnline: false);
        Assert.Equal("qwen", offline.Selected!.Model.Id);
    }

    [Theory]
    [InlineData(1200, 800, 760, 790, true)]   // under a session's field
    [InlineData(1200, 800, 200, 230, false)]  // near the top: below the button
    [InlineData(400, 420, 250, 280, true)]    // a small window
    public void ThePickerNeverCoversTheTitleBar(double width, double height, double top, double bottom, bool above)
    {
        var place = ModelPickerPlacement.Place(width, height, top, bottom);
        Assert.Equal(above, place.Above);
        Assert.True(place.Width <= width - 24 || place.Width == 260);
        var total = place.ListHeight + ModelPickerPlacement.Chrome;
        if (place.ListHeight > 96)
            Assert.True(above ? top - total >= ModelPickerPlacement.TitleBar : bottom + total <= height);
    }
}

public sealed class ComposerLayoutTests
{
    /// <summary>The field's edges are the transcript text's, whoever supplies the margin.</summary>
    [Theory]
    [InlineData(1200, 24, 760)]
    [InlineData(820, 24, 760)]
    [InlineData(700, 24, 760)]
    [InlineData(1200, 0, double.PositiveInfinity)]
    [InlineData(600, 0, double.PositiveInfinity)]
    public void TheFieldLinesUpWithTheTranscript(double pane, double margin, double max)
    {
        const double text = 760;
        var width = Math.Min(max, pane - 2 * margin);
        var (left, right) = ComposerLayout.Padding(width, margin, max, text);
        var origin = (pane - width) / 2;
        var (column, gutter) = TranscriptLayout.Column(pane, text + 2 * TranscriptLayout.SidePadding);
        var textLeft = (pane - column) / 2 + TranscriptLayout.SidePadding;
        var textRight = (pane + column) / 2 - gutter;
        Assert.Equal(textLeft, origin + left, 0.5);
        // Within the scroll bar's gutter once the host is at its widest.
        Assert.InRange(origin + width - right - textRight, -0.5, width >= max ? TranscriptLayout.ScrollBarGutter : 0.5);
    }

    [Fact]
    public void OptionsWrapInsteadOfRunningOffThePage()
    {
        var items = new (double, double)[] { (100, 28), (120, 28), (0, 0), (150, 28) };
        var (slots, _, height) = FlowLayout.Arrange(items, 240, 4, 4);
        Assert.Equal(0, slots[0].Y);
        Assert.Equal(0, slots[1].Y);
        Assert.Equal((0d, 32d), (slots[3].X, slots[3].Y));
        Assert.Equal(60, height);
    }
}

/// <summary>The New Session page's first message is the sessions' composer.</summary>
public sealed class NewSessionComposerTests
{
    private const string Secret = "fake-environment-value";

    private sealed class FakeApi : IProjectEnvironmentApi
    {
        public int Creates, Exports;
        public Exception? CreateFailure;
        public Task<IReadOnlyList<EnvironmentProject>> ListAsync(CancellationToken ct = default) =>
            Task.FromResult<IReadOnlyList<EnvironmentProject>>([new EnvironmentProject("prj_old", "Old Shop")]);
        public Task<CreatedEnvironment> CreateAsync(string name, IReadOnlySet<EnvironmentService> services, CancellationToken ct = default)
        {
            Creates++;
            if (CreateFailure is { } failure) return Task.FromException<CreatedEnvironment>(failure);
            return Task.FromResult(new CreatedEnvironment(new EnvironmentProject("prj_new", name),
                new[] { new LocalEnvMergeVariable("D1V_PAI_API_KEY", Secret), new LocalEnvMergeVariable("D1V_PROJECT_ID", "prj_new") }.ToValueList()));
        }
        public Task<string> ExportAsync(string projectId, CancellationToken ct = default)
        {
            Exports++;
            return Task.FromResult($"D1V_PAI_API_KEY={Secret}\n");
        }
    }

    private sealed class FakeFiles : IEnvFileStore
    {
        public readonly Dictionary<string, List<string>> Keys = [];
        public readonly List<LocalEnvMergeMode> Merges = [];
        public Task<LocalEnvStatus> StatusAsync(string folder) => Task.FromResult(Keys.TryGetValue(folder, out var keys)
            ? new LocalEnvStatus(true, keys.Contains("D1V_PROJECT_ID") ? "prj_new" : null, keys.Contains("D1V_PAI_API_KEY"), keys.ToValueList())
            : new LocalEnvStatus(false));
        public Task<LocalEnvMergeResult> MergeAsync(string folder, ValueList<LocalEnvMergeVariable> variables, LocalEnvMergeMode mode)
        {
            Merges.Add(mode);
            if (!Keys.TryGetValue(folder, out var keys)) Keys[folder] = keys = [];
            keys.AddRange(variables.Select(v => v.Key));
            return Task.FromResult(new LocalEnvMergeResult(variables.Select(v => v.Key).ToValueList(), ValueList<string>.Empty, ValueList<string>.Empty));
        }
    }

    private static (NewSessionModel, ComposerSessionState) Page(SideFixture f, ComposerCenter center, FakeApi? api = null, FakeFiles? files = null,
        bool cloud = true)
    {
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), cloudAvailable: cloud, isOnline: true,
            environments: api ?? new FakeApi(), envFiles: files ?? new FakeFiles());
        var composer = center.DraftState(f.Store, model);
        model.AttachComposer(composer);
        return (model, composer);
    }

    [Fact]
    public Task SendAsksForTheCreateDialogThenStartsInTheNewEnvironment() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var (api, files) = (new FakeApi(), new FakeFiles());
        var (model, composer) = Page(f, new ComposerCenter(), api, files);
        await model.SelectFolderAsync(DemoFiles.Docs);
        composer.TypeText("Explain the layout");
        Assert.Equal(SessionEnvironmentKind.CreateNew, model.EnvironmentChoice);
        Assert.True(model.CanStart, model.Blocker?.Message);
        Assert.Null(await model.StartAsync());
        Assert.Equal(SendStep.NeedsCreate, (await model.SendAsync()).Step);
        Assert.Equal(0, api.Creates);

        var outcome = await model.Environment.CreateAsync("docs", new HashSet<EnvironmentService>(EnvironmentServices.All), thenStart: true);
        var result = await model.ContinueAsync(outcome);
        Assert.Equal(SendStep.Started, result.Step);
        Assert.Equal(LocalEnvMergeMode.Fill, Assert.Single(files.Merges));
        Assert.True(composer.IsEmpty);
    });

    [Fact]
    public Task AnExistingEnvFileIsOnlyWrittenAfterTheMergeChoice() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var (api, files) = (new FakeApi(), new FakeFiles());
        files.Keys[DemoFiles.Docs] = ["OTHER"];
        var (model, composer) = Page(f, new ComposerCenter(), api, files);
        await model.SelectFolderAsync(DemoFiles.Docs);
        composer.TypeText("Explain the layout");

        // Picked for a folder without its own environment: only noted, with the isolation warning.
        var project = new EnvironmentProject("prj_old", "Old Shop");
        await model.Environment.PickProjectAsync(project);
        Assert.Equal(project, model.Environment.IsolationWarning);
        Assert.Equal(0, api.Exports);

        Assert.Equal(SendStep.Nothing, (await model.SendAsync()).Step);
        var pending = model.Environment.PendingMerge!;
        Assert.DoesNotContain(Secret, pending.ToString());
        Assert.Empty(files.Merges);
        var result = await model.ContinueAsync(await model.Environment.MergeAsync(LocalEnvMergeMode.Fill));
        Assert.Equal(SendStep.Started, result.Step);
    });

    [Fact]
    public Task AFailedCreationKeepsTheDraftAndOffersRetry() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var api = new FakeApi { CreateFailure = new InvalidOperationException("no") };
        var (model, composer) = Page(f, new ComposerCenter(), api);
        await model.SelectFolderAsync(DemoFiles.Docs);
        composer.TypeText("Explain the layout");
        var outcome = await model.Environment.CreateAsync("docs", new HashSet<EnvironmentService>(EnvironmentServices.All), thenStart: true);
        Assert.Equal(SendStep.Nothing, (await model.ContinueAsync(outcome)).Step);
        Assert.NotNull(model.Environment.Error);
        Assert.True(model.Environment.CanRetry);
        Assert.Equal("Explain the layout", composer.Exported.Text);
    });

    [Fact]
    public Task SignedOutNothingOfTheCloudIsChosenOrSelectable() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var (model, composer) = Page(f, new ComposerCenter(), cloud: false);
        await model.SelectFolderAsync(DemoFiles.Docs);
        composer.TypeText("Explain the layout");
        Assert.Equal(SessionEnvironmentKind.None, model.EnvironmentChoice);
        Assert.False(model.ChooseEnvironment(SessionEnvironmentChoice.CreateNew));
        Assert.False(model.Environment.CanCreateOrChoose);

        model.SetAccount(signedIn: true, cloudAvailable: true);
        Assert.Equal(SessionEnvironmentKind.CreateNew, model.EnvironmentChoice);
        model.SetAccount(signedIn: false, cloudAvailable: false);
        Assert.Equal(SessionEnvironmentKind.None, model.EnvironmentChoice);
        Assert.Equal(SendStep.Started, (await model.SendAsync()).Step);
    });

    [Fact]
    public Task TheDraftAndItsFolderSurviveLeavingThePage() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var center = new ComposerCenter();
        var (first, composer) = Page(f, center);
        await first.SelectFolderAsync(DemoFiles.Docs);
        composer.TypeText("Explain the layout");

        var (second, again) = Page(f, center);
        Assert.Same(composer, again);
        Assert.Equal("Explain the layout", second.Text);
        await second.PrepareAsync();
        Assert.Equal(DemoFiles.Docs, second.Folder);
    });

    [Fact]
    public Task EnterStartsAndTheFieldIsCleared() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var files = new FakeFiles();
        files.Keys[DemoFiles.Shop] = ["D1V_PAI_API_KEY"];
        var (model, composer) = Page(f, new ComposerCenter(), files: files);
        await model.SelectFolderAsync(DemoFiles.Shop);
        Assert.Equal(NewSessionBlocker.EmptyText, model.Blocker);
        var submitted = 0;
        model.SubmitRequested += () => submitted++;
        composer.TypeText("Add a gift message field");
        Assert.Equal(ComposerKeyOutcome.Handled, ComposerKeyRouter.Handle(composer, ComposerViewKey.Enter, false, false, false, false));
        Assert.Equal(1, submitted);
        Assert.NotNull(await model.StartAsync());
        Assert.True(composer.IsEmpty);
    });

    [Fact]
    public Task AnUnconfirmedFolderIsNotSearched() => SideFixture.OnUi(async ui =>
    {
        using var f = await SideFixture.StartAsync(ui);
        var model = new NewSessionModel(f.Store, f.Settings, DemoFiles.Create(), true, true, fromOutside: true);
        var composer = new ComposerCenter().DraftState(f.Store, model);
        model.Request(DemoFiles.Shop);
        await model.PrepareAsync();
        Assert.Null(composer.Cwd);
        await model.ConfirmFolderAsync();
        Assert.Equal(DemoFiles.Shop, composer.Cwd);
    });
}

public sealed class ComposerRoundTwoTests
{
    [Fact]
    public void EveryCommandHasItsOwnIcon()
    {
        var glyphs = ComposerBuiltins.All.Select(b => ComposerIcons.Menu(b.SystemImage())).ToList();
        Assert.Equal(glyphs.Count, glyphs.Distinct().Count());
        Assert.DoesNotContain("\uE943", glyphs);
        Assert.Null(ComposerIcons.Preset(LocalPermissionPreset.Ask));
    }

    [Fact]
    public void OnlyTheMostPressingNotesShow()
    {
        var info = new PageNote(NoteKind.Info, "found");
        var warning = new PageNote(NoteKind.Warning, "shared");
        var error = new PageNote(NoteKind.Error, "failed");
        Assert.Equal([error, warning], PageNotes.Pick([info, warning, error, new PageNote(NoteKind.Warning, "other")]));
        Assert.Equal([info], PageNotes.Pick([info, new PageNote(NoteKind.Info, "git")]));
    }
}
