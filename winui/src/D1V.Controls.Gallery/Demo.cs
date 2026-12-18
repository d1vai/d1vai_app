using System.Text;

namespace D1V.Controls.Gallery;

/// <summary>Sample data, taken from the Mac app's demo sessions (Demo+LocalAgent.swift).</summary>
internal static class Demo
{
    /// <summary>A fixed clock, so relative times and timers look the same in every screenshot.</summary>
    public static readonly DateTimeOffset Now = new(2026, 12, 18, 15, 30, 0, TimeSpan.FromHours(8));

    public static void FreezeClock()
    {
        UserMessageBubble.Now = () => Now;
        ElapsedLabel.Now = () => Now;
    }

    public const string PayButtonsDiff = """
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

    public const string DocsDiff = """
        --- a/docs/guide/install.md
        +++ b/docs/guide/install.md
        @@ -12,7 +12,7 @@
         ## Requirements
        -See [the setup page](../setup.html) for Node versions.
        +See [the setup page](./setup.md) for Node versions.
        """;

    public const string MetadataError = "error: failed to load manifest for workspace member `/Users/avery/code/bloom-cli/xtask`\n\nCaused by:\n  failed to read `xtask/Cargo.toml`: No such file or directory (os error 2)";

    public const string ExploreAnswer = "Found three places that create a payment intent:\n\n1. `src/routes/checkout/+page.server.ts` (card)\n2. `src/routes/api/intent/+server.ts` (used by the mobile web flow)\n3. `src/lib/payments/subscription.ts` (gift subscriptions)\n\nOnly the first one is on the checkout page.";

    public const string BloomAnswer = "**bloom-cli** is the command-line tool for Bloom: it builds TypeScript cloud functions and deploys them to the edge (`bloom deploy`). The Rust sources are in `src/`, and `docs/CLOUD_FUNCTION_DESIGN.md` explains the design.";

    public const string CheckoutAnswer = "The checkout only uses the **card** path, so Apple Pay goes next to the Payment Element. I'll add a `PaymentRequestButton` that only shows when the browser supports it.";

    /// <summary>Every Markdown feature in one answer.</summary>
    public const string MarkdownShowcase = """
        ## Apple Pay in checkout

