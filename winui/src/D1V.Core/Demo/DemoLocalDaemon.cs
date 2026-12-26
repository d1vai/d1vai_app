using System.Globalization;
using System.Threading.Channels;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Transport;

namespace D1V.Core.Demo;

/// <summary>
/// A scripted stand-in for the local daemon <c>d1vd</c>, for demo mode and tests (port of
/// Demo+LocalAgent.swift).
/// </summary>
/// <remarks>
/// Speaks the real wire protocol over <see cref="ScriptedLocalTransport"/>: answers every client →
/// daemon method, replays events on <c>events.subscribe</c>, and pushes notifications. The scenario
/// has five sessions in three project folders (one with an <c>explore#2</c> subagent, a pending
/// approval and a nested child session; one finished with a recap; one interrupted), six tasks of
/// mixed kinds and states whose CPU, memory and output tick every two seconds, and a scripted agent
/// that answers messages and approvals with streamed text. New sessions start with a placeholder
/// title that is replaced by a quick heuristic one, then by a generated one with an emoji,
/// <c>titleDelay</c> later. All state is guarded by one lock and changed by one serial work queue,
/// like the Swift version's dispatch queue.
/// </remarks>
public sealed partial class DemoLocalDaemon : IDisposable
{
    public const string CheckoutSession = "ses_checkout";
    public const string DocsSession = "ses_docs";
    /// <summary>Started by the checkout session to map payment code; nested under it in the sidebar.</summary>
    public const string ExploreSession = "ses_explore";
    public const string ReleaseSession = "ses_release";
    public const string EmailsSession = "ses_emails";
    /// <summary>Title of a session nobody has named yet.</summary>
    public const string PlaceholderTitle = "New session";

    private readonly object _gate = new();
    private readonly Channel<Action> _work = Channel.CreateUnbounded<Action>(new UnboundedChannelOptions { SingleReader = true });
    private readonly List<LocalSessionInfo> _sessions = [];
    private readonly Dictionary<string, List<LocalEvent>> _events = new(StringComparer.Ordinal);
    private readonly List<LocalTaskInfo> _tasks = [];
    private readonly Dictionary<string, string> _outputs = new(StringComparer.Ordinal);
    private readonly List<ScriptedLocalTransport> _connections = [];
    private int _opened;
    private Timer? _timer;
    private int _tick;
    private int _counter = 100;
    /// <summary>Bumped whenever a session's titles are scheduled, so an older schedule gives way to a newer one.</summary>
    private readonly Dictionary<string, int> _titleGenerations = new(StringComparer.Ordinal);
    /// <summary>The <c>.env</c> of each folder: bloom-shop is bound to the Bloom Florist environment, bloom-docs has a <c>.env</c> without one, other folders have none.</summary>
    private readonly Dictionary<string, Dictionary<string, string>> _envFiles = new(StringComparer.Ordinal);
    /// <summary>The account's default environment (<c>account.*</c>); only whether a key was given is kept.</summary>
    private LocalDefaultEnv? _defaultEnv;
    /// <summary>Every request received, in order (method and the whole frame), for tests.</summary>
    private readonly List<(string Method, string Frame)> _received = [];
    private readonly TimeSpan _stepDelay;
    private readonly TimeSpan? _tickInterval;
    private readonly TimeSpan _titleDelay;
    /// <summary>Messages sent with <c>queue</c> while a session's turn runs, waiting for it to end (<c>inbox.*</c>).</summary>
    private readonly Dictionary<string, List<LocalInboxEntry>> _inbox = new(StringComparer.Ordinal);
    /// <summary>False plays a daemon that predates the inbox methods: they answer <c>method_not_found</c> and every message is answered at once, as before.</summary>
    private readonly bool _supportsInbox;
    /// <summary>Methods this daemon plays without: they answer <c>method_not_found</c> and are left out of <c>hello</c>'s list.</summary>
    private readonly HashSet<string> _without = new(StringComparer.Ordinal);
    /// <summary>False plays a daemon that predates planning: it ignores <c>plan</c>.</summary>
    private readonly bool _supportsPlanning;
    /// <summary>Whether <c>hello</c> lists the methods (d1vd does since the field was added).</summary>
    private readonly bool _listsMethods;

    private string? _connectingBrowser;
    private readonly List<string> _connectedBrowsers = [];

    private LocalBrowserStatus BrowserStatus() => new(
        new[] { ("chrome", "Google Chrome"), ("edge", "Microsoft Edge") }
            .Select(b => new LocalBrowser(b.Item1, b.Item2, true, _connectedBrowsers.Contains(b.Item2))).ToValueList(),
        _connectedBrowsers.ToArray(), null, @"C:\Program Files\D1V\chrome-extension");

    /// <summary>Every method the demo daemon answers, sorted, as a real daemon lists them in <c>hello</c>.</summary>
    public static readonly IReadOnlyList<string> HandledMethods = new[]
    {
        LocalMethod.Hello, LocalMethod.SessionsList, LocalMethod.SessionsGet, LocalMethod.SessionsCreate, LocalMethod.SessionsSend,
        LocalMethod.InboxList, LocalMethod.InboxCancel, LocalMethod.InboxPromote, LocalMethod.SessionsInterrupt, LocalMethod.SessionsArchive,
        LocalMethod.SessionsUpdate, LocalMethod.EventsSubscribe, LocalMethod.EventsList, LocalMethod.ApprovalsRespond, LocalMethod.ChromeStatus, LocalMethod.ChromeConnect, LocalMethod.TasksList,
        LocalMethod.TasksGet, LocalMethod.TasksStop, LocalMethod.TasksStopSession, LocalMethod.TasksRestart, LocalMethod.TasksTail,
        LocalMethod.TasksPin, LocalMethod.GrantsList, LocalMethod.GrantsRevoke, LocalMethod.ProvidersRegister, LocalMethod.ModelsList,
        LocalMethod.EnvStatus, LocalMethod.EnvMerge, LocalMethod.AccountStatus, LocalMethod.AccountSetDefaultEnv,
        LocalMethod.AccountClearDefaultEnv, LocalMethod.FilesSearch, LocalMethod.CommandsList, LocalMethod.CommandsExpand,
        LocalMethod.SessionsFork, LocalMethod.SessionsSide, LocalMethod.SessionsRewind, LocalMethod.SessionsCompact,
        LocalMethod.SessionsRewindPreview, LocalMethod.SessionsImportScan, LocalMethod.SessionsImport, LocalMethod.SchedulesList,
        LocalMethod.SchedulesSave, LocalMethod.SchedulesDelete, LocalMethod.SchedulesRun,
    }.Order(StringComparer.Ordinal).ToArray();

    /// <summary>
    /// <paramref name="stepDelay"/> paces the scripted agent (default 0.35 s); <paramref name="tickInterval"/>
    /// null turns resource ticks off (tests); <paramref name="titleDelay"/> is how long a generated title takes (default 1.5 s).
    /// </summary>
    /// <param name="codeRoot">The folder the demo projects live in: <c>/Users/avery/code</c> by default (tests), <c>C:\Users\avery\code</c> in the Windows app's demo mode.</param>
    /// <param name="listsMethods">Whether <c>hello</c> carries <c>methods</c>; by default only a daemon with the inbox methods does (one without them predates the list too).</param>
    /// <param name="withoutMethods">Methods to play without, besides the inbox ones when <paramref name="supportsInbox"/> is false.</param>
    public DemoLocalDaemon(TimeSpan? stepDelay = null, TimeSpan? tickInterval = null, TimeSpan? titleDelay = null, bool supportsInbox = true,
        string? codeRoot = null, bool? listsMethods = null, IEnumerable<string>? withoutMethods = null, bool supportsPlanning = true)
    {
        _supportsPlanning = supportsPlanning;
        _codeRoot = codeRoot ?? DefaultCodeRoot;
        _stepDelay = stepDelay ?? TimeSpan.FromSeconds(0.35);
        _tickInterval = tickInterval;
        _titleDelay = titleDelay ?? TimeSpan.FromSeconds(1.5);
        _supportsInbox = supportsInbox;
        _listsMethods = listsMethods ?? supportsInbox;
        if (!supportsInbox) _without.UnionWith([LocalMethod.InboxList, LocalMethod.InboxCancel, LocalMethod.InboxPromote]);
        if (withoutMethods is not null) _without.UnionWith(withoutMethods);
        _without.Remove(LocalMethod.Hello);
        Seed(Now());
        _ = Task.Run(RunQueueAsync);
    }

    /// <summary>The demo daemon of demo mode, with resource ticks every two seconds.</summary>
    public static DemoLocalDaemon CreateForDemoMode(string? codeRoot = null) => new(tickInterval: TimeSpan.FromSeconds(2), codeRoot: codeRoot);

    /// <summary>Where the demo projects live unless the host says otherwise.</summary>
    public const string DefaultCodeRoot = "/Users/avery/code";

    private readonly string _codeRoot;

    /// <summary>A path under the demo code root, with the root's separator.</summary>
    public string DemoPath(params string[] parts)
    {
        var separator = _codeRoot.Contains('\\') ? '\\' : '/';
        return string.Join(separator, new[] { _codeRoot.TrimEnd('/', '\\') }.Concat(parts));
    }

    /// <summary>How many connections clients have opened so far (a reconnect adds one).</summary>
    public int OpenedConnectionCount { get { lock (_gate) return _opened; } }

    /// <summary>A new connection, as if the app had connected to the pipe.</summary>
    public ScriptedLocalTransport Connect()
    {
        var transport = new ScriptedLocalTransport((line, t) => { lock (_gate) return Handle(line); });
        transport.OnClose = () => Async(() => _connections.Remove(transport));
        lock (_gate)
        {
            _connections.Add(transport);
            _opened++;
            StartTicking();
        }
        return transport;
    }

    /// <summary>Drops every connection, like a daemon restart; clients reconnect.</summary>
    public void DropConnections()
    {
        ScriptedLocalTransport[] dropped;
        lock (_gate)
        {
            dropped = _connections.ToArray();
            _connections.Clear();
        }
        foreach (var transport in dropped) transport.Disconnect();
    }

    // MARK: Scripted turns for tests (soak and reconnect checks drive the daemon step by step)

    /// <summary>Appends <paramref name="body"/> to a session's log and broadcasts it, as the daemon does.</summary>
    public void EmitForTests(string sessionId, LocalEventBody body) => Async(() => Emit(sessionId, body));

