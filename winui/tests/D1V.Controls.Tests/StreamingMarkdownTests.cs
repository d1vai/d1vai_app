using System.Diagnostics;
using System.Text;
using D1V.Controls.Text;
using Xunit.Abstractions;

namespace D1V.Controls.Tests;

public class StreamingMarkdownTests(ITestOutputHelper output)
{
    /// <summary>A long realistic answer: headings, lists, code, tables, quotes, CJK.</summary>
    internal static string LongAnswer(int sections)
    {
        var builder = new StringBuilder();
        for (var i = 0; i < sections; i++)
        {
            builder.Append($"## Step {i + 1}: update the checkout\n\n");
            builder.Append("The checkout only uses the **card** path, so Apple Pay goes next to the Payment Element. ");
            builder.Append("I'll add a `PaymentRequestButton` that only shows when the browser supports it. 已修复支付按钮的显示问题 ✅\n\n");
            builder.Append("- Read `src/routes/checkout/+page.svelte`\n- Added the button\n  - nested detail with [a link](https://d1v.ai)\n- Ran the tests\n\n");
            builder.Append("```ts\nexport async function load({ fetch }) {\n  const intent = await fetch('/api/intent')\n  return { intent: await intent.json() }\n}\n```\n\n");
            builder.Append("| File | Change |\n|---|---|\n| PayButtons.svelte | +11 −1 |\n| +page.server.ts | +4 |\n\n");
            builder.Append("> Note: the domain association file must be served from `/.well-known/`.\n\n");
        }
        return builder.ToString();
    }

    /// <summary>Splits text into deltas of 3–40 characters, like a model stream.</summary>
    internal static List<string> Deltas(string text, int seed = 7)
    {
        var random = new Random(seed);
        var deltas = new List<string>();
        var i = 0;
        while (i < text.Length)
        {
            var n = Math.Min(text.Length - i, random.Next(3, 41));
            // Never split a surrogate pair.
            if (i + n < text.Length && char.IsHighSurrogate(text[i + n - 1])) n++;
            deltas.Add(text.Substring(i, n));
            i += n;
        }
        return deltas;
    }

    [Fact]
    public void SettledPlusTailEqualsWholeParseAtEveryStep()
    {
        var text = LongAnswer(12);
        var document = new StreamingMarkdownDocument(minimumTail: 256);
        foreach (var delta in Deltas(text))
        {
            document.Append(delta);
            Assert.Equal(MarkdownDocument.Parse(document.Text), document.AllBlocks);
        }
        Assert.True(document.SettledLength > text.Length / 2, "the cut should have moved well into the text");
    }

    [Fact]
    public void SettledBlocksNeverChangeOnceSettled()
    {
        var document = new StreamingMarkdownDocument(minimumTail: 128);
        var seen = new List<MarkdownBlock>();
        foreach (var delta in Deltas(LongAnswer(8), seed: 3))
        {
            var update = document.Append(delta);
            seen.AddRange(update.NewSettledBlocks);
            Assert.Equal(seen, document.SettledBlocks);
        }
    }

    [Fact]
    public void NeverCutsInsideAnOpenFenceOrList()
    {
        var splitter = new LiveMarkdownSplitter { MinimumTail = 0 };
        const string text = "Intro\n\n```\ncode\n\nmore code\n```\n\n- item\n\n- item 2\n\nAfter\n";
        var cut = splitter.Advance(text, 0);
        Assert.Equal(text.IndexOf("After", StringComparison.Ordinal), cut);
    }

    [Fact]
    public void TabsAndCarriageReturnsDisableCutting()
    {
        var splitter = new LiveMarkdownSplitter { MinimumTail = 0 };
        Assert.Null(splitter.Advance("a\r\n\r\nb\n\nc\n", 0));
        Assert.True(splitter.IsDisabled);
    }

    [Fact]
    public void FourHundredDeltasParseFarLessThanFullReparse()
    {
        var text = LongAnswer(20);
        var deltas = Deltas(text);
        // Use 400 deltas exactly (the perf budget from the task): the stream's first 400.
        deltas = deltas.Take(400).ToList();
        var streamed = string.Concat(deltas);

        var document = new StreamingMarkdownDocument();
        var watch = Stopwatch.StartNew();
        foreach (var delta in deltas) document.Append(delta);
        watch.Stop();
        var incremental = watch.Elapsed;

        // Baseline: parse the whole text on every delta.
        long fullCharacters = 0;
        var accumulated = new StringBuilder();
        watch.Restart();
        foreach (var delta in deltas)
        {
            accumulated.Append(delta);
            var whole = accumulated.ToString();
            fullCharacters += whole.Length;
            MarkdownDocument.Parse(whole);
        }
        watch.Stop();

        output.WriteLine($"400 deltas, {streamed.Length} chars: incremental parse {incremental.TotalMilliseconds:F1} ms " +
                         $"({document.ParsedCharacters} chars parsed), full re-parse {watch.Elapsed.TotalMilliseconds:F1} ms ({fullCharacters} chars parsed)");
        Assert.Equal(MarkdownDocument.Parse(streamed), document.AllBlocks);
        Assert.True(document.ParsedCharacters * 3 < fullCharacters, "incremental parsing should touch a fraction of the text");
        // ~200 deltas/s leaves 5 ms per delta for parse + layout; parsing must be a small part of it.
        Assert.True(incremental.TotalMilliseconds / deltas.Count < 1.0, $"parse per delta {incremental.TotalMilliseconds / deltas.Count:F3} ms");
    }

    /// <summary>
    /// The streaming view appends every delta but renders a few times a second: the tail is parsed
    /// when it renders, not on every delta, and the blocks are the same as parsing per delta.
    /// </summary>
    [Fact]
    public void DeferredAppendsParseTheTailOncePerRender()
    {
        var deltas = Deltas(LongAnswer(20)).Take(400).ToList();
        const int deltasPerRender = 8; // ~200 deltas a second rendered every 40-80 ms

        var eager = new StreamingMarkdownDocument();
        foreach (var delta in deltas) eager.Append(delta);

        var deferred = new StreamingMarkdownDocument();
        var renders = 0;
        for (var i = 0; i < deltas.Count; i++)
        {
            deferred.AppendDeferred(deltas[i]);
            if ((i + 1) % deltasPerRender == 0 || i == deltas.Count - 1)
            {
                _ = deferred.SettledBlocks;
                _ = deferred.TailBlocks;
                renders++;
            }
        }
        output.WriteLine($"{deltas.Count} deltas: eager {eager.TailParses} tail parses ({eager.ParsedCharacters:N0} chars), " +
                         $"deferred {deferred.TailParses} tail parses for {renders} renders ({deferred.ParsedCharacters:N0} chars)");
        Assert.Equal(deltas.Count, eager.TailParses);
        Assert.Equal(renders, deferred.TailParses);
        Assert.Equal(eager.AllBlocks, deferred.AllBlocks);
        Assert.Equal(MarkdownDocument.Parse(string.Concat(deltas)), deferred.AllBlocks);
        Assert.True(deferred.ParsedCharacters * 3 < eager.ParsedCharacters);
    }
}
