using D1V.Core.Options;
using D1V.Core.Client;
using D1V.Core.Composer;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;

namespace D1V.Core.Tests;

/// <summary>
/// A store stand-in for the composer: sessions like the demo daemon's, a small file tree,
/// two custom commands, and a record of every call. Every call completes synchronously, so the
/// composer's background work has finished when the call that started it returns.
/// </summary>
internal sealed class FakeComposerHost : IComposerHost
{
    public const string Docs = "ses_docs";
    public const string Emails = "ses_emails";
    public const string Release = "ses_release";
    public const string DocsFolder = "/Users/avery/code/docs-site";
    public const string Shop = "/Users/avery/code/bloom-shop";
    public const string SideAnswer = "SQLite keeps the session log in one file.";

    public static string Expanded(string arguments) =>
        $"Review the uncommitted changes in {arguments}. List bugs first, then style issues, with file and line.";

    public static readonly string[] Files =
    [
        "docs/", "src/", "tests/", "README.md", "package.json",
        "src/lib/", "src/routes/", "src/lib/components/", "src/lib/payments/",
        "src/lib/payments/intent.ts", "src/lib/payments/parser.ts", "src/routes/index.ts",
    ];

    private int _next;

    public FakeComposerHost()
    {
        Add(new LocalSessionInfo
        {
            Id = Docs, Title = "Fix docs links", Cwd = DocsFolder, State = LocalSessionState.Idle, Model = "d1v-coder",
            Preset = LocalPermissionPreset.AcceptEdits, Effort = LocalEffort.Medium, UpdatedAt = 5,
        });
        Add(new LocalSessionInfo { Id = Emails, Title = "Order emails", Cwd = Shop, State = LocalSessionState.Idle, Model = "d1v-coder", UpdatedAt = 4 });
        Add(new LocalSessionInfo { Id = Release, Title = "Release checklist", Cwd = Shop, State = LocalSessionState.Running, Model = "d1v-coder", UpdatedAt = 3 });
        Add(new LocalSessionInfo { Id = "ses_checkout", Title = "Checkout flow", Cwd = DocsFolder, State = LocalSessionState.Idle, Model = "d1v-coder", UpdatedAt = 2 });
        Messages[Docs] = ["Fix the broken links in the docs and tell me what's left."];
        Replies[Docs] = "Fixed 4 links; 2 point to pages that do not exist yet.";
    }

    public readonly Dictionary<string, LocalSessionInfo> All = new(StringComparer.Ordinal);
    public readonly Dictionary<string, List<string>> Messages = new(StringComparer.Ordinal);
    public readonly Dictionary<string, string> Replies = new(StringComparer.Ordinal);
    public readonly Dictionary<string, List<LocalTranscriptItem>> Items = new(StringComparer.Ordinal);
    public readonly List<LocalSessionsSendParams> Sends = [];
    public readonly List<LocalFilesSearchParams> Searches = [];
    public readonly List<string> Calls = [];
    public readonly List<LocalModelChoice> Remembered = [];

    public LocalConnectionState Connection { get; set; } = LocalConnectionState.Connected("1.0.0");
    public LocalModelsListResult? Catalog { get; set; } = DefaultCatalog;
    public bool BypassAccepted { get; set; }
    public ValueList<LocalCustomCommand> Commands { get; set; } =
    [
        new("review", "Review the uncommitted changes", "[path]", LocalCommandSource.Project),
        new("release:notes", "Draft release notes", null, LocalCommandSource.Project),
    ];
    public Exception? SendError { get; set; }
    public Exception? SideError { get; set; }
    public HashSet<string> RunningTurns { get; } = [];

    public static readonly LocalModelsListResult DefaultCatalog = new(
    [
        new LocalModelProvider { Id = null, Name = "D1V PAI", Models = [new("d1v-coder", "d1v-coder", true)] },
        new LocalModelProvider { Id = "openrouter", Name = "OpenRouter", Models = [new("qwen/qwen3-coder", "Qwen3 Coder"), new("openai/gpt-5.1", "GPT-5.1", true)] },
        new LocalModelProvider { Id = "anthropic", Name = "Anthropic", Available = false, Reason = "No API key", Models = [new("claude-sonnet-4-5", "Claude Sonnet 4.5", true)] },
    ], new LocalModelDefault(null, "d1v-coder"));

    public void Add(LocalSessionInfo session) => All[session.Id] = session;