    /// <summary>Broadcasts a <c>stream.delta</c> of the main agent.</summary>
    public void DeltaForTests(string sessionId, string turnId, string text, LocalStreamChannel channel = LocalStreamChannel.Text) =>
        Async(() => Broadcast(LocalNotificationMethod.StreamDelta, new LocalStreamDelta(sessionId, turnId, text, channel)));

    /// <summary>Sets a session's state and broadcasts the change.</summary>
    public void SetStateForTests(string sessionId, LocalSessionState state) => Async(() => SetState(sessionId, state));

    /// <summary>
    /// The daemon killed mid-turn and started again: every connection drops, and the session comes
    /// back stopped (<paramref name="state"/>) with no <c>turn_finished</c> for the turn that ran.
    /// </summary>
    public void RestartMidTurnForTests(string sessionId, LocalSessionState state = LocalSessionState.Interrupted)
    {
        lock (_gate)
        {
            if (IndexOf(sessionId) is { } index) _sessions[index] = _sessions[index] with { State = state, UpdatedAt = Now() };
        }
        DropConnections();
    }

    /// <summary>The params of every <paramref name="method"/> request received so far, oldest first.</summary>
    public IReadOnlyList<P> ReceivedParams<P>(string method) where P : IWire<P>
    {
        string[] frames;
        lock (_gate) frames = _received.Where(r => r.Method == method).Select(r => r.Frame).ToArray();
        var result = new List<P>();
        foreach (var frame in frames)
        {
            try { result.Add(LocalFrameReader.Params<P>(frame)); }
            catch (Exception) { }
        }
        return result;
    }

    public void Dispose()
    {
        _timer?.Dispose();
        _work.Writer.TryComplete();
    }

    internal static long Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    // MARK: Work queue

    private async Task RunQueueAsync()
    {
        await foreach (var action in _work.Reader.ReadAllAsync().ConfigureAwait(false))
        {
            lock (_gate)
            {
                try { action(); }
                catch (Exception) { }
            }
        }
    }

    private void Async(Action action) => _work.Writer.TryWrite(action);

    private void After(TimeSpan delay, Action action)
    {
        if (delay <= TimeSpan.Zero) { Async(action); return; }
        _ = Task.Delay(delay).ContinueWith(_ => Async(action), TaskScheduler.Default);
    }

    /// <summary>Plays steps one after another, <c>stepDelay</c> apart.</summary>
    private void Play(List<Action> steps) => _ = PlayAsync(steps);

    private async Task PlayAsync(List<Action> steps)
    {
        for (var i = 0; i < steps.Count; i++)
        {
            if (i > 0) await Task.Delay(_stepDelay).ConfigureAwait(false);
            Async(steps[i]);
        }
    }

    // MARK: Scenario

    private sealed record Draft(long At, LocalEventBody Body, ValueList<string>? AgentPath = null);

    /// <summary>Numbers drafts from seq 1.</summary>
    private static List<LocalEvent> Number(IEnumerable<Draft> drafts, string sessionId) =>
        drafts.Select((d, i) => new LocalEvent(sessionId, i + 1, d.At, d.AgentPath ?? LocalEvent.MainPath, d.Body)).ToList();

    private static JsonValue Obj(params (string Key, JsonValue Value)[] members) => JsonValue.Object(members);

    private static LocalEventBody Msg(LocalMessageSource source, string text) => new LocalEventBody.Message(source, text);

    private static LocalSessionInfo Session(string id, string title, string cwd, LocalSessionState state, LocalPermissionPreset preset, byte color,
        long createdAt, long updatedAt, string emoji, LocalTitleSource titleSource, string projectRoot, string branch, string? parentId = null,
        bool worktree = false) => new()
        {
            Id = id, Title = title, Cwd = cwd, State = state, Preset = preset, Model = "d1v-coder", Color = color, CreatedAt = createdAt,
            UpdatedAt = updatedAt, Emoji = emoji, TitleSource = titleSource, ProjectRoot = projectRoot, Branch = branch, ParentId = parentId,
            Worktree = worktree,
        };

    private static LocalTodoItem Todo(string content, LocalTodoStatus status) => new(content, status);

