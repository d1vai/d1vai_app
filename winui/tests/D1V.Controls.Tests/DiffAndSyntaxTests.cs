using System.Diagnostics;
using System.Text;
using D1V.Controls.Text;
using Xunit.Abstractions;

namespace D1V.Controls.Tests;

public class UnifiedDiffTests(ITestOutputHelper output)
{
    private const string Sample = """
        --- a/src/lib/components/PayButtons.svelte
        +++ b/src/lib/components/PayButtons.svelte
        @@ -1,6 +1,8 @@
         <script lang="ts">
           import { PaymentElement } from 'svelte-stripe'
        +  import { PaymentRequestButton } from 'svelte-stripe'
        -  export let compact = false
        +  export let compact = true
         </script>
        \ No newline at end of file
        """;

    [Fact]
    public void ParsesKindsAndLineNumbers()
    {
        var diff = UnifiedDiff.Parse(Sample);
        Assert.Equal(2, diff.Additions);
        Assert.Equal(1, diff.Deletions);
        var kinds = diff.Lines.Select(l => l.Kind).ToArray();
        Assert.Equal(new[]
        {
            DiffLineKind.Header, DiffLineKind.Header, DiffLineKind.Hunk, DiffLineKind.Context, DiffLineKind.Context,
            DiffLineKind.Added, DiffLineKind.Removed, DiffLineKind.Added, DiffLineKind.Context, DiffLineKind.NoNewline,
        }, kinds);
        var first = diff.Lines[3];
        Assert.Equal((1, 1), (first.OldNumber!.Value, first.NewNumber!.Value));
        Assert.Equal("<script lang=\"ts\">", first.Text);
        var removed = diff.Lines[6];
        Assert.Equal(3, removed.OldNumber);
        Assert.Null(removed.NewNumber);
        var added = diff.Lines[7];
        Assert.Equal(4, added.NewNumber);
        Assert.Equal(5, diff.Lines[8].NewNumber);
        Assert.Equal(4, diff.Lines[8].OldNumber);
    }

    [Fact]
    public void HighlightsTheChangedWordOnly()
    {
        var diff = UnifiedDiff.Parse(Sample);
        var removed = diff.Lines[6];
        var added = diff.Lines[7];
        var span = Assert.Single(removed.Highlights);
        Assert.Equal("false", removed.Text.Substring(span.Start, span.Length));
        var newSpan = Assert.Single(added.Highlights);
        Assert.Equal("true", added.Text.Substring(newSpan.Start, newSpan.Length));
        // An added line with no removed partner has no intra-line highlight.
        Assert.Empty(diff.Lines[5].Highlights);
    }

    [Fact]
    public void RewrittenLinesGetNoHighlight()
    {
        var (old, @new) = UnifiedDiff.ChangedSpans("completely different", "nothing alike here!");
        Assert.Empty(old);
        Assert.Empty(@new);
    }

    [Fact]
    public void RemovedLineThatLooksLikeAHeaderStaysRemoved()
    {
        var diff = UnifiedDiff.Parse("@@ -1,2 +1,1 @@\n--- not a header\n context");
        Assert.Equal(DiffLineKind.Removed, diff.Lines[1].Kind);
        Assert.Equal("-- not a header", diff.Lines[1].Text);
    }

    [Fact]
    public void MultipleFilesAndCrlf()
    {
        var diff = UnifiedDiff.Parse("diff --git a/x b/x\r\n--- a/x\r\n+++ b/x\r\n@@ -10 +10 @@\r\n-a\r\n+b\r\ndiff --git a/y b/y\r\n--- a/y\r\n+++ b/y\r\n@@ -1 +1,2 @@\r\n x\r\n+y\r\n");
        Assert.Equal(2, diff.Additions);
        Assert.Equal(1, diff.Deletions);
        Assert.Equal(10, diff.Lines.First(l => l.Kind == DiffLineKind.Removed).OldNumber);
        Assert.Equal(DiffLineKind.Header, diff.Lines[6].Kind);
        Assert.Equal(2, diff.Lines.Last().NewNumber);
    }

    [Fact]
    public void LargeDiffParsesQuickly()
    {
        var builder = new StringBuilder("--- a/big.ts\n+++ b/big.ts\n");
        for (var hunk = 0; hunk < 2_000; hunk++)
        {
            builder.Append($"@@ -{hunk * 20 + 1},10 +{hunk * 20 + 1},10 @@\n");
            for (var i = 0; i < 4; i++) builder.Append($" const value{i} = compute({i}, options)\n");
            for (var i = 0; i < 3; i++) builder.Append($"-  return legacy{i}(value, {i})\n");
            for (var i = 0; i < 3; i++) builder.Append($"+  return modern{i}(value, {i}, signal)\n");
        }
        var text = builder.ToString();
        var watch = Stopwatch.StartNew();
        var diff = UnifiedDiff.Parse(text);
        watch.Stop();
        output.WriteLine($"Parsed {diff.Lines.Count} diff lines ({text.Length / 1024} KB) in {watch.Elapsed.TotalMilliseconds:F1} ms");
        Assert.Equal(6_000, diff.Additions);
        Assert.True(watch.Elapsed.TotalMilliseconds < 1_000);
    }
}

public class SyntaxTokenizerTests
{
    private static List<(string Text, SyntaxKind Kind)> Tokens(string code, string language) =>
        SyntaxTokenizer.Tokenize(code, language).Select(t => (code.Substring(t.Start, t.Length), t.Kind)).ToList();

