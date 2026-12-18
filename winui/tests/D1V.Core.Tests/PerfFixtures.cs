using System.Text;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>Realistic, deterministic inputs for the performance tests (port of LocalPerformanceFixtures.swift).</summary>
internal static class PerfFixtures
{
    /// <summary>A ~1 KiB tool output (a test run's tail).</summary>
    public static readonly string ToolOutput = BuildToolOutput();

    private static string BuildToolOutput()
    {
        var lines = new List<string>();
        var index = 0;
        while (Encoding.UTF8.GetByteCount(string.Join("\n", lines)) < 1024)
        {
            lines.Add($" ✓ src/lib/payments/case{index}.test.ts ({index % 7 + 1} tests) {index * 3 % 97}ms");
            index++;
        }
        return string.Join("\n", lines);
    }

    public static readonly string Reasoning = string.Concat(Enumerable.Repeat("Checkout renders a Stripe Payment Element, so the button goes next to it. ", 4));

    /// <summary>An assistant reply of about 1.5 KB: a heading, paragraphs with inline code, a list and a code block.</summary>
    public const string AssistantMarkdown = """
        ## What changed

        The checkout only uses the **card** path, so Apple Pay goes next to the `PaymentElement`. I added a `PaymentRequestButton` that only shows when the browser supports it, and moved the intent creation into `src/routes/api/intent/+server.ts` so both flows share it.

        1. `PayButtons.svelte` renders the new button and keeps the compact layout.
        2. `+page.server.ts` creates the payment request with the order total and currency.
        3. The tests in `src/lib/payments` cover the new request path and the *declined* case.

        ```ts
        export async function createIntent(order: Order): Promise<Intent> {
          const amount = Math.round(order.total * 100)
          const intent = await stripe.paymentIntents.create({ amount, currency: order.currency })
          return { id: intent.id, secret: intent.client_secret ?? '' }
        }
        ```

        The preview server on :3000 picked the change up; the payment tests still pass. Next I'll add the domain association file so Safari shows the button on the live site, and check [the docs](https://stripe.com/docs) for the remaining steps.
        """;

    public const string Diff = """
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
        """;

    /// <summary>
    /// <paramref name="count"/> events of one session: turns of a message, reasoning, tool calls with
    /// ~1 KiB results (some with diffs), an approval every few turns, a todo list, assistant text and
    /// the turn's end with a recap.
    /// </summary>
    public static List<LocalEvent> Events(int count, string sessionId = "s1")
    {
        var events = new List<LocalEvent>(count + 16);
        var turn = 0;
        void Add(LocalEventBody body, ValueList<string>? agent = null) =>
            events.Add(new LocalEvent(sessionId, events.Count + 1, 1_700_000_000_000 + events.Count * 250L, agent ?? LocalEvent.MainPath, body));
        while (events.Count < count)
        {
            turn++;
            var t = $"t{turn}";
            Add(new LocalEventBody.Message(LocalMessageSource.User, $"Step {turn}: add Apple Pay to the checkout page and keep the tests green."));
            Add(new LocalEventBody.TurnStarted(t));
            Add(new LocalEventBody.Reasoning(t, Reasoning));
            Add(new LocalEventBody.Todo(t, [
                new LocalTodoItem("Read the checkout flow", LocalTodoStatus.Completed),
                new LocalTodoItem("Add the Apple Pay button", LocalTodoStatus.InProgress),
                new LocalTodoItem("Run the payment tests", LocalTodoStatus.Pending),
            ]));
            for (var call = 0; call < 4; call++)
            {
                var callId = $"c{turn}_{call}";
                ValueList<string> agent = call == 3 ? ["main", "explore#2"] : ["main"];
                Add(new LocalEventBody.ToolCall(t, callId, call == 1 ? "edit_file" : "run",
                    call == 1 ? T.O(("path", "src/lib/components/PayButtons.svelte")) : T.O(("command", "pnpm vitest run src/lib/payments"))), agent);
                JsonValue? detail = call == 1 ? T.O(("path", "src/lib/components/PayButtons.svelte"), ("diff", Diff)) : null;
                Add(new LocalEventBody.ToolResult(t, callId, LocalToolStatus.Ok, ToolOutput, detail), agent);
            }
            if (turn % 3 == 0)
            {
                Add(new LocalEventBody.ApprovalRequested(t, new LocalApproval($"ap{turn}", $"c{turn}_1", "edit_file", "Edit PayButtons.svelte (+11 −1)",
                    "src/lib/components/PayButtons.svelte", Diff, "src/lib/**")));
                Add(new LocalEventBody.ApprovalResolved($"ap{turn}", LocalDecision.AllowOnce, LocalMessageSource.User));
            }
            Add(new LocalEventBody.AssistantText(t, AssistantMarkdown));
            Add(new LocalEventBody.TurnFinished(t, LocalTurnOutcome.Completed, new LocalWrapUp("Apple Pay shows in checkout; tests pass.", null, ["Ship it"]),
                new LocalUsage(48_000, 3_100)));
        }
        return events.Take(count).ToList();
    }

    /// <summary><paramref name="count"/> sessions in 40 project folders; every tenth session is a child of the one before.</summary>
    public static List<LocalSessionInfo> Sessions(int count) => Enumerable.Range(0, count).Select(index =>
    {
        var folder = $"/Users/avery/code/project-{index % 40}";
        return new LocalSessionInfo
        {
            Id = $"ses_{index:D4}", Title = $"Session {index}: payments and checkout work", Cwd = folder,
            ParentId = index % 10 == 9 ? $"ses_{index - 1:D4}" : null,
            State = index % 7 == 0 ? LocalSessionState.Running : index % 11 == 0 ? LocalSessionState.Waiting : LocalSessionState.Idle,
            Model = "d1v-coder", Color = (byte)(index % 12), LastSeq = index, CreatedAt = 1_700_000_000_000,
            UpdatedAt = 1_700_000_000_000 + index * 1_000L, Emoji = "🛒", TitleSource = LocalTitleSource.Auto, ProjectRoot = folder, Branch = $"feature/{index}",
        };
    }).ToList();

    /// <summary><paramref name="count"/> tasks spread over <paramref name="sessions"/> sessions, a third of them finished.</summary>
    public static List<LocalTaskInfo> Tasks(int count, int sessions)
    {
        LocalTaskKind[] kinds = [LocalTaskKind.Shell, LocalTaskKind.DevServer, LocalTaskKind.Build, LocalTaskKind.Subagent, LocalTaskKind.Monitor];
        return Enumerable.Range(0, count).Select(index =>
        {
            var finished = index % 3 == 0;
            return new LocalTaskInfo
            {
                Id = $"task_{index:D5}", Kind = kinds[index % kinds.Length], Title = $"pnpm dev --port {3000 + index}",
                Origin = new LocalOrigin($"ses_{index % sessions:D4}", "t1"), Command = $"pnpm dev --port {3000 + index}",
                Cwd = $"/Users/avery/code/project-{index % 40}", State = finished ? LocalTaskState.Succeeded : LocalTaskState.Running,
                ExitCode = finished ? 0 : null, Pid = 40_000 + index, Ports = index % 4 == 0 ? [3000 + index % 1000] : [],
                Cpu = index % 50 / 3.0, Rss = 100_000_000 + index, CreatedAt = 1_700_000_000_000 + index, StartedAt = 1_700_000_000_000 + index,
                EndedAt = finished ? 1_700_000_100_000 + index : null,
            };
        }).ToList();
    }
}