    private void Seed(long now)
    {
        const long minute = 60_000;
        var shop = DemoPath("bloom-shop");
        var docsRoot = DemoPath("bloom-docs");
        var cli = DemoPath("bloom-cli");
        _sessions.AddRange([
            Session(CheckoutSession, "Apple Pay in checkout", shop, LocalSessionState.Waiting, LocalPermissionPreset.Ask, 6,
                now - 42 * minute, now - 1 * minute, "🛒", LocalTitleSource.Auto, shop, "feature/apple-pay"),
            Session(DocsSession, "Fix docs links", docsRoot, LocalSessionState.Idle, LocalPermissionPreset.AcceptEdits, 1,
                now - 180 * minute, now - 25 * minute, "📝", LocalTitleSource.User, docsRoot, "main"),
            Session(ExploreSession, "Map payment intents", DemoPath("bloom-shop", ".d1v", "worktrees", "explore-2"), LocalSessionState.Idle, LocalPermissionPreset.ReadOnly, 6,
                now - 37 * minute, now - 30 * minute, "🔍", LocalTitleSource.Auto, shop, "explore-2", parentId: CheckoutSession, worktree: true),
            Session(ReleaseSession, "Speed up the release build", cli, LocalSessionState.Running, LocalPermissionPreset.AcceptEdits, 3,
                now - 300 * minute, now - 190 * minute, "⚡️", LocalTitleSource.Auto, cli, "perf/release-build"),
            Session(EmailsSession, "Order emails in Spanish", shop, LocalSessionState.Idle, LocalPermissionPreset.Ask, 9,
                now - 3_000 * minute, now - 2_880 * minute, "🌐", LocalTitleSource.Auto, shop, "main"),
        ]);

        _envFiles[shop] = new(StringComparer.Ordinal)
        {
            ["D1V_PROJECT_ID"] = "demo-1", ["D1V_PAI_API_KEY"] = "sk-demo", ["D1V_PAI_BASE_URL"] = "https://pai.d1v.ai/v1",
            ["DATABASE_URL"] = "postgres://demo", ["STRIPE_PUBLISHABLE_KEY"] = "pk_demo", ["PUBLIC_SITE_URL"] = "http://localhost:3000",
        };
        _envFiles[docsRoot] = new(StringComparer.Ordinal) { ["PUBLIC_SITE_URL"] = "http://localhost:4321", ["ALGOLIA_APP_ID"] = "demo" };

        const string a = CheckoutSession;
        ValueList<string> explore = ["main", "explore#2"];
        const string diff = """
            --- a/src/lib/components/PayButtons.svelte
            +++ b/src/lib/components/PayButtons.svelte
            @@ -1,6 +1,22 @@
             <script lang="ts">
               import { PaymentElement } from 'svelte-stripe'
            +  import { PaymentRequestButton } from 'svelte-stripe'
            +  export let paymentRequest
            -  export let compact = false
            +  export let compact = true
             </script>
            +
            +{#if paymentRequest}
            +  <PaymentRequestButton {paymentRequest} on:paymentmethod />
            +{/if}
            """;
        var u = LocalMessageSource.User;
        var checkout = new List<Draft>
        {
            new(now - 40 * minute, Msg(u, "Add Apple Pay to the checkout page and make sure the tests still pass.")),
            new(now - 40 * minute, new LocalEventBody.TurnStarted("t1")),
            new(now - 39 * minute, new LocalEventBody.Reasoning("t1", "Checkout renders a Stripe Payment Element. Apple Pay needs a payment request button and a domain association file, so I'll map the payment code first.")),
            new(now - 39 * minute, new LocalEventBody.ToolCall("t1", "c1", "read_file", Obj(("path", "src/routes/checkout/+page.svelte")))),
            new(now - 39 * minute, new LocalEventBody.ToolResult("t1", "c1", LocalToolStatus.Ok, "142 lines", null)),
            // The step list: shown once, where the turn first wrote it, and timed from its updates.
            new(now - 39 * minute, new LocalEventBody.Todo("t1", [
                Todo("Read the checkout flow", LocalTodoStatus.InProgress),
                Todo("Add the Apple Pay button", LocalTodoStatus.Pending),
                Todo("Create the payment request on the server", LocalTodoStatus.Pending),
                Todo("Run the payment tests", LocalTodoStatus.Pending),
            ])),
            new(now - 38 * minute, new LocalEventBody.ToolCall("t1", "c2", "start_task", Obj(("kind", "dev_server"), ("command", "pnpm dev")))),
            new(now - 38 * minute, new LocalEventBody.ToolResult("t1", "c2", LocalToolStatus.Ok, "Started task_dev_shop on :3000", Obj(("task_id", "task_dev_shop")))),
            // A subagent started earlier reports back as a background result.
            new(now - 38 * minute, Msg(LocalMessageSource.System, """
                <background-result task_id="task_stripe_check" agent="explore#1" status="completed">
                The shop pins `stripe@14.21.0` and `svelte-stripe@1.1.3`. Both support the **Payment Request Button**, so Apple Pay needs no dependency upgrade.

                Apple Pay on the web also needs `/.well-known/apple-developer-merchantid-domain-association`, which is not in `static/` yet.
                </background-result>
                """)),
            new(now - 37 * minute, new LocalEventBody.ToolCall("t1", "c3", "spawn_agent", Obj(("agent", "explore"), ("brief", "Map every code path that creates a payment intent.")))),
            new(now - 37 * minute, new LocalEventBody.ToolResult("t1", "c3", LocalToolStatus.Ok, "explore#2 started", Obj(("task_id", "task_explore")))),
            new(now - 36 * minute, new LocalEventBody.ToolCall("t1", "c4", "run", Obj(("command", "pnpm vitest --watch src/lib/payments"))), explore),
            new(now - 36 * minute, new LocalEventBody.ToolResult("t1", "c4", LocalToolStatus.Ok, "Started task_vitest", Obj(("task_id", "task_vitest"))), explore),
            new(now - 30 * minute, new LocalEventBody.AssistantText("t1", "Found three places that create a payment intent:\n\n1. `src/routes/checkout/+page.server.ts` (card)\n2. `src/routes/api/intent/+server.ts` (used by the mobile web flow)\n3. `src/lib/payments/subscription.ts` (gift subscriptions)\n\nOnly the first one is on the checkout page."), explore),
            new(now - 12 * minute, new LocalEventBody.Todo("t1", [
                Todo("Read the checkout flow", LocalTodoStatus.Completed),
                Todo("Add the Apple Pay button", LocalTodoStatus.InProgress),
                Todo("Create the payment request on the server", LocalTodoStatus.Pending),
                Todo("Run the payment tests", LocalTodoStatus.Pending),
            ])),
            new(now - 12 * minute, new LocalEventBody.TaskNote("task_build", "`pnpm build` succeeded in 41s.")),
            new(now - 2 * minute, new LocalEventBody.AssistantText("t1", "The checkout only uses the **card** path, so Apple Pay goes next to the Payment Element. I'll add a `PaymentRequestButton` that only shows when the browser supports it.")),
            new(now - 2 * minute, new LocalEventBody.ToolCall("t1", "c5", "edit_file", Obj(("path", "src/lib/components/PayButtons.svelte")))),
            new(now - 1 * minute, new LocalEventBody.ApprovalRequested("t1", new LocalApproval(
                "ap_1", "c5", "edit_file", "Edit PayButtons.svelte (+11 −1)", "src/lib/components/PayButtons.svelte", diff, "src/lib/**"))),
        };
        _events[a] = Number(checkout, a);

        const string b = DocsSession;
        const string docsDiff = """
            --- a/docs/guide/install.md
            +++ b/docs/guide/install.md
            @@ -12,7 +12,7 @@
             ## Requirements
            -See [the setup page](../setup.html) for Node versions.
            +See [the setup page](./setup.md) for Node versions.
            """;
        var docs = new List<Draft>
        {
            new(now - 180 * minute, Msg(u, "Set up the docs site with Astro Starlight.")),
            new(now - 150 * minute, new LocalEventBody.AssistantText("t0", "The Starlight site is set up under `docs/`.")),
            new(now - 60 * minute, new LocalEventBody.Compacted(2, "Set up Astro Starlight under docs/, with the guide and API sections.")),
            new(now - 50 * minute, Msg(u, "Fix the broken links in the docs and tell me what's left.")),
            new(now - 50 * minute, new LocalEventBody.TurnStarted("t1")),
            new(now - 49 * minute, new LocalEventBody.ToolCall("t1", "d1", "run", Obj(("command", "pnpm markdownlint docs")))),
            new(now - 48 * minute, new LocalEventBody.ToolResult("t1", "d1", LocalToolStatus.Error,
                "docs/guide/install.md:14 MD042/no-empty-links\ndocs/guide/deploy.md:3 MD025/single-title", Obj(("task_id", "task_lint")))),
            new(now - 40 * minute, new LocalEventBody.ToolCall("t1", "d2", "edit_file", Obj(("path", "docs/guide/install.md")))),
            new(now - 40 * minute, new LocalEventBody.ToolResult("t1", "d2", LocalToolStatus.Ok, "Edited docs/guide/install.md",
                Obj(("path", "docs/guide/install.md"), ("diff", docsDiff)))),
            new(now - 30 * minute, new LocalEventBody.AssistantText("t1", "Fixed six broken links in the install and deploy guides. The preview server is still running on port 4321.")),
            new(now - 25 * minute, new LocalEventBody.TurnFinished("t1", LocalTurnOutcome.Completed, new LocalWrapUp(
                "Six broken links are fixed and the preview on :4321 shows the new pages. `markdownlint` still reports two heading warnings that I did not touch.",
                "Should I fix the heading warnings too?", ["Fix the warnings", "Leave them"]),
                new LocalUsage(48_200, 3_100, 31_000))),
        };
        _events[b] = Number(docs, b);

        _events[ExploreSession] = [new LocalEvent(ExploreSession, 1, now - 37 * minute,
            Msg(LocalMessageSource.Session(a), "Map every code path that creates a payment intent."))];

        // A question answered after a run of reads and searches (shown as one collapsed step
        // group), then a turn still exploring (a live group).
        const long second = 1_000;
        var asked = now - 215 * minute;
        // A turn still running: its step group ticks.
        var started = now - 95 * second;
        var metadataError = $"error: failed to load manifest for workspace member `{DemoPath("bloom-cli", "xtask")}`\n\nCaused by:\n  failed to read `xtask/Cargo.toml`: No such file or directory (os error 2)";
        var release = new List<Draft>
        {
            new(asked, Msg(u, "What is this project?")),
            new(asked, new LocalEventBody.TurnStarted("t0")),
            new(asked + 3 * second, new LocalEventBody.Reasoning("t0", "I'll look at the top of the repository and its docs before answering.")),
            new(asked + 4 * second, new LocalEventBody.ToolCall("t0", "r1", "read", Obj(("path", ".")))),
            new(asked + 4 * second, new LocalEventBody.ToolResult("t0", "r1", LocalToolStatus.Ok, "Cargo.toml\nREADME.md\ndocs/\nsrc/\ntests/", null)),
            new(asked + 5 * second, new LocalEventBody.ToolCall("t0", "r2", "glob", Obj(("pattern", "**/*.md"), ("path", ".")))),
            new(asked + 5 * second, new LocalEventBody.ToolResult("t0", "r2", LocalToolStatus.Ok,
                "README.md\ndocs/CLOUD_FUNCTION_DESIGN.md\ndocs/CLOUD_FUNCTION_DESIGN.zh-CN.md\ndocs/RELEASE.md", null)),
            new(asked + 5 * second, new LocalEventBody.ToolCall("t0", "r3", "glob", Obj(("pattern", "src/**/*.rs")))),
            new(asked + 6 * second, new LocalEventBody.ToolResult("t0", "r3", LocalToolStatus.Ok, "src/main.rs\nsrc/deploy.rs\nsrc/functions.rs", null)),
            new(asked + 9 * second, new LocalEventBody.Reasoning("t0", "The design docs describe the product; reading the English one is enough.")),
            new(asked + 10 * second, new LocalEventBody.ToolCall("t0", "r4", "read", Obj(("path", "docs/CLOUD_FUNCTION_DESIGN.md")))),
            new(asked + 10 * second, new LocalEventBody.ToolResult("t0", "r4", LocalToolStatus.Ok,
                "# Cloud functions\n\nbloom deploys TypeScript functions to the edge with one command.\n", null)),
            new(asked + 11 * second, new LocalEventBody.ToolCall("t0", "r5", "grep", Obj(("pattern", "fn main"), ("path", "src")))),
            new(asked + 11 * second, new LocalEventBody.ToolResult("t0", "r5", LocalToolStatus.Ok, "src/main.rs:12:fn main() {", null)),
            new(asked + 12 * second, new LocalEventBody.ToolCall("t0", "r6", "shell",
                Obj(("command", "cargo metadata --no-deps --format-version 1"), ("description", "List workspace crates")))),
            new(asked + 13 * second, new LocalEventBody.ToolResult("t0", "r6", LocalToolStatus.Error, metadataError, null)),
            new(asked + 14 * second, new LocalEventBody.ToolCall("t0", "r7", "shell", Obj(("command", "ls -la && head -20 Cargo.toml")))),
            new(asked + 14 * second, new LocalEventBody.ToolResult("t0", "r7", LocalToolStatus.Ok,
                "[package]\nname = \"bloom-cli\"\nversion = \"0.9.2\"\nedition = \"2021\"", null)),
            new(asked + 18 * second, new LocalEventBody.AssistantText("t0", "**bloom-cli** is the command-line tool for Bloom: it builds TypeScript cloud functions and deploys them to the edge (`bloom deploy`). The Rust sources are in `src/`, and `docs/CLOUD_FUNCTION_DESIGN.md` explains the design.")),
            new(asked + 18 * second, new LocalEventBody.TurnFinished("t0", LocalTurnOutcome.Completed, null, new LocalUsage(22_000, 900, 12_000))),
            new(started, Msg(u, "The release build takes six minutes. Make it faster.")),
            new(started, new LocalEventBody.TurnStarted("t1")),
            new(started + 2 * second, new LocalEventBody.Reasoning("t1", "Check the release profile and where the time goes.")),
            new(started + 3 * second, new LocalEventBody.ToolCall("t1", "r8", "read", Obj(("path", "Cargo.toml")))),
            new(started + 3 * second, new LocalEventBody.ToolResult("t1", "r8", LocalToolStatus.Ok, "[profile.release]\nlto = \"fat\"\ncodegen-units = 1", null)),
            new(started + 4 * second, new LocalEventBody.ToolCall("t1", "r9", "shell", Obj(("command", "cargo build --release --timings")))),
        };
        _events[ReleaseSession] = Number(release, ReleaseSession);
        _events[EmailsSession] = [];
        for (var i = 0; i < _sessions.Count; i++)
            _sessions[i] = _sessions[i] with { LastSeq = _events.GetValueOrDefault(_sessions[i].Id)?.Count ?? 0 };

        _tasks.AddRange([
            new LocalTaskInfo
            {
                Id = "task_dev_shop", Kind = LocalTaskKind.DevServer, Title = "pnpm dev", Origin = new LocalOrigin(a, "t1"),
                Command = "pnpm dev --port 3000", Cwd = shop, State = LocalTaskState.Running, Pid = 48211,
                Ports = [3000, 24678], Cpu = 6.5, Rss = 312_000_000, Wake = LocalWake.None, Lifetime = LocalLifetime.Session,
                CreatedAt = now - 38 * minute, StartedAt = now - 38 * minute,
            },
            new LocalTaskInfo
            {
                Id = "task_vitest", Kind = LocalTaskKind.Shell, Title = "Payment tests (watch)", Origin = new LocalOrigin(a, "t1", explore),
                Command = "pnpm vitest --watch src/lib/payments", Cwd = shop, State = LocalTaskState.Running, Pid = 48390,
                Cpu = 1.2, Rss = 188_000_000, Wake = LocalWake.Origin, Lifetime = LocalLifetime.Turn,
                CreatedAt = now - 36 * minute, StartedAt = now - 36 * minute,
            },
            new LocalTaskInfo
            {
                Id = "task_explore", Kind = LocalTaskKind.Subagent, Title = "explore#2 · map payment intents", Origin = new LocalOrigin(a, "t1"),
                State = LocalTaskState.Running, Cpu = 0, Rss = 0, Wake = LocalWake.Origin, Lifetime = LocalLifetime.Turn,
                CreatedAt = now - 37 * minute, StartedAt = now - 37 * minute,
            },
            new LocalTaskInfo
            {
                Id = "task_build", Kind = LocalTaskKind.Build, Title = "pnpm build", Origin = new LocalOrigin(a, "t1"),
                Command = "pnpm build", Cwd = shop, State = LocalTaskState.Succeeded, ExitCode = 0, Pid = 48102,
                Wake = LocalWake.Origin, Lifetime = LocalLifetime.Turn,
                CreatedAt = now - 13 * minute, StartedAt = now - 13 * minute, EndedAt = now - 12 * minute,
            },
            new LocalTaskInfo
            {
                Id = "task_dev_docs", Kind = LocalTaskKind.DevServer, Title = "astro dev", Origin = new LocalOrigin(b, "t1"),
                Command = "pnpm astro dev", Cwd = docsRoot, State = LocalTaskState.Running, Pid = 47002,
                Ports = [4321], Cpu = 0.8, Rss = 146_000_000, Wake = LocalWake.None, Lifetime = LocalLifetime.Pinned,
                CreatedAt = now - 49 * minute, StartedAt = now - 49 * minute,
            },
            new LocalTaskInfo
            {
                Id = "task_lint", Kind = LocalTaskKind.Shell, Title = "markdownlint docs", Origin = new LocalOrigin(b, "t1"),
                Command = "pnpm markdownlint docs", Cwd = docsRoot, State = LocalTaskState.Failed, ExitCode = 1, Pid = 46990,
                Wake = LocalWake.Session(a), Lifetime = LocalLifetime.Turn,
                CreatedAt = now - 49 * minute, StartedAt = now - 49 * minute, EndedAt = now - 48 * minute,
            },
        ]);
        _outputs["task_dev_shop"] = "  VITE v5.4.2  ready in 812 ms\n\n  ➜  Local:   http://localhost:3000/\n  ➜  Network: use --host to expose\n";
        _outputs["task_vitest"] = $" DEV  v2.0.5 {DemoPath("bloom-shop")}\n\n ✓ src/lib/payments/intent.test.ts (6 tests) 41ms\n ✓ src/lib/payments/subscription.test.ts (4 tests) 22ms\n\n Test Files  2 passed (2)\n      Tests  10 passed (10)\n";
        _outputs["task_explore"] = "Reading src/routes/checkout/+page.server.ts\nReading src/routes/api/intent/+server.ts\nReading src/lib/payments/subscription.ts\n";
        _outputs["task_build"] = "vite v5.4.2 building SSR bundle for production...\n✓ 412 modules transformed.\n✓ built in 41.02s\n";
        _outputs["task_dev_docs"] = " astro  v4.15.1 ready in 455 ms\n\n┃ Local    http://localhost:4321/\n";
        _outputs["task_lint"] = "docs/guide/install.md:14 MD042/no-empty-links No empty links\ndocs/guide/deploy.md:3 MD025/single-title Multiple top-level headings\n";
    }