    public IReadOnlyList<LocalSessionInfo> Sessions =>
        All.Values.Where(s => s.SideOf is null && s.State != LocalSessionState.Archived).OrderByDescending(s => s.UpdatedAt).ToList();

    public LocalSessionInfo? Session(string sessionId) => All.GetValueOrDefault(sessionId);
    public IReadOnlyList<string> UserMessages(string sessionId) => Messages.TryGetValue(sessionId, out var list) ? list : [];
    public string? LastAssistantText(string sessionId) => Replies.GetValueOrDefault(sessionId);
    public IReadOnlyList<LocalTranscriptItem> TranscriptItems(string sessionId) => Items.TryGetValue(sessionId, out var list) ? list : [];
    public bool RunningTurn(string sessionId) => RunningTurns.Contains(sessionId);
    public LocalModelsListResult? ModelCatalog(string cwd) => Catalog;

    public Task SendMessageAsync(LocalSessionsSendParams message, CancellationToken cancellationToken = default)
    {
        if (SendError is { } error) return Task.FromException(error);
        Sends.Add(message);
        if (!Messages.TryGetValue(message.SessionId, out var list)) Messages[message.SessionId] = list = [];
        list.Add(message.Text);
        return Task.CompletedTask;
    }

    public Task<LocalFilesSearchResult> SearchFilesAsync(string cwd, string query, int limit = 50, CancellationToken cancellationToken = default)
    {
        Searches.Add(new LocalFilesSearchParams(cwd, query, limit));
        IEnumerable<string> found;
        if (query.Length == 0 || query.EndsWith('/'))
        {
            found = Files.Where(p => p.StartsWith(query, StringComparison.Ordinal) && p != query
                && !p[query.Length..].TrimEnd('/').Contains('/'));
        }
        else
        {
            found = Files.Where(p => !p.EndsWith('/') && PathText.LastComponent(p).Contains(query, StringComparison.OrdinalIgnoreCase));
        }
        // Folders first, as the daemon lists them.
        var hits = found.OrderBy(p => p.EndsWith('/') ? 0 : 1)
            .Select(p => new LocalFileHit(p, p.EndsWith('/') ? LocalFileHitKind.Dir : LocalFileHitKind.File)).ToValueList();
        return Task.FromResult(new LocalFilesSearchResult(hits));
    }

    public Task<ValueList<LocalCustomCommand>> ListCommandsAsync(string cwd, CancellationToken cancellationToken = default)
    {
        Calls.Add("commands.list:" + cwd);
        return Task.FromResult(Commands);
    }

    public Task<string> ExpandCommandAsync(string cwd, string name, string arguments, CancellationToken cancellationToken = default)
    {
        Calls.Add($"commands.expand:{name}:{arguments}");
        return name switch
        {
            "review" => Task.FromResult(Expanded(arguments)),
            "release:notes" => Task.FromResult("Draft release notes for the changes since the last tag."),
            _ => Task.FromException<string>(new InvalidOperationException("no such command")),
        };
    }

    public Task<LocalSessionInfo> ForkSessionAsync(string sessionId, CancellationToken cancellationToken = default)
    {
        Calls.Add("fork:" + sessionId);
        var source = All[sessionId];
        var fork = source with { Id = "ses_fork" + ++_next, ForkedFrom = sessionId };
        Add(fork);
        return Task.FromResult(fork);
    }

    public Task<LocalSessionInfo> AskSideAsync(string sessionId, string question, CancellationToken cancellationToken = default)
    {
        if (SideError is { } error) return Task.FromException<LocalSessionInfo>(error);
        Calls.Add($"side:{sessionId}:{question}");
        var side = All[sessionId] with { Id = "ses_side" + ++_next, Title = question, SideOf = sessionId, Preset = LocalPermissionPreset.ReadOnly };
        Add(side);
        Replies[side.Id] = SideAnswer;
        return Task.FromResult(side);
    }

    public Task<LocalSessionInfo> StartSubtaskAsync(LocalSessionInfo parent, string prompt, CancellationToken cancellationToken = default)
    {
        var session = parent with { Id = "ses_sub" + ++_next, Title = prompt, ReportTo = parent.Id };
        Add(session);
        Sends.Add(new LocalSessionsSendParams(session.Id, prompt));
        return Task.FromResult(session);
    }