    [Fact]
    public void TypeScriptKeywordsStringsCommentsNumbers()
    {
        var tokens = Tokens("const a = 'x' // note\nlet n = 42 /* b */", "ts");
        Assert.Contains(("const", SyntaxKind.Keyword), tokens);
        Assert.Contains(("'x'", SyntaxKind.String), tokens);
        Assert.Contains(("// note", SyntaxKind.Comment), tokens);
        Assert.Contains(("42", SyntaxKind.Number), tokens);
        Assert.Contains(("/* b */", SyntaxKind.Comment), tokens);
    }

    [Fact]
    public void JsonKeysAreProperties()
    {
        var tokens = Tokens("{ \"name\": \"d1v\", \"ok\": true }", "json");
        Assert.Contains(("\"name\"", SyntaxKind.Property), tokens);
        Assert.Contains(("\"d1v\"", SyntaxKind.String), tokens);
        Assert.Contains(("true", SyntaxKind.Keyword), tokens);
    }

    [Fact]
    public void HashInsideWordIsNotAComment()
    {
        var tokens = Tokens("color: a#fff\n# real comment", "yaml");
        Assert.DoesNotContain(tokens, t => t.Text.StartsWith("#fff"));
        Assert.Contains(("# real comment", SyntaxKind.Comment), tokens);
        Assert.Contains(("color", SyntaxKind.Property), tokens);
    }

    [Fact]
    public void MarkupTagNamesAndCSharpTypes()
    {
        Assert.Contains(("div", SyntaxKind.Property), Tokens("<div class=\"a\"></div>", "html"));
        var cs = Tokens("public sealed record Item(string Name);", "cs");
        Assert.Contains(("record", SyntaxKind.Keyword), cs);
        Assert.Contains(("Item", SyntaxKind.Type), cs);
    }

    [Fact]
    public void SqlKeywordsAnyCaseAndDiffLines()
    {
        Assert.Contains(("Select", SyntaxKind.Keyword), Tokens("Select * from t", "sql"));
        var diff = Tokens("@@ -1 +1 @@\n-a\n+b", "diff");
        Assert.Equal(new[] { SyntaxKind.Meta, SyntaxKind.Deleted, SyntaxKind.Inserted }, diff.Select(t => t.Kind));
    }

    [Fact]
    public void UnknownLanguageAndHugeInputHaveNoTokens()
    {
        Assert.Empty(SyntaxTokenizer.Tokenize("anything", "brainfuck"));
        Assert.Empty(SyntaxTokenizer.Tokenize(new string('a', SyntaxTokenizer.MaxLength + 1), "ts"));
    }

    [Fact]
    public void TokensAreOrderedAndInBounds()
    {
        var code = StreamingMarkdownTests.LongAnswer(3);
        var tokens = SyntaxTokenizer.Tokenize(code, "js");
        var last = 0;
        foreach (var token in tokens)
        {
            Assert.True(token.Start >= last && token.End <= code.Length);
            last = token.End;
        }
    }
}

public class DurationFormatTests
{
    [Theory]
    [InlineData(0, "0s")]
    [InlineData(42_900, "42s")]
    [InlineData(185_000, "3m 05s")]
    [InlineData(3_720_000, "1h 02m")]
    public void Compact(long ms, string expected)
    {
        DurationFormat.Language = "en-US";
        Assert.Equal(expected, DurationFormat.Compact(TimeSpan.FromMilliseconds(ms)));
    }

    // Regression: the Chinese UI showed the running step's elapsed time as "1m 37s".
    [Theory]
    [InlineData(0, "0 秒")]
    [InlineData(42_900, "42 秒")]
    [InlineData(97_000, "1 分 37 秒")]
    [InlineData(185_000, "3 分 05 秒")]
    [InlineData(3_720_000, "1 小时 02 分")]
    public void CompactChinese(long ms, string expected)
    {
        try
        {
            DurationFormat.Language = "zh-Hans";
            Assert.Equal(expected, DurationFormat.Compact(TimeSpan.FromMilliseconds(ms)));
        }
        finally { DurationFormat.Language = "en-US"; }
    }

    [Fact]
    public void ShownHidesSubSecond()
    {
        DurationFormat.Language = "en-US";
        Assert.Null(DurationFormat.Shown(TimeSpan.FromMilliseconds(999)));
        Assert.Equal("1s", DurationFormat.Shown(TimeSpan.FromSeconds(1)));
    }
}

/// <summary>Regression: rapid Copy clicks (or a recycled row) left a permanent check on the button.</summary>
public class FlashTrackerTests
{
    [Fact]
    public void RapidFlashesRestoreTheOriginalOnce()
    {
        var flashes = new FlashTracker();
        var first = flashes.Begin("copy", "copy-glyph");
        var second = flashes.Begin("copy", "check-glyph"); // clicked again while the check shows
        Assert.Null(flashes.End("copy", first));            // the first timer does not restore
        Assert.Equal("copy-glyph", flashes.End("copy", second));
        Assert.False(flashes.IsFlashing("copy"));
    }

    [Fact]
    public void ResetDropsFlashesOfRebuiltButtons()
    {
        var flashes = new FlashTracker();
        var generation = flashes.Begin("copy", "copy-glyph");
        flashes.Reset();
        Assert.Null(flashes.End("copy", generation));
        Assert.Equal("copy-glyph", flashes.End("copy", flashes.Begin("copy", "copy-glyph")));
    }
}