    // MARK: Requests (called with the lock held)

    private IEnumerable<string> Handle(string line)
    {
        LocalFrame frame;
        try { frame = LocalFrame.Classify(line); }
        catch (Exception) { return []; }
        if (frame.Kind != LocalFrameKind.Request || frame.Method is not { } method) return [];
        _received.Add((method, line));
        var id = frame.Id;
        string[] Reply<R>(R result) where R : IWire<R> => [LocalFrameEncoder.Response(id, result)];
        string[] Fail(LocalErrorCode code, string message) => [LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(code, message))];
        P? Params<P>() where P : class, IWire<P>
        {
            try { return LocalFrameReader.Params<P>(line); }
            catch (Exception) { return null; }
        }
        var now = Now();

        if (_without.Contains(method)) return Fail(LocalErrorCode.MethodNotFound, method);
        switch (method)
        {
            case LocalMethod.Hello:
                return Reply(new LocalHelloResult(LocalProtocolVersion.Version, "0.1.0-demo", 4242,
                    _listsMethods ? HandledMethods.Where(m => !_without.Contains(m)).ToValueList() : null));
            case LocalMethod.SessionsList:
            {
                var includeArchived = Params<LocalSessionsListParams>()?.IncludeArchived ?? false;
                return Reply(new LocalSessionsListResult(_sessions.Where(s => includeArchived || s.State != LocalSessionState.Archived).ToValueList()));
            }
            case LocalMethod.SessionsGet:
            {
                if (Params<LocalSessionRef>() is not { } r || Find(r.SessionId) is not { } session) return Fail(LocalErrorCode.NotFound, "no such session");
                return Reply(new LocalSessionsGetResult(session, ""));
            }
            case LocalMethod.SessionsCreate:
                return Create(Params<LocalSessionsCreateParams>(), now, Reply<LocalSessionInfo>, Fail);
            case LocalMethod.SessionsSend:
            {
                if (Params<LocalSessionsSendParams>() is not { } send || Find(send.SessionId) is not { } session) return Fail(LocalErrorCode.NotFound, "no such session");
                if (!_supportsInbox)
                {
                    Async(() => RunReply(send));
                    return Reply(LocalEmpty.Instance);
                }
                _counter++;
                var inboxId = $"inb_{_counter}";
                // Like the daemon, a queued message waits for the running turn to end. (A session
                // waiting for an approval answers at once here, as the demo always did.)
                if (session.State == LocalSessionState.Running && send.Delivery == LocalDelivery.Queue)
                {
                    InboxOf(send.SessionId).Add(new LocalInboxEntry
                    {
                        Id = inboxId, Text = send.Text, Delivery = LocalDelivery.Queue, Source = LocalMessageSource.User, CreatedAt = now,
                        Attachments = send.Attachments, Mentions = send.Mentions,
                    });
                    BroadcastInbox(send.SessionId);
                }
                else
                {
                    Async(() => RunReply(send));
                }
                return Reply(new LocalSessionsSendResult(inboxId));
            }
            case LocalMethod.InboxList:
            {
                if (Params<LocalSessionRef>() is not { } r || Find(r.SessionId) is null) return Fail(LocalErrorCode.NotFound, "no such session");
                return Reply(new LocalInboxListResult((_inbox.GetValueOrDefault(r.SessionId) ?? []).ToValueList()));
            }
            case LocalMethod.InboxCancel:
            {
                if (Params<LocalInboxItemRef>() is not { } r || TakeInbox(r) is not { } item) return Fail(LocalErrorCode.NotFound, "pending message is gone");
                BroadcastInbox(r.SessionId);
                return Reply(item);
            }
            case LocalMethod.InboxPromote:
            {
                if (Params<LocalInboxItemRef>() is not { } r || TakeInbox(r) is not { } taken) return Fail(LocalErrorCode.NotFound, "pending message is gone");
                var item = taken with { Delivery = LocalDelivery.Steer };
                // The running turn reads it now (the demo's steer), then the list goes without it.
                Async(() => RunReply(ParamsOf(item, r.SessionId), taken: () => BroadcastInbox(r.SessionId)));
                return Reply(item);
            }
            case LocalMethod.SessionsInterrupt:
            {
                if (Params<LocalSessionRef>() is not { } r) return Fail(LocalErrorCode.InvalidParams, "session_id");
                Async(() =>
                {
                    Emit(r.SessionId, new LocalEventBody.TurnFinished(CurrentTurn(r.SessionId), LocalTurnOutcome.Interrupted, null, new LocalUsage()));
                    SetState(r.SessionId, LocalSessionState.Idle);
                });
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.SessionsArchive:
            {
                if (Params<LocalSessionRef>() is not { } r) return Fail(LocalErrorCode.InvalidParams, "session_id");
                Async(() => SetState(r.SessionId, LocalSessionState.Archived));
                // A worktree session's worktree is kept, as if it had uncommitted changes.
                if (Find(r.SessionId) is { Worktree: true } session)
                    return Reply(new LocalArchiveResult(true, session.Cwd, "it has uncommitted changes"));
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.SessionsUpdate:
            {
                if (Params<LocalSessionsUpdateParams>() is not { } update || IndexOf(update.SessionId) is not { } index) return Fail(LocalErrorCode.NotFound, "no such session");
                var s = _sessions[index];
                if (update.Title is { } title) s = s with { Title = title, TitleSource = LocalTitleSource.User };
                if (update.Emoji is { } emoji) s = s with { Emoji = emoji };
                if (update.Preset is { } preset) s = s with { Preset = preset };
                if (update.Provider is { } provider) s = s with { Provider = provider.Length == 0 ? null : provider };
                if (update.Model is { } model) s = s with { Model = model };
                if (update.Effort is { } effort) s = s with { Effort = effort };
                if (update.Plan is { } plan && _supportsPlanning) s = s with { Plan = plan };
                _sessions[index] = s with { UpdatedAt = now };
                Broadcast(LocalNotificationMethod.SessionChanged, _sessions[index]);
                return Reply(_sessions[index]);
            }
            case LocalMethod.EventsSubscribe:
            {
                var subscribe = Params<LocalEventsSubscribeParams>() ?? new LocalEventsSubscribeParams();
                var lines = new List<string>(Reply(LocalEmpty.Instance));
                if (subscribe.SessionId is { } sessionId)
                    foreach (var e in _events.GetValueOrDefault(sessionId) ?? [])
                        if (e.Seq > subscribe.AfterSeq) lines.Add(LocalFrameEncoder.Notification(LocalNotificationMethod.Event, e));
                return lines;
            }
            case LocalMethod.ChromeStatus when !_without.Contains(LocalMethod.ChromeStatus):
                // The extension "connects" by the first read after Connect.
                if (_connectingBrowser is { } connecting && !_connectedBrowsers.Contains(connecting)) _connectedBrowsers.Add(connecting);
                _connectingBrowser = null;
                return Reply(BrowserStatus());
            case LocalMethod.ChromeConnect when !_without.Contains(LocalMethod.ChromeConnect):
            {
                var wanted = Params<LocalBrowserConnectParams>()?.Browser;
                _connectingBrowser = BrowserStatus().Browsers.FirstOrDefault(b => wanted is null || b.Id == wanted)?.Name;
                return Reply(BrowserStatus());
            }
            case LocalMethod.EventsList:
            {
                if (Params<LocalEventsListParams>() is not { } list) return Fail(LocalErrorCode.InvalidParams, "session_id");
                var limit = Math.Clamp(list.Limit, 1, 500);
                if (list.BeforeSeq is { } beforeSeq)
                {
                    var earlier = (_events.GetValueOrDefault(list.SessionId) ?? []).Where(e => beforeSeq == 0 || e.Seq < beforeSeq).ToList();
                    var from = Math.Max(0, earlier.Count - limit);
                    // A page starts at the beginning of a turn.
                    while (from > 0 && earlier[from].Body is not (LocalEventBody.TurnStarted or LocalEventBody.Message)) from--;
                    return Reply(new LocalEventsListResult(earlier.Skip(from).ToValueList(), from > 0));
                }
                var after = (_events.GetValueOrDefault(list.SessionId) ?? []).Where(e => e.Seq > list.AfterSeq).ToList();
                return Reply(new LocalEventsListResult(after.Take(limit).ToValueList(), after.Count > limit));
            }
            case LocalMethod.ApprovalsRespond:
            {
                if (Params<LocalApprovalsRespondParams>() is not { } answer) return Fail(LocalErrorCode.InvalidParams, "approval_id");
                Async(() => RunApproval(answer));
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.TasksList:
            {
                var list = Params<LocalTasksListParams>() ?? new LocalTasksListParams();
                return Reply(new LocalTasksListResult(_tasks.Where(t =>
                    (list.SessionId is null || t.Origin.SessionId == list.SessionId) && (list.Kind is null || t.Kind == list.Kind)
                    && (list.State is null || t.State == list.State) && (list.IncludeFinished || !t.State.IsTerminal())).ToValueList()));
            }
            case LocalMethod.TasksGet:
            {
                if (Params<LocalTaskRef>() is not { } r || _tasks.FirstOrDefault(t => t.Id == r.TaskId) is not { } task) return Fail(LocalErrorCode.NotFound, "no such task");
                return Reply(task);
            }
            case LocalMethod.TasksStop:
            {
                if (Params<LocalTaskRef>() is not { } r || _tasks.FirstOrDefault(t => t.Id == r.TaskId) is not { } task) return Fail(LocalErrorCode.NotFound, "no such task");
                if (task.State.IsTerminal()) return Fail(LocalErrorCode.Conflict, "task already finished");
                Async(() => Finish(r.TaskId, LocalTaskState.Stopped, null));
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.TasksStopSession:
            {
                if (Params<LocalSessionRef>() is not { } r) return Fail(LocalErrorCode.InvalidParams, "session_id");
                var ids = _tasks.Where(t => t.Origin.SessionId == r.SessionId && !t.State.IsTerminal()).Select(t => t.Id).ToList();
                Async(() => { foreach (var taskId in ids) Finish(taskId, LocalTaskState.Stopped, null); });
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.TasksRestart:
            {
                if (Params<LocalTaskRef>() is not { } r || _tasks.FindIndex(t => t.Id == r.TaskId) is not (var index and >= 0)) return Fail(LocalErrorCode.NotFound, "no such task");
                _tasks[index] = _tasks[index] with { State = LocalTaskState.Running, StartedAt = now, EndedAt = null, ExitCode = null, Pid = 50_000 + _counter };
                _counter++;
                _outputs[r.TaskId] = _outputs.GetValueOrDefault(r.TaskId, "") + "\n— restarted —\n";
                Broadcast(LocalNotificationMethod.TaskChanged, _tasks[index]);
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.TasksTail:
            {
                if (Params<LocalTasksTailParams>() is not { } tail) return Fail(LocalErrorCode.InvalidParams, "task_id");
                var bytes = System.Text.Encoding.UTF8.GetBytes(_outputs.GetValueOrDefault(tail.TaskId, ""));
                var start = tail.Offset is { } offset ? (int)Math.Min(offset, bytes.Length) : Math.Max(0, bytes.Length - Math.Max(tail.MaxBytes, 1));
                return Reply(new LocalTasksTailResult(System.Text.Encoding.UTF8.GetString(bytes, start, bytes.Length - start), bytes.Length));
            }
            case LocalMethod.TasksPin:
            {
                if (Params<LocalTasksPinParams>() is not { } pin || _tasks.FindIndex(t => t.Id == pin.TaskId) is not (var index and >= 0)) return Fail(LocalErrorCode.NotFound, "no such task");
                _tasks[index] = _tasks[index] with { Lifetime = pin.Pinned ? LocalLifetime.Pinned : LocalLifetime.Session };
                Broadcast(LocalNotificationMethod.TaskChanged, _tasks[index]);
                return Reply(LocalEmpty.Instance);
            }
            case LocalMethod.GrantsList:
                return Reply(new LocalGrantsListResult(ValueList<LocalGrant>.Empty));
            case LocalMethod.GrantsRevoke:
            case LocalMethod.ProvidersRegister:
                return Reply(LocalEmpty.Instance);
            case LocalMethod.ModelsList:
                return Reply(ModelCatalog(Params<LocalModelsListParams>()?.Cwd));
            case LocalMethod.EnvStatus:
            {
                if (Params<LocalEnvStatusParams>() is not { } status) return Fail(LocalErrorCode.InvalidParams, "cwd is required");
                return Reply(EnvStatus(status.Cwd));
            }
            case LocalMethod.EnvMerge:
            {
                if (Params<LocalEnvMergeParams>() is not { } merge) return Fail(LocalErrorCode.InvalidParams, "cwd and variables are required");
                return Reply(MergeEnv(merge));
            }
            case LocalMethod.AccountStatus:
                return Reply(new LocalAccountStatus(_defaultEnv));
            case LocalMethod.AccountSetDefaultEnv:
            {
                if (Params<LocalSetDefaultEnvParams>() is not { ProjectId.Length: > 0, PaiApiKey.Length: > 0 } set)
                    return Fail(LocalErrorCode.InvalidParams, "project_id and pai_api_key are required");
                _defaultEnv = new LocalDefaultEnv(set.ProjectId, set.BaseUrl);
                return Reply(LocalAccountEmptyParams.Instance);
            }
            case LocalMethod.AccountClearDefaultEnv:
                _defaultEnv = null;
                return Reply(LocalAccountEmptyParams.Instance);
            case LocalMethod.FilesSearch:
            {
                if (Params<LocalFilesSearchParams>() is not { } search) return Fail(LocalErrorCode.InvalidParams, "cwd is required");
                return Reply(SearchFiles(search));
            }
            case LocalMethod.CommandsList:
                return Reply(new LocalCommandsListResult(CustomCommands));
            case LocalMethod.CommandsExpand:
            {
                if (Params<LocalCommandsExpandParams>() is not { } expand) return Fail(LocalErrorCode.InvalidParams, "name is required");
                if (Expand(expand) is not { } text) return Fail(LocalErrorCode.NotFound, $"no command /{expand.Name}");
                return Reply(new LocalCommandsExpandResult(text));
            }
            case LocalMethod.SessionsFork:
            {
                if (Params<LocalSessionsForkParams>() is not { } fork || Find(fork.SessionId) is not { } source) return Fail(LocalErrorCode.NotFound, "no such session");
                return Reply(Derive(source, fork.Title ?? $"{source.Title} (fork)", now,
                    $"This session was forked from {source.Id} \"{source.Title}\". You can message it with session_send.",
                    s => s with { ForkedFrom = source.Id }));
            }
            case LocalMethod.SessionsSide:
            {
                if (Params<LocalSessionsSideParams>() is not { } side || Find(side.SessionId) is not { } parent) return Fail(LocalErrorCode.NotFound, "no such session");
                var question = side.Text.Trim();
                if (question.Length == 0) return Fail(LocalErrorCode.InvalidParams, "text is empty");
                var session = Derive(parent, Prefix(question, 60), now,
                    $"This is a side question about session {parent.Id} \"{parent.Title}\". Answer it; you cannot change files.",
                    s => s with { SideOf = parent.Id, Preset = LocalPermissionPreset.ReadOnly });
                Async(() => RunReply(new LocalSessionsSendParams(session.Id, question), SideAnswer));
                return Reply(session);
            }
            case LocalMethod.SessionsRewind:
            {
                if (Params<LocalSessionsRewindParams>() is not { } rewind) return Fail(LocalErrorCode.InvalidParams, "through_seq is required");
                if (Find(rewind.SessionId) is not { } session) return Fail(LocalErrorCode.NotFound, "no such session");
                if (session.ParentId is not null || session.SideOf is not null) return Fail(LocalErrorCode.InvalidParams, "only a main session can be rewound");
                if (session.State is LocalSessionState.Running or LocalSessionState.Waiting)
                    return Fail(LocalErrorCode.Conflict, "the session is in the middle of a turn; rewind it when the turn ends");
                var log = _events.GetValueOrDefault(rewind.SessionId) ?? [];
                if (rewind.ThroughSeq >= log.Count) return Fail(LocalErrorCode.InvalidParams, $"nothing to rewind: the log ends at {log.Count}");
                // A daemon without the preview ignores `restore`.
                var scope = Plays(LocalMethod.SessionsRewindPreview) ? rewind.Restore ?? LocalRewindScope.Conversation : LocalRewindScope.Conversation;
                if (scope == LocalRewindScope.Files && FileRewind.Files.IsEmpty) return Fail(LocalErrorCode.InvalidParams, "no file can be restored");
                var before = log.Count;
                if (scope.IncludesConversation()) Emit(rewind.SessionId, new LocalEventBody.Rewound(rewind.ThroughSeq));
                if (scope.IncludesFiles() && !FileRewind.TouchesNothing)
                    Emit(rewind.SessionId, new LocalEventBody.FilesRestored(new LocalFilesRestored($"restore_{before}", rewind.ThroughSeq,
                        scope == LocalRewindScope.Both, FileRewind)));
                if (_events.GetValueOrDefault(rewind.SessionId)?.Skip(before).FirstOrDefault() is not { } appended) return Fail(LocalErrorCode.Internal, "not appended");
                return Reply(new LocalSessionsRewindResult(appended, scope.IncludesFiles() ? FileRewind : null));
            }
            case LocalMethod.SessionsCompact:
            {
                if (Params<LocalSessionRef>() is not { } r || Find(r.SessionId) is null) return Fail(LocalErrorCode.NotFound, "no such session");
                long through = _events.GetValueOrDefault(r.SessionId)?.Count ?? 0;
                if (through <= 0) return Fail(LocalErrorCode.Conflict, "nothing to compact");
                Async(() => Emit(r.SessionId, new LocalEventBody.Compacted(through,
                    "The conversation so far, summarized: Apple Pay was added to checkout and the payment tests pass.")));
                return Reply(LocalEmpty.Instance);
            }
            case "usage.list":
                return Reply(LocalAgentUsage.Read(System.Text.Json.JsonDocument.Parse(DemoUsage).RootElement));
            case "account.switch":
                return Reply(LocalEmpty.Instance);
            default:
                return HandleAdditions(method, line) ?? Fail(LocalErrorCode.MethodNotFound, method);
        }
    }

    /// <summary>What <c>usage.list</c> answers in the demo: every state an agent can be in.</summary>
    internal const string DemoUsage = """
        {"providers":[
        {"id":"codex","name":"Codex · ChatGPT","status":"ok","account":"default","accounts":["default"],"windows":[{"label":"5h","used":24},{"label":"7d","used":61}]},
        {"id":"claude","name":"Claude Code","status":"ok","account":"default","accounts":["default","work"],"windows":[{"label":"5h","used":38},{"label":"7d","used":17}]},
        {"id":"copilot","name":"GitHub Copilot","status":"no_credentials","account":"default","accounts":["default"],"windows":[]},
        {"id":"opencode","name":"OpenCode","status":"signed_in","account":"default","accounts":["default"],"windows":[],"connected":["opencode"],"week":{"tokens":1240000,"cost":1.84}},
        {"id":"codebuddy","name":"CodeBuddy · WorkBuddy","status":"not_installed","account":"default","accounts":["default"],"windows":[]},
        {"id":"antigravity","name":"Google Antigravity","status":"ok","account":"default","accounts":["default"],"windows":[{"label":"5h","group":"Gemini","used":10},{"label":"7d","group":"Gemini","used":40},{"label":"5h","group":"Claude and GPT","used":0},{"label":"7d","group":"Claude and GPT","used":5}]},
        {"id":"dsh","name":"DeepSeek Harness","status":"not_installed","account":"default","accounts":["default"],"windows":[]},
        {"id":"mcode","name":"MiniMax Code","status":"not_installed","account":"default","accounts":["default"],"windows":[]},
        {"id":"zcode","name":"ZCode","status":"not_installed","account":"default","accounts":["default"],"windows":[]}
        ]}
        """;

    private IEnumerable<string> Create(LocalSessionsCreateParams? create, long now, Func<LocalSessionInfo, string[]> reply,
        Func<LocalErrorCode, string, string[]> fail)
    {
        if (create is null) return fail(LocalErrorCode.InvalidParams, "cwd is required");
        if (create.Worktree == true && !IsGitRepository(create.Cwd))
            return fail(LocalErrorCode.InvalidParams, $"{create.Cwd} is not a git repository, so the session cannot have a worktree");
        _counter++;
        var folder = PathText.LastComponent(create.Cwd);
        var cwd = create.Worktree == true ? create.Cwd + $"/.d1v/worktrees/ses-{_counter}" : create.Cwd;
        var session = new LocalSessionInfo
        {
            Id = $"ses_{_counter}", Title = create.Title ?? PlaceholderTitle, Cwd = cwd, State = LocalSessionState.Idle, Preset = create.Preset,
            Engine = create.Engine, Provider = create.Provider, Model = create.Model ?? "d1v-coder", Color = (byte)(_sessions.Count * 5 % 12),
            CreatedAt = now, UpdatedAt = now, TitleSource = create.Title is null ? LocalTitleSource.Placeholder : LocalTitleSource.User,
            ProjectRoot = create.Cwd,
            Branch = create.Worktree == true ? $"d1v/ses-{_counter}" : IsGitRepository(create.Cwd) ? "main" : null,
            Effort = create.Effort, Worktree = create.Worktree == true, ReportTo = create.ReportTo,
        };
        _events[session.Id] = [];
        if (create.ReportTo is { } parent)
        {
            // A linked subtask starts with a note for the model, as with the daemon.
            _events[session.Id] = [new LocalEvent(session.Id, 1, now, Msg(LocalMessageSource.System,
                $"You were started by session {parent} as a subtask. Send your result there with session_send when done."))];
            session = session with { LastSeq = 1 };
        }
        _sessions.Add(session);
        Broadcast(LocalNotificationMethod.SessionChanged, session);
        if (create.Title is null)
        {
            // Placeholder, then a quick guess from the folder, then the generated title.
            var generation = NextTitleGeneration(session.Id);
            Retitle(session.Id, generation, _titleDelay / 3, $"Work in {folder}", null);
            Retitle(session.Id, generation, _titleDelay, $"Get {folder} running", "🚀");
        }
        return reply(session);
    }

    // MARK: Session options

    private LocalEnvStatus EnvStatus(string cwd)
    {
        if (!_envFiles.TryGetValue(cwd, out var file)) return new LocalEnvStatus(false);
        return new LocalEnvStatus(true, file.GetValueOrDefault("D1V_PROJECT_ID"), file.ContainsKey("D1V_PAI_API_KEY"),
            file.Keys.Order(StringComparer.Ordinal).ToValueList());
    }

    private LocalEnvMergeResult MergeEnv(LocalEnvMergeParams merge)
    {
        if (!_envFiles.TryGetValue(merge.Cwd, out var file)) _envFiles[merge.Cwd] = file = new(StringComparer.Ordinal);
        var added = new List<string>();
        var replaced = new List<string>();
        // The daemon's rules: fill adds missing keys and fills empty ones (reported as replaced);
        // replace overwrites differing values. Everything else is kept.
        foreach (var variable in merge.Variables)
        {
            if (!file.TryGetValue(variable.Key, out var current)) added.Add(variable.Key);
            else if ((current.Length == 0 && merge.Mode == LocalEnvMergeMode.Fill) || (merge.Mode == LocalEnvMergeMode.Replace && current != variable.Value))
                replaced.Add(variable.Key);
            else continue;
            file[variable.Key] = variable.Value;
        }
        var changed = added.Concat(replaced).ToHashSet(StringComparer.Ordinal);
        var kept = file.Keys.Order(StringComparer.Ordinal).Where(k => !changed.Contains(k));
        return new LocalEnvMergeResult(added.ToValueList(), replaced.ToValueList(), kept.ToValueList());
    }

    /// <summary>A folder the demo treats as a repository: one of the scenario's projects, or a real one.</summary>
    private bool IsGitRepository(string cwd)
    {
        if (_sessions.Any(s => (s.ProjectRoot ?? s.Cwd) == cwd && s.Branch is not null)) return true;
        return NewSessionFolders.IsGitRepository(cwd);
    }

    /// <summary>Three providers: the folder's PAI key (available when its <c>.env</c> has one), an OpenRouter profile, and an Anthropic profile without a key.</summary>
    private LocalModelsListResult ModelCatalog(string? cwd)
    {
        var folderKey = cwd is not null && EnvStatus(cwd).HasPaiKey;
        // Without a key in the folder, the account's default environment stands in.
        var accountDefault = !folderKey && _defaultEnv is not null;
        var hasPai = folderKey || accountDefault;
        var pai = new LocalModelProvider
        {
            Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Available = hasPai,
            Reason = hasPai ? null : "No D1V environment in this folder", Protocol = LocalWireProtocol.Chat, AccountDefault = accountDefault,
            Models = [new LocalModelInfo("kimi-k2.6", "kimi-k2.6", true), new LocalModelInfo("deepseek-v3.2", "DeepSeek V3.2", true),
                new LocalModelInfo("d1v-coder", "d1v-coder")],
        };
        var openRouter = new LocalModelProvider
        {
            Id = "openrouter", Name = "OpenRouter", Kind = LocalProviderKind.Profile, Protocol = LocalWireProtocol.Responses,
            Models = [new LocalModelInfo("openai/gpt-5.1", "GPT-5.1", true), new LocalModelInfo("qwen/qwen3-coder", "Qwen3 Coder")],
        };
        var anthropic = new LocalModelProvider
        {
            Id = "work-anthropic", Name = "Anthropic (work)", Kind = LocalProviderKind.Profile, Available = false,
            Reason = "ANTHROPIC_API_KEY is not set", Protocol = LocalWireProtocol.Anthropic,
            Models = [new LocalModelInfo("claude-sonnet-4-5", "Claude Sonnet 4.5", true)],
        };
        var fallback = hasPai ? new LocalModelDefault(null, "kimi-k2.6") : new LocalModelDefault("openrouter", "openai/gpt-5.1");
        return new LocalModelsListResult([pai, openRouter, anthropic], fallback);
    }

    // MARK: Scripted agent (runs on the work queue, with the lock held)

    private LocalSessionInfo? Find(string id) => _sessions.FirstOrDefault(s => s.Id == id);

    private int? IndexOf(string id) => _sessions.FindIndex(s => s.Id == id) is var i and >= 0 ? i : null;

    private List<LocalInboxEntry> InboxOf(string sessionId)
    {
        if (!_inbox.TryGetValue(sessionId, out var list)) _inbox[sessionId] = list = [];
        return list;
    }

    private LocalInboxEntry? TakeInbox(LocalInboxItemRef r)
    {
        if (!_inbox.TryGetValue(r.SessionId, out var list)) return null;
        var index = list.FindIndex(i => i.Id == r.Id);
        if (index < 0) return null;
        var item = list[index];
        list.RemoveAt(index);
        return item;
    }

    private void Broadcast<P>(string method, P parameters) where P : IWire<P>
    {
        var line = LocalFrameEncoder.Notification(method, parameters);
        foreach (var connection in _connections) connection.Push(line);
    }

    private void Emit(string sessionId, LocalEventBody body, ValueList<string>? agentPath = null)
    {
        if (IndexOf(sessionId) is not { } index) return;
        var list = _events.TryGetValue(sessionId, out var held) ? held : _events[sessionId] = [];
        var e = new LocalEvent(sessionId, list.Count + 1, Now(), agentPath ?? LocalEvent.MainPath, body);
        list.Add(e);
        _sessions[index] = _sessions[index] with { LastSeq = e.Seq, UpdatedAt = e.At };
        Broadcast(LocalNotificationMethod.Event, e);
    }

    private void SetState(string sessionId, LocalSessionState state)
    {
        if (IndexOf(sessionId) is not { } index) return;
        _sessions[index] = _sessions[index] with { State = state, UpdatedAt = Now() };
        Broadcast(LocalNotificationMethod.SessionChanged, _sessions[index]);
        // Messages queued during the turn start the next one.
        if (state == LocalSessionState.Idle && _inbox.GetValueOrDefault(sessionId) is { Count: > 0 }) Async(() => DrainInbox(sessionId));
    }

    private void BroadcastInbox(string sessionId) =>
        Broadcast(LocalNotificationMethod.InboxChanged, new LocalInboxChanged(sessionId, (_inbox.GetValueOrDefault(sessionId) ?? []).ToValueList()));

    /// <summary>Starts a turn with every queued message of an idle session, as the daemon does.</summary>
    private void DrainInbox(string sessionId)
    {
        if (Find(sessionId)?.State != LocalSessionState.Idle || !_inbox.Remove(sessionId, out var items) || items.Count == 0) return;
        RunReply(ParamsOf(items[0], sessionId), more: items.Skip(1).Select(i => ParamsOf(i, sessionId)).ToList(), taken: () => BroadcastInbox(sessionId));
    }

    private static LocalSessionsSendParams ParamsOf(LocalInboxEntry item, string sessionId) =>
        new(sessionId, item.Text, item.Delivery, item.Attachments, item.Mentions);

    private string CurrentTurn(string sessionId)
    {
        var events = _events.GetValueOrDefault(sessionId) ?? [];
        for (var i = events.Count - 1; i >= 0; i--)
            if (events[i].Body is LocalEventBody.TurnStarted started) return started.Turn;
        return "t1";
    }

    private List<Action> Stream(string sessionId, string turnId, string text)
    {
        var chunks = new List<string>();
        var current = "";
        foreach (var word in text.Split(' '))
        {
            current += (current.Length == 0 ? "" : " ") + word;
            if (new StringInfo(current).LengthInTextElements > 18) { chunks.Add(current + " "); current = ""; }
        }
        if (current.Length > 0) chunks.Add(current);
        return chunks.Select(chunk => (Action)(() =>
            Broadcast(LocalNotificationMethod.StreamDelta, new LocalStreamDelta(sessionId, turnId, chunk)))).ToList();
    }

    /// <summary>Replaces a title the user has not written, <paramref name="delay"/> from now, like the daemon's title generator.</summary>
    private void Retitle(string sessionId, int generation, TimeSpan delay, string title, string? emoji)
    {
        Interlocked.Increment(ref _pendingRetitles);
        After(delay, () =>
        {
            try
            {
                if (_titleGenerations.GetValueOrDefault(sessionId) != generation || IndexOf(sessionId) is not { } index
                    || _sessions[index].TitleSource == LocalTitleSource.User) return;
                var s = _sessions[index] with { Title = title, TitleSource = LocalTitleSource.Auto };
                if (emoji is not null) s = s with { Emoji = emoji };
                _sessions[index] = s with { UpdatedAt = Math.Max(s.UpdatedAt, Now()) };
                Broadcast(LocalNotificationMethod.SessionChanged, _sessions[index]);
            }
            finally
            {
                Interlocked.Decrement(ref _pendingRetitles);
            }
        });
    }

    private int _pendingRetitles;

    /// <summary>Generated titles still waiting for their time (tests wait for none, instead of sleeping past the delay).</summary>
    public int PendingRetitles => Volatile.Read(ref _pendingRetitles);

    private int NextTitleGeneration(string sessionId) => _titleGenerations[sessionId] = _titleGenerations.GetValueOrDefault(sessionId) + 1;

    private static string Prefix(string text, int count)
    {
        var info = new StringInfo(text);
        return info.LengthInTextElements <= count ? text : info.SubstringByTextElements(0, count);
    }

    /// <summary>A title made from the first message: its first words, trimmed of trailing punctuation.</summary>
    public static string GeneratedTitle(string text)
    {
        var words = string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Take(5));
        static bool Edge(char c) => char.IsPunctuation(c) || c == ' ' || c == '\t';
        int start = 0, end = words.Length;
        while (start < end && Edge(words[start])) start++;
        while (end > start && Edge(words[end - 1])) end--;
        var trimmed = words[start..end];
        if (trimmed.Length == 0) return PlaceholderTitle;
        return char.ToUpperInvariant(trimmed[0]) + trimmed[1..];
    }

    /// <summary>The emoji the scripted title generator picks for a first message.</summary>
    public static string GeneratedEmoji(string text)
    {
        var lower = text.ToLowerInvariant();
        if (lower.Contains("fix") || lower.Contains("bug") || lower.Contains("crash")) return "🐛";
        if (lower.Contains("test")) return "✅";
        if (lower.Contains("doc") || lower.Contains("readme")) return "📝";
        if (lower.Contains("fast") || lower.Contains("slow") || lower.Contains("speed")) return "⚡️";
        return "✨";
    }

    /// <summary>
    /// A new session made from <paramref name="source"/> (a fork or a side question), announced and
    /// returned. The source's history is copied (<c>seeded_through</c>), then <paramref name="note"/>
    /// follows as a system message, as the daemon does.
    /// </summary>
    private LocalSessionInfo Derive(LocalSessionInfo source, string title, long now, string note, Func<LocalSessionInfo, LocalSessionInfo> change)
    {
        _counter++;
        var session = change(source with
        {
            Id = $"ses_{_counter}", Title = title, TitleSource = LocalTitleSource.User, State = LocalSessionState.Idle, ParentId = null,
            LastSeq = 0, CreatedAt = now, UpdatedAt = now, Color = (byte)(_sessions.Count * 5 % 12),
        });
        var history = new List<LocalEvent>();
        foreach (var e in _events.GetValueOrDefault(source.Id) ?? [])
            if (e.AgentPath.Count <= 1) history.Add(new LocalEvent(session.Id, history.Count + 1, e.At, e.AgentPath, e.Body));
        var seeded = history.Count;
        history.Add(new LocalEvent(session.Id, history.Count + 1, now, Msg(LocalMessageSource.System, note)));
        session = session with { SeededThrough = seeded, LastSeq = history.Count };
        _sessions.Add(session);
        _events[session.Id] = history;
        Broadcast(LocalNotificationMethod.SessionChanged, session);
        return session;
    }

    /// <summary>The canned answer of a side question.</summary>
    public const string SideAnswer = "Short answer: SQLite keeps the session log in one file next to the project, needs no server, and its write-ahead log lets the daemon append events while clients read them. Nothing in the current task changes that.";

    /// <summary>Files the demo's <c>files.search</c> knows, for every folder.</summary>
    public static readonly ValueList<LocalFileHit> DemoFiles =
    [
        new("docs/", LocalFileHitKind.Dir), new("src/", LocalFileHitKind.Dir), new("tests/", LocalFileHitKind.Dir),
        new("README.md", LocalFileHitKind.File), new("package.json", LocalFileHitKind.File),
        new("docs/payments.md", LocalFileHitKind.File),
        new("src/lib/", LocalFileHitKind.Dir), new("src/routes/", LocalFileHitKind.Dir),
        new("src/lib/payments/", LocalFileHitKind.Dir), new("src/lib/components/", LocalFileHitKind.Dir),
        new("src/lib/payments/intent.ts", LocalFileHitKind.File), new("src/lib/payments/parser.ts", LocalFileHitKind.File),
        new("src/lib/components/PayButtons.svelte", LocalFileHitKind.File),
        new("src/routes/checkout/", LocalFileHitKind.Dir), new("src/routes/checkout/+page.svelte", LocalFileHitKind.File),
        new("tests/payments.test.ts", LocalFileHitKind.File),
    ];

    /// <summary><c>files.search</c> over <see cref="DemoFiles"/>: a folder's entries for an empty query or one ending in <c>/</c>, else the paths containing the query, file-name matches first.</summary>
    public static LocalFilesSearchResult SearchFiles(LocalFilesSearchParams parameters)
    {
        var query = parameters.Query.ToLowerInvariant();
        var limit = Math.Min(parameters.Limit ?? 50, 200);
        List<LocalFileHit> hits;
        if (query.Length == 0 || query.EndsWith('/'))
        {
            hits = DemoFiles.Where(h => h.Parent == query).OrderBy(h => h.IsDirectory ? 0 : 1).ThenBy(h => h.Path, StringComparer.Ordinal).ToList();
        }
        else
        {
            hits = DemoFiles.Where(h => h.Path.ToLowerInvariant().Contains(query))
                .OrderBy(h => h.Name.ToLowerInvariant().Contains(query) ? 0 : 1).ThenBy(h => h.Path.Length).ThenBy(h => h.Path, StringComparer.Ordinal).ToList();
        }
        return new LocalFilesSearchResult(hits.Take(limit).ToValueList(), hits.Count > limit);
    }

    /// <summary>Two custom commands: one of the project, one of the user.</summary>
    public static readonly ValueList<LocalCustomCommand> CustomCommands =
    [
        new("review", "Review the uncommitted changes", "[path]", LocalCommandSource.Project, "/Users/avery/code/bloom-shop/.claude/commands/review.md"),
        new("release:notes", "Draft release notes from the recent commits", null, LocalCommandSource.User, "/Users/avery/.d1v/commands/release/notes.md"),
    ];

    public static string? Expand(LocalCommandsExpandParams parameters)
    {
        var arguments = parameters.Arguments.Trim();
        switch (parameters.Name)
        {
            case "review":
                return $"Review the uncommitted changes in {(arguments.Length == 0 ? "the repository" : arguments)}. List bugs first, then style issues, with file and line.";
            case "release:notes":
                const string body = "Draft release notes from the commits since the last tag, grouped by feature, fix and chore.";
                return arguments.Length == 0 ? body : body + "\n\n" + arguments;
            default:
                return null;
        }
    }

    /// <summary>
    /// Answers <paramref name="send"/> (and <paramref name="more"/>, sent with it) in a turn.
    /// <paramref name="taken"/> runs right after their <c>message</c> events, where the daemon announces
    /// that the inbox no longer holds them.
    /// </summary>
    private void RunReply(LocalSessionsSendParams send, string? cannedAnswer = null, List<LocalSessionsSendParams>? more = null, Action? taken = null)
    {
        var sessionId = send.SessionId;
        if (Find(sessionId) is { } named && named.TitleSource != LocalTitleSource.User
            && !(_events.GetValueOrDefault(sessionId) ?? []).Any(e => e.Body is LocalEventBody.Message))
        {
            // The first message names the session: a heuristic title at once, the generated one later.
            var heuristic = Prefix(send.Text, 40) + (new StringInfo(send.Text).LengthInTextElements > 40 ? "…" : "");
            var generation = NextTitleGeneration(sessionId);
            Retitle(sessionId, generation, TimeSpan.Zero, heuristic, null);
            Retitle(sessionId, generation, _titleDelay, GeneratedTitle(send.Text), GeneratedEmoji(send.Text));
        }
        var running = Find(sessionId)?.State == LocalSessionState.Running;
        _counter++;
        var turnId = running ? CurrentTurn(sessionId) : $"t{_counter}";
        var planning = Find(sessionId)?.Plan == true;
        var answer = cannedAnswer ?? (planning ? DemoPlan : null) ?? $"On it. I read your note (“{Prefix(send.Text, 60)}”) and checked the project: nothing else is blocking, so I'll keep the current plan and report back when the checks pass.";
        // Attachments are echoed with their size, as the daemon does after copying them.
        var attachments = send.Attachments.Select(a => a with { Size = File.Exists(a.Path) ? new FileInfo(a.Path).Length : null }).ToValueList();
        var extras = new LocalMessageExtras(attachments, send.Mentions);
        var steps = new List<Action>
        {
            () =>
            {
                Emit(sessionId, new LocalEventBody.Message(LocalMessageSource.User, send.Text, extras));
                foreach (var other in more ?? [])
                    Emit(sessionId, new LocalEventBody.Message(LocalMessageSource.User, other.Text, new LocalMessageExtras(other.Attachments, other.Mentions)));
                taken?.Invoke();
            },
        };
        if (!running) steps.Add(() => { Emit(sessionId, new LocalEventBody.TurnStarted(turnId)); SetState(sessionId, LocalSessionState.Running); });
        steps.AddRange(Stream(sessionId, turnId, answer));
        steps.Add(() => Emit(sessionId, new LocalEventBody.AssistantText(turnId, answer)));
        steps.Add(() =>
        {
            Emit(sessionId, new LocalEventBody.TurnFinished(turnId, LocalTurnOutcome.Completed, planning ? null : new LocalWrapUp(
                "Your message is handled and the dev server is still up. Nothing new needs your attention.", null, ["Run the tests again"]),
                new LocalUsage(12_400, 640, 9_800)));
            SetState(sessionId, LocalSessionState.Idle);
        });
        Play(steps);
    }

    /// <summary>What a planning session answers, as in the macOS demo.</summary>
    public static readonly string DemoPlan = string.Join('\n',
        "The checkout already has a payment step, so this fits in without a new page.",
        "",
        "<proposed_plan>",
        "## Let customers save a card",
        "",
        "**Goal:** a returning customer pays without typing the card again.",
        "",
        "1. **Data:** a `saved_cards` table with the provider's token and the last four digits.",
        "2. **Server:** `POST /api/cards` stores a token after a payment; `DELETE` removes it.",
        "3. **Checkout:** saved cards come first in `src/checkout.ts`, with \"Use another card\" below.",
        "",
        "**Checks:** the payment tests, and one new test for removing a card.",
        "",
        "**Assumption:** one default card per customer is enough for now.",
        "</proposed_plan>");

    /// <summary>Puts <paramref name="sessionId"/> into planning with a plan waiting (<c>--demo --plan</c>, for screenshots).</summary>
    public void ShowPlan(string sessionId)
    {
        lock (_gate)
        {
            if (IndexOf(sessionId) is not { } index) return;
            _sessions[index] = _sessions[index] with { Plan = true };
            Broadcast(LocalNotificationMethod.SessionChanged, _sessions[index]);
            Emit(sessionId, new LocalEventBody.Message(LocalMessageSource.User, "Let customers save a card", new LocalMessageExtras()));
            Emit(sessionId, new LocalEventBody.TurnStarted("tplan"));
            Emit(sessionId, new LocalEventBody.AssistantText("tplan", DemoPlan));
            Emit(sessionId, new LocalEventBody.TurnFinished("tplan", LocalTurnOutcome.Completed, null, new LocalUsage(12_400, 640, 9_800)));
        }
    }

    private void RunApproval(LocalApprovalsRespondParams answer)
    {
        var sessionId = answer.SessionId;
        var turnId = CurrentTurn(sessionId);
        if (answer.ApprovalId != "ap_1" || sessionId != CheckoutSession)
        {
            Emit(sessionId, new LocalEventBody.ApprovalResolved(answer.ApprovalId, answer.Decision, LocalMessageSource.User) { Feedback = answer.Feedback });
            return;
        }
        var allowed = answer.Decision.Allows();
        var diff = (_events.GetValueOrDefault(sessionId) ?? []).Select(e => (e.Body as LocalEventBody.ApprovalRequested)?.Approval.Diff).FirstOrDefault(d => d is not null);
        // A rejection with a note goes on with the note; one without it ends the turn.
        var text = allowed
            ? "The Apple Pay button is in place and only renders when `paymentRequest` is available. The payment tests still pass."
            : answer.Feedback is { } note
                ? $"Understood, I left `PayButtons.svelte` unchanged and will go with your note instead: “{note}”"
                : "Understood, I left `PayButtons.svelte` unchanged. Apple Pay needs that button, so tell me where you would rather put it.";
        var steps = new List<Action>
        {
            () => { Emit(sessionId, new LocalEventBody.ApprovalResolved(answer.ApprovalId, answer.Decision, LocalMessageSource.User) { Feedback = answer.Feedback }); SetState(sessionId, LocalSessionState.Running); },
            () => Emit(sessionId, new LocalEventBody.ToolResult(turnId, "c5", allowed ? LocalToolStatus.Ok : LocalToolStatus.Denied,
                allowed ? "Edited src/lib/components/PayButtons.svelte" : "The user rejected this edit.",
                allowed ? Obj(("path", "src/lib/components/PayButtons.svelte"), ("diff", diff ?? "")) : null)),
        };
        if (allowed)
        {
            steps.Add(() => Emit(sessionId, new LocalEventBody.Todo(turnId, [
                Todo("Read the checkout flow", LocalTodoStatus.Completed),
                Todo("Add the Apple Pay button", LocalTodoStatus.Completed),
                Todo("Create the payment request on the server", LocalTodoStatus.Completed),
                Todo("Run the payment tests", LocalTodoStatus.InProgress),
            ])));
            steps.Add(() => Emit(sessionId, new LocalEventBody.TaskNote("task_vitest", "Payment tests re-ran: 10 passed.")));
        }
        steps.AddRange(Stream(sessionId, turnId, text));
        steps.Add(() => Emit(sessionId, new LocalEventBody.AssistantText(turnId, text)));
        if (allowed)
        {
            steps.Add(() => Emit(sessionId, new LocalEventBody.Todo(turnId, [
                Todo("Read the checkout flow", LocalTodoStatus.Completed),
                Todo("Add the Apple Pay button", LocalTodoStatus.Completed),
                Todo("Create the payment request on the server", LocalTodoStatus.Completed),
                Todo("Run the payment tests", LocalTodoStatus.Completed),
            ])));
        }
        steps.Add(() =>
        {
            Emit(sessionId, new LocalEventBody.TurnFinished(turnId, LocalTurnOutcome.Completed, new LocalWrapUp(
                allowed
                    ? "Apple Pay shows on the checkout page in Safari, and the 10 payment tests pass. The domain association file is not added yet, so Apple Pay will not work in production."
                    : "Nothing changed. Apple Pay still needs a button on the checkout page.",
                allowed ? "Add the domain association file now?" : null,
                allowed ? ["Add the file", "Not now"] : ValueList<string>.Empty),
                new LocalUsage(96_000, 5_400, 71_000)));
            SetState(sessionId, LocalSessionState.Idle);
            Finish("task_explore", LocalTaskState.Succeeded, 0);
        });
        Play(steps);
    }

    private void Finish(string taskId, LocalTaskState state, int? exitCode)
    {
        var index = _tasks.FindIndex(t => t.Id == taskId);
        if (index < 0 || _tasks[index].State.IsTerminal()) return;
        var task = _tasks[index] = _tasks[index] with
        {
            State = state, ExitCode = exitCode, EndedAt = Now(), Cpu = 0, Rss = 0, Ports = ValueList<int>.Empty,
        };
        _outputs[taskId] = _outputs.GetValueOrDefault(taskId, "") + (state == LocalTaskState.Stopped ? "\n^C stopped\n" : "\ndone\n");
        Broadcast(LocalNotificationMethod.TaskChanged, task);
        var note = state == LocalTaskState.Stopped ? $"“{task.Title}” was stopped." : $"“{task.Title}” finished.";
        switch (task.Wake.Kind)
        {
            case LocalWakeKind.Origin: Emit(task.Origin.SessionId, new LocalEventBody.TaskNote(taskId, note)); break;
            case LocalWakeKind.Session when task.Wake.SessionId is { } woken: Emit(woken, new LocalEventBody.TaskNote(taskId, note)); break;
        }
    }

    // MARK: Resource ticks

    private void StartTicking()
    {
        if (_timer is not null || _tickInterval is not { } interval) return;
        _timer = new Timer(_ => Async(TickOnce), null, interval, interval);
    }

    /// <summary>Moves CPU and memory a little and appends output, for every running task.</summary>
    internal void TickOnce()
    {
        if (_connections.Count == 0) return;
        _tick++;
        for (var index = 0; index < _tasks.Count; index++)
        {
            if (_tasks[index].State != LocalTaskState.Running) continue;
            var wave = (_tick * 7 + index * 13) % 10 / 10.0;
            var task = _tasks[index];
            switch (task.Kind)
            {
                case LocalTaskKind.DevServer:
                    task = task with { Cpu = 2 + wave * 9, Rss = task.Rss + _tick % 3 * 400_000 };
                    if (_tick % 3 == 0) _outputs[task.Id] = _outputs.GetValueOrDefault(task.Id, "") + $"  GET /checkout 200 in {12 + _tick % 40}ms\n";
                    break;
                case LocalTaskKind.Shell:
                    task = task with { Cpu = _tick % 5 == 0 ? 38 + wave * 40 : wave * 2 };
                    if (_tick % 5 == 0) _outputs[task.Id] = _outputs.GetValueOrDefault(task.Id, "") + $" ✓ src/lib/payments/intent.test.ts (6 tests) {30 + _tick % 20}ms\n";
                    break;
                case LocalTaskKind.Subagent:
                    if (_tick % 4 == 0) _outputs[task.Id] = _outputs.GetValueOrDefault(task.Id, "") + $"Reading src/lib/payments/file{_tick}.ts\n";
                    break;
                default:
                    task = task with { Cpu = wave * 3 };
                    break;
            }
            _tasks[index] = task;
            Broadcast(LocalNotificationMethod.TaskChanged, task);
        }
    }
}