    public Task SetPlanningAsync(string sessionId, bool plan)
    {
        Calls.Add($"plan:{sessionId}:{plan}");
        All[sessionId] = All[sessionId] with { Plan = plan };
        return Task.CompletedTask;
    }

    public Task CompactSessionAsync(string sessionId, CancellationToken cancellationToken = default)
    {
        Calls.Add("compact:" + sessionId);
        return Task.CompletedTask;
    }

    public void Rename(string sessionId, string title)
    {
        Calls.Add($"rename:{sessionId}:{title}");
        All[sessionId] = All[sessionId] with { Title = title };
    }

    public void Interrupt(string sessionId)
    {
        Calls.Add("interrupt:" + sessionId);
        All[sessionId] = All[sessionId] with { State = LocalSessionState.Idle };
    }

    public void Archive(string sessionId)
    {
        Calls.Add("archive:" + sessionId);
        All[sessionId] = All[sessionId] with { State = LocalSessionState.Archived };
    }

    public void SetModel(string sessionId, LocalModelChoice choice) =>
        All[sessionId] = All[sessionId] with { Provider = choice.Provider, Model = choice.Model, Effort = choice.Effort };

    public void SetPreset(string sessionId, LocalPermissionPreset preset) => All[sessionId] = All[sessionId] with { Preset = preset };

    public void RememberModelChoice(LocalModelChoice choice) => Remembered.Add(choice);
}

/// <summary>The New Session page's side of the draft composer.</summary>
internal sealed class FakeDraftHost : IComposerDraftHost
{
    public string? ComposerFolder { get; set; } = FakeComposerHost.Shop;
    public LocalModelsListResult? ComposerCatalog { get; set; } = FakeComposerHost.DefaultCatalog;
    public LocalModelChoice? ComposerChoice { get; set; } = new(null, "d1v-coder", LocalEffort.Medium);
    public LocalPermissionPreset ComposerPreset { get; set; } = LocalPermissionPreset.Ask;
    public int Submits { get; private set; }
    public int Changes { get; private set; }
    public bool ComposerPlan { get; set; }
    public List<string> DroppedFolders { get; } = [];

    public void ComposerPick(LocalModelChoice choice) => ComposerChoice = choice;
    public void ComposerPick(LocalPermissionPreset preset) => ComposerPreset = preset;
    public void ComposerCyclePreset() => ComposerPreset = ComposerPreset.Next(bypassAllowed: false);
    public void ComposerDraftChanged(ComposerSessionState state) => Changes++;
    public void ComposerSubmit() => Submits++;
    public void ComposerDroppedFolder(string path) => DroppedFolders.Add(path);
}

/// <summary>The keys a test presses in a composer, as the view would report them.</summary>
internal static class ComposerKeys
{
    public static ComposerCenter Center() => new() { SearchDebounce = TimeSpan.Zero, NoticeDuration = TimeSpan.FromHours(1) };

    public static void Press(this ComposerSessionState state, ComposerKey key, int times = 1)
    {
        for (var i = 0; i < times; i++) state.HandleKey(key);
    }

    public static void Backspace(this ComposerSessionState state, int times = 1)
    {
        for (var i = 0; i < times; i++) state.DeleteBackward();
    }

    /// <summary>Types <paramref name="text"/> one character at a time, as a keyboard does.</summary>
    public static void Type(this ComposerSessionState state, string text)
    {
        var characters = System.Globalization.StringInfo.GetTextElementEnumerator(text);
        while (characters.MoveNext()) state.TypeText(characters.GetTextElement());
    }

    /// <summary>Moves the menu's highlight with Down until it is on <paramref name="title"/>.</summary>
    public static void Highlight(this ComposerSessionState state, string title)
    {
        for (var i = 0; i <= (state.Menu?.Items.Count ?? 0); i++)
        {
            if (state.Menu?.SelectedItem?.Title == title) return;
            state.HandleKey(ComposerKey.Down);
        }
        Assert.Fail($"no row {title} in [{string.Join(", ", state.Menu?.Items.Select(r => r.Title) ?? [])}]");
    }

    /// <summary>Types a <c>/</c> command and accepts its row with Return.</summary>
    public static void RunFromMenu(this ComposerSessionState state, string name)
    {
        Assert.Equal("", state.Text.String);
        state.Type("/" + name);
        Assert.Equal("/" + name, state.Menu?.SelectedItem?.Title);
        state.HandleKey(ComposerKey.Submit);
    }
}