        The checkout renders a Stripe **Payment Element**. Apple Pay needs a *payment request button* and a ~~new SDK~~ domain association file. See [Stripe's guide](https://stripe.com/docs/stripe-js/elements/payment-request-button) or <https://d1v.ai>.

        ### What changed

        1. Added `PaymentRequestButton` next to the card form
        2. The server creates the payment request
           - amount and currency come from the cart
           - the label is the shop name
        3. Tests cover both paths

        - [x] Read the checkout flow
        - [x] Add the Apple Pay button
        - [ ] Run the payment tests

        > Apple Pay on the web only shows in Safari, and only when the domain is verified.
        > Chrome shows Google Pay through the same button.

        | File | Change | Lines |
        | --- | --- | ---: |
        | `src/lib/components/PayButtons.svelte` | Adds the button, shown only when supported by the browser | +11 −1 |
        | `src/routes/checkout/+page.server.ts` | Creates the payment request on the server | +24 |
        | `static/.well-known/apple-developer-merchantid-domain-association` | New | +1 |

        ```ts
        // src/routes/checkout/+page.server.ts
        export const load = async ({ locals }) => {
          const cart = await locals.cart.get()
          const intent = await stripe.paymentIntents.create({
            amount: cart.total, // in cents
            currency: 'usd',
            automatic_payment_methods: { enabled: true },
          })
          return { clientSecret: intent.client_secret }
        }
        ```

        ```csharp
        public sealed record Cart(IReadOnlyList<Item> Items)
        {
            public long Total => Items.Sum(i => i.Price * i.Quantity);
        }
        ```

        ---

        中文和表情也要排得整齐：支付按钮已经加好了 ✅，测试全部通过 🎉。Ünïcödé, العربية and 日本語 too.

        ![Checkout screenshot](https://example.com/checkout.png)
        """;

    public static IReadOnlyList<PlanStep> Plan(bool live) =>
    [
        new("Read the checkout flow", PlanStepState.Done, TimeSpan.FromMinutes(27)),
        new("Add the Apple Pay button", PlanStepState.InProgress, TimeSpan.FromMinutes(12), Now - TimeSpan.FromMinutes(12)),
        new("Create the payment request on the server", PlanStepState.Pending),
        new("Run the payment tests", PlanStepState.Pending),
    ];

    public static StepGroupData ReadsAndSearches(bool expandedSample = false) => new(
        "Read 3 files, ran 3 searches, and thought",
        [
            new StepData("Thought", StepKind.Thought, Duration: TimeSpan.FromSeconds(3), Detail: "I'll look at the top of the repository and its docs before answering."),
            new StepData("Read .", StepKind.Read, Duration: TimeSpan.FromSeconds(0.4), Call: new ToolCallData("read", ".", ToolCallStatus.Succeeded, Output: "Cargo.toml\nREADME.md\ndocs/\nsrc/\ntests/")),
            new StepData("Searched **/*.md", StepKind.Search, Duration: TimeSpan.FromSeconds(0.6), Call: new ToolCallData("glob", "**/*.md", ToolCallStatus.Succeeded, Output: "README.md\ndocs/CLOUD_FUNCTION_DESIGN.md\ndocs/CLOUD_FUNCTION_DESIGN.zh-CN.md\ndocs/RELEASE.md")),
            new StepData("Searched src/**/*.rs", StepKind.Search, Duration: TimeSpan.FromSeconds(1), Call: new ToolCallData("glob", "src/**/*.rs", ToolCallStatus.Succeeded, Output: "src/main.rs\nsrc/deploy.rs\nsrc/functions.rs")),
            new StepData("Read docs/CLOUD_FUNCTION_DESIGN.md", StepKind.Read, Duration: TimeSpan.FromSeconds(0.3), Call: new ToolCallData("read", "docs/CLOUD_FUNCTION_DESIGN.md", ToolCallStatus.Succeeded, Output: "# Cloud functions\n\nbloom deploys TypeScript functions to the edge with one command.")),
            new StepData("Searched for fn main", StepKind.Search, Duration: TimeSpan.FromSeconds(0.2), Call: new ToolCallData("grep", "fn main in src", ToolCallStatus.Succeeded, Output: "src/main.rs:12:fn main() {")),
            new StepData("List workspace crates", StepKind.Command, HasFailed: true, Duration: TimeSpan.FromSeconds(1),
                         Call: new ToolCallData("shell", "cargo metadata --no-deps --format-version 1", ToolCallStatus.Failed, TimeSpan.FromSeconds(1), Command: "cargo metadata --no-deps --format-version 1", Output: MetadataError)),
            new StepData("Ran ls -la && head -20 Cargo.toml", StepKind.Command, Duration: TimeSpan.FromSeconds(0.5),
                         Call: new ToolCallData("shell", "ls -la && head -20 Cargo.toml", ToolCallStatus.Succeeded, Command: "ls -la && head -20 Cargo.toml", Output: "[package]\nname = \"bloom-cli\"\nversion = \"0.9.2\"\nedition = \"2021\"")),
        ],
        FailureSummary: "1 command failed",
        Duration: TimeSpan.FromSeconds(18));

    public static StepGroupData RunningGroup() => new(
        "Read Cargo.toml and thought",
        [
            new StepData("Thought", StepKind.Thought, Duration: TimeSpan.FromSeconds(1), Detail: "Check the release profile and where the time goes."),
            new StepData("Read Cargo.toml", StepKind.Read, Call: new ToolCallData("read", "Cargo.toml", ToolCallStatus.Succeeded, Output: "[profile.release]\nlto = \"fat\"\ncodegen-units = 1")),
            new StepData("Running cargo build --release --timings", StepKind.Command, IsRunning: true, Call: new ToolCallData("shell", "cargo build --release --timings", ToolCallStatus.Running, Command: "cargo build --release --timings")),
        ],
        IsRunning: true,
        LiveLabel: "Running cargo build --release --timings",
        StartedAt: Now - TimeSpan.FromSeconds(95));

    public static ApprovalData Approval(ApprovalDecision? decision = null) => new(
        "Edit PayButtons.svelte (+11 −1)", "edit_file", "src/lib/components/PayButtons.svelte", PayButtonsDiff, "src/lib/**", Decision: decision);

    public static WrapUpData WrapUp => new(
        "Six broken links are fixed and the preview on :4321 shows the new pages. `markdownlint` still reports two heading warnings that I did not touch.",
        "Should I fix the heading warnings too?",
        ["Fix the warnings", "Leave them"]);

    public static IReadOnlyList<AttachmentChipData> Attachments =>
    [
        new("a1", "checkout-mobile.png", AttachmentKind.Image),
        new("a2", "PayButtons.svelte", AttachmentKind.File, "src/lib/components/PayButtons.svelte"),
        new("a3", "stripe-notes.txt", AttachmentKind.PastedText, "Pasted text, 42 lines"),
        new("a4", "src/routes/checkout", AttachmentKind.Folder),
    ];

    public static IReadOnlyList<SessionRowData> Sessions =>
    [
        new("s1", "Apple Pay in checkout", "\U0001F6D2", SessionState.Waiting, 1, Forks: 1, Subtasks: 1, RunningTasks: 2, IsSelected: true),
        new("s3", "Map payment intents", "\U0001F50D", SessionState.Running, 4, Depth: 1, Subtitle: "Fork · worktree payments-map"),
        new("s4", "Speed up the release build", "⚡️", SessionState.Running, 2, RunningTasks: 1),
        new("s5", "Order emails in Spanish", "\U0001F310", SessionState.Idle, 5),
    ];

    public static IReadOnlyList<SessionRowData> DocsSessions =>
    [
        new("s2", "Fix docs links", "\U0001F4DD", SessionState.Idle, 3, RunningTasks: 1),
        new("s6", "Translate the guide to 中文", "", SessionState.Failed, 0),
    ];

    public static IReadOnlyList<TaskRowData> Tasks =>
    [
        new("task_dev_shop", "pnpm dev", "pnpm dev --port 3000", TaskRunState.Running, "devServer", 6.5, 312, "  VITE v5.4.2  ready in 812 ms\n\n  ➜  Local:   http://localhost:3000/\n  ➜  Network: use --host to expose", Port: "3000", Elapsed: TimeSpan.FromMinutes(38)),
        new("task_vitest", "Payment tests (watch)", "pnpm vitest --watch src/lib/payments", TaskRunState.Running, "shell", 1.2, 188, " DEV  v2.0.5 /Users/avery/code/bloom-shop\n\n ✓ src/lib/payments/intent.test.ts (6 tests) 41ms\n ✓ src/lib/payments/subscription.test.ts (4 tests) 22ms\n\n Test Files  2 passed (2)\n      Tests  10 passed (10)", Elapsed: TimeSpan.FromMinutes(36)),
        new("task_explore", "explore#2 · map payment intents", null, TaskRunState.Running, "subagent", OutputTail: "Reading src/routes/checkout/+page.server.ts\nReading src/routes/api/intent/+server.ts"),
        new("task_build", "pnpm build", "pnpm build", TaskRunState.Succeeded, "build", OutputTail: "vite v5.4.2 building SSR bundle for production...\n✓ 412 modules transformed.\n✓ built in 41.02s", ExitCode: 0, Elapsed: TimeSpan.FromSeconds(41)),
        new("task_lint", "markdownlint docs", "pnpm markdownlint docs", TaskRunState.Failed, "shell", OutputTail: "docs/guide/install.md:14 MD042/no-empty-links No empty links\ndocs/guide/deploy.md:3 MD025/single-title Multiple top-level headings", ExitCode: 1),
    ];

    public static IReadOnlyList<ChangedFile> Changes =>
    [
        new("src/lib/components/PayButtons.svelte", 11, 1, "M"),
        new("src/routes/checkout/+page.server.ts", 24, 3, "M"),
        new("static/.well-known/apple-developer-merchantid-domain-association", 1, 0, "A"),
        new("src/lib/payments/legacy.ts", 0, 48, "D"),
    ];

    public const string PreviewSource = """
        <script lang="ts">
          import { PaymentElement } from 'svelte-stripe'
          import { PaymentRequestButton } from 'svelte-stripe'
          export let paymentRequest
          export let compact = true
        </script>

        {#if paymentRequest}
          <PaymentRequestButton {paymentRequest} on:paymentmethod />
        {/if}

        <PaymentElement options={{ layout: compact ? 'tabs' : 'accordion' }} />
        """;

    public static IReadOnlyList<SuggestionItem> SlashCommands =>
    [
        new("/review", "/review", "Review the current changes", Glyph.Code),
        new("/compact", "/compact", "Summarize earlier messages to free context", Glyph.Compress),
        new("/fork", "/fork", "Start a new session from here", Glyph.Branch),
        new("/init", "/init", "Write AGENTS.md for this folder", Glyph.Page),
        new("/model", "/model", "Choose the model", Glyph.Settings, "Ctrl+M"),
    ];

    public static IReadOnlyList<ComposerOption> Models =>
    [
        new("opus", "Opus 5.5", "Most capable", Group: "a"),
        new("sonnet", "Sonnet 5", "Fast and capable", Group: "a"),
        new("haiku", "Haiku 5", "Fastest", Group: "a"),
    ];

    public static IReadOnlyList<ComposerOption> PermissionModes =>
    [
        new("ask", "Ask before edits", Glyph: Glyph.Permissions),
        new("auto", "Edit automatically", Glyph: Glyph.Edit),
        new("plan", "Plan only", Glyph: Glyph.List),
    ];

    /// <summary>The checkout session as transcript items.</summary>
    public static List<string> StreamedDeltas(int parts = 400)
    {
        var text = new StringBuilder();
        for (var section = 0; text.Length < 16_000; section++)
        {
            text.Append($"## Section {section + 1}\n\n");
            text.Append("The checkout only uses the **card** path, so Apple Pay goes next to the `PaymentElement`. ");
            text.Append("This paragraph is long enough to wrap over a few lines in the readable column, with a [link](https://d1v.ai) and some *emphasis*.\n\n");
            text.Append("- first item with `code`\n- second item\n  - nested item\n- third item\n\n");
            if (section % 2 == 0) text.Append("```ts\nconst intent = await stripe.paymentIntents.create({ amount, currency })\nreturn intent.client_secret\n```\n\n");
            if (section % 3 == 0) text.Append("| Path | Method |\n| --- | --- |\n| checkout | card |\n| api/intent | mobile |\n\n");
            text.Append("中文段落也在这里：支付按钮已经加好了，测试全部通过。\n\n");
        }
        var all = text.ToString();
        var deltas = new List<string>(parts);
        var size = (int)Math.Ceiling(all.Length / (double)parts);
        for (var i = 0; i < all.Length; i += size) deltas.Add(all.Substring(i, Math.Min(size, all.Length - i)));
        return deltas;
    }

    /// <summary>A unified diff of about <paramref name="hunks"/> × 11 lines.</summary>
    public static string LargeDiff(int hunks)
    {
        var text = new StringBuilder("--- a/src/generated/catalog.ts\n+++ b/src/generated/catalog.ts\n");
        for (var h = 0; h < hunks; h++)
        {
            var line = h * 20 + 1;
            text.Append($"@@ -{line},8 +{line},9 @@ export const catalog = [\n");
            text.Append($"   {{ id: {h}, name: 'Product {h}', price: {h * 100} }},\n");
            text.Append($"-  {{ id: {h + 1}, name: 'Old product {h + 1}', price: {h * 100 + 50}, currency: 'usd' }},\n");
            text.Append($"+  {{ id: {h + 1}, name: 'New product {h + 1}', price: {h * 100 + 75}, currency: 'usd' }},\n");
            text.Append($"+  {{ id: {h + 2}, name: 'Gift card {h + 2}', price: 2500, currency: 'usd', giftable: true, description: 'A long line that needs horizontal scrolling to read all of it in the diff view' }},\n");
            text.Append("   // unchanged\n   // unchanged\n");
            text.Append($"-  const total{h} = items.reduce((sum, item) => sum + item.price, 0)\n");
            text.Append($"+  const total{h} = items.reduce((sum, item) => sum + item.price * item.quantity, 0)\n");
            text.Append("   // unchanged\n");
        }
        return text.ToString();
    }
}

/// <summary>An in-memory folder tree for the file tree page.</summary>
internal sealed class DemoNode(string name, string path, IReadOnlyList<DemoNode>? children = null) : IFileNode
{
    public string Name { get; } = name;
    public string Path { get; } = path;
    public bool IsDirectory => children is not null;

    public async Task<IReadOnlyList<IFileNode>> LoadChildrenAsync(CancellationToken cancellation)
    {
        await Task.Delay(30, cancellation);
        return children ?? (IReadOnlyList<IFileNode>)Array.Empty<IFileNode>();
    }

    public static IReadOnlyList<IFileNode> Shop()
    {
        DemoNode File(string path) => new(System.IO.Path.GetFileName(path), path);
        DemoNode Dir(string path, params DemoNode[] items) => new(System.IO.Path.GetFileName(path), path, items);
        return
        [
            Dir("src",
                Dir("src/lib",
                    Dir("src/lib/components", File("src/lib/components/PayButtons.svelte"), File("src/lib/components/Cart.svelte")),
                    Dir("src/lib/payments", File("src/lib/payments/intent.ts"), File("src/lib/payments/subscription.ts"))),
                Dir("src/routes", Dir("src/routes/checkout", File("src/routes/checkout/+page.svelte"), File("src/routes/checkout/+page.server.ts")))),
            Dir("static", File("static/favicon.png"), File("static/logo.svg")),
            File("package.json"),
            File("README.md"),
            File("svelte.config.js"),
            File("vite.config.ts"),
        ];
    }
}
