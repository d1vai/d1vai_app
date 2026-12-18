using D1V.Controls.Text;
using B = D1V.Controls.Text.MarkdownBlock;

namespace D1V.Controls.Tests;

public class MarkdownDocumentTests
{
    [Fact]
    public void ParsesHeadingsParagraphsAndRules()
    {
        var blocks = MarkdownDocument.Parse("# Title #\n\nFirst line\nsecond line\n\n---\n\n### Small");
        Assert.Equal(4, blocks.Count);
        Assert.Equal(new B.Heading(1, "Title"), blocks[0]);
        Assert.Equal(new B.Paragraph("First line\nsecond line"), blocks[1]);
        Assert.IsType<B.Rule>(blocks[2]);
        Assert.Equal(new B.Heading(3, "Small"), blocks[3]);
    }

    [Fact]
    public void HashWithoutSpaceIsNotAHeading()
    {
        Assert.Equal(new B.Paragraph("#hashtag"), Assert.Single(MarkdownDocument.Parse("#hashtag")));
    }

    [Fact]
    public void ParsesFencedCodeWithLanguageAndOpenFence()
    {
        var closed = Assert.IsType<B.Code>(Assert.Single(MarkdownDocument.Parse("```ts\nconst a = 1\n```")));
        Assert.Equal("ts", closed.Language);
        Assert.Equal("const a = 1", closed.Text);
        Assert.True(closed.Closed);

        var open = Assert.IsType<B.Code>(Assert.Single(MarkdownDocument.Parse("~~~\nstill streaming")));
        Assert.Null(open.Language);
        Assert.False(open.Closed);
        Assert.Equal("still streaming", open.Text);
    }

    [Fact]
    public void InlineTripleBackticksAreNotAFence()
    {
        Assert.IsType<B.Paragraph>(Assert.Single(MarkdownDocument.Parse("```code``` inline")));
    }

    [Fact]
    public void ParsesNestedListsAndTasks()
    {
        var list = Assert.IsType<B.List>(Assert.Single(MarkdownDocument.Parse("- [x] done\n- [ ] todo\n  - nested\n- plain")));
        Assert.False(list.Ordered);
        Assert.Equal(3, list.Items.Count);
        Assert.True(list.Items[0].Checked);
        Assert.False(list.Items[1].Checked);
        Assert.Null(list.Items[2].Checked);
        var nested = Assert.IsType<B.List>(list.Items[1].Blocks[1]);
        Assert.Equal(new B.Paragraph("nested"), Assert.Single(nested.Items).Blocks[0]);
    }

    [Fact]
    public void OrderedListKeepsStartNumber()
    {
        var list = Assert.IsType<B.List>(Assert.Single(MarkdownDocument.Parse("3. three\n4. four")));
        Assert.True(list.Ordered);
        Assert.Equal(3, list.Start);
        Assert.Equal(2, list.Items.Count);
    }

    [Fact]
    public void ParsesQuotesRecursively()
    {
        var quote = Assert.IsType<B.Quote>(Assert.Single(MarkdownDocument.Parse("> outer\n> > inner")));
        Assert.Equal(new B.Paragraph("outer"), quote.Blocks[0]);
        Assert.IsType<B.Quote>(quote.Blocks[1]);
    }

    [Fact]
    public void ParsesTablesWithAlignmentAndEscapedPipes()
    {
        var table = Assert.IsType<B.Table>(Assert.Single(MarkdownDocument.Parse(
            "| Name | Size | Note |\n|:-----|-----:|:----:|\n| a | 1 | x \\| y |\n| `b|c` | 2 |")));
        Assert.Equal(new[] { "Name", "Size", "Note" }, table.Header);
        Assert.Equal(new[] { MarkdownTableAlignment.Leading, MarkdownTableAlignment.Trailing, MarkdownTableAlignment.Center }, table.Alignments);
        Assert.Equal("x | y", table.Rows[0][2]);
        Assert.Equal("`b|c`", table.Rows[1][0]);
        Assert.Equal("", table.Rows[1][2]);
    }

    [Fact]
    public void HalfWrittenTableStaysAParagraph()
    {
        Assert.IsType<B.Paragraph>(Assert.Single(MarkdownDocument.Parse("| a | b |\n|--")));
    }

    [Fact]
    public void ImageAloneIsAnImageBlock()
    {
        Assert.Equal(new B.Image("https://x.test/a.png", "Shot"), Assert.Single(MarkdownDocument.Parse("![Shot](https://x.test/a.png \"title\")")));
    }

    [Fact]
    public void ChineseAndEmojiPassThrough()
    {
        var blocks = MarkdownDocument.Parse("## 结论 🎉\n\n已修复 **六个** 链接。");
        Assert.Equal(new B.Heading(2, "结论 🎉"), blocks[0]);
        Assert.Equal(new B.Paragraph("已修复 **六个** 链接。"), blocks[1]);
    }

    [Fact]
    public void ParsesAreStructurallyEqual()
    {
        const string text = "- a\n- b\n\n| x |\n|---|\n| 1 |\n\n> q";
        Assert.Equal(MarkdownDocument.Parse(text), MarkdownDocument.Parse(text));
    }
}

public class MarkdownInlineTests
{
    [Fact]
    public void ParsesEmphasisCodeAndLinks()
    {
        var runs = MarkdownInline.Parse("Use **bold**, *it*, `code`, ~~old~~ and [docs](https://d1v.ai/docs).");
        Assert.Contains(new InlineRun("bold", InlineStyle.Bold), runs);
        Assert.Contains(new InlineRun("it", InlineStyle.Italic), runs);
        Assert.Contains(new InlineRun("code", InlineStyle.Code), runs);
        Assert.Contains(new InlineRun("old", InlineStyle.Strikethrough), runs);
        Assert.Contains(new InlineRun("docs", InlineStyle.None, "https://d1v.ai/docs"), runs);
        Assert.Equal("Use bold, it, code, old and docs.", MarkdownInline.PlainText("Use **bold**, *it*, `code`, ~~old~~ and [docs](https://d1v.ai/docs)."));
    }

    [Fact]
    public void BoldInsideLinkAndNestedEmphasis()
    {
        var runs = MarkdownInline.Parse("[**strong link**](https://a.test) ***both***");
        Assert.Equal(new InlineRun("strong link", InlineStyle.Bold, "https://a.test"), runs[0]);
        Assert.Contains(new InlineRun("both", InlineStyle.Bold | InlineStyle.Italic), runs);
    }

    [Fact]
    public void UnmatchedDelimitersStayLiteral()
    {
        Assert.Equal("2 * 3 = 6 and a_b_c and **open", MarkdownInline.PlainText("2 * 3 = 6 and a_b_c and **open"));
    }

    [Fact]
    public void CodeSpanKeepsMarkdownLiteral()
    {
        var runs = MarkdownInline.Parse("`**not bold**`");
        Assert.Equal(new InlineRun("**not bold**", InlineStyle.Code), Assert.Single(runs));
    }

    [Fact]
    public void BareUrlsAndAutolinks()
    {
        var runs = MarkdownInline.Parse("See https://example.com/a_(b). Or <mailto:x@y.z> or <a@b.c>.");
        Assert.Contains(new InlineRun("https://example.com/a_(b)", InlineStyle.None, "https://example.com/a_(b)"), runs);
        Assert.Contains(runs, r => r.Link == "mailto:x@y.z");
        Assert.Contains(runs, r => r.Link == "mailto:a@b.c");
    }

    [Fact]
    public void EscapesAndImages()
    {
        Assert.Equal("*literal* [x]", MarkdownInline.PlainText("\\*literal\\* \\[x\\]"));
        var image = Assert.Single(MarkdownInline.Parse("![logo](https://x.test/l.png)"));
        Assert.Equal("https://x.test/l.png", image.Link);
        Assert.Equal("logo", image.Text);
    }

    [Fact]
    public void NestedAndPartialEmphasis()
    {
        var runs = MarkdownInline.Parse("*a **b** c* and ***x* y**");
        Assert.Equal(new InlineRun("a ", InlineStyle.Italic), runs[0]);
        Assert.Equal(new InlineRun("b", InlineStyle.Italic | InlineStyle.Bold), runs[1]);
        Assert.Contains(new InlineRun("x", InlineStyle.Italic | InlineStyle.Bold), runs);
        Assert.Contains(new InlineRun(" y", InlineStyle.Bold), runs);
        Assert.Equal("a b c and x y", MarkdownInline.PlainText("*a **b** c* and ***x* y**"));
        Assert.Equal("**open [x] (y) `z <w", MarkdownInline.PlainText("**open [x] (y) `z <w"));
    }

    /// <summary>
    /// Security: agent text must not stall the UI thread (and with it approvals). The parser's work
    /// is counted, not timed: doubling the input must not much more than double the work.
    /// </summary>
    [Theory]
    [InlineData("*a ")]
    [InlineData("**a ")]
    [InlineData("_a ")]
    [InlineData("~~a ")]
    [InlineData("a* ")]
    [InlineData("*_")]
    [InlineData("[")]
    [InlineData("[a](")]
    [InlineData("](")]
    [InlineData("<")]
    [InlineData("<a")]
    [InlineData("`")]
    [InlineData("`a`` ")]
    [InlineData("``a` ")]
    [InlineData("http://x.y/))))")]
    [InlineData("![")]
    [InlineData("*[a](b)")]
    public void WorkGrowsLinearly(string unit)
    {
        long Work(int length)
        {
            var text = string.Concat(Enumerable.Repeat(unit, length / unit.Length));
            MarkdownInline.Parse(text);
            return MarkdownInline.LastWork;
        }
        var small = Work(10_000);
        var large = Work(20_000);
        Assert.True(large <= small * 2.3, $"{unit}: {small} steps for 10k, {large} for 20k");
        Assert.True(large <= 20_000 * 40, $"{unit}: {large} steps for 20k characters");
    }

    [Fact]
    public void HugeBlocksAreShownWithoutParsingPastTheCap()
    {
        var text = string.Concat(Enumerable.Repeat("*a ", 100_000));
        var runs = MarkdownInline.Parse(text);
        Assert.Equal(text, string.Concat(runs.Select(r => r.Text)));
        Assert.True(MarkdownInline.LastWork <= MarkdownInline.MaxParsedLength * 40L);
    }

    [Fact]
    public void CjkTextIsUntouched()
    {
        Assert.Equal("你好，世界 👋", MarkdownInline.PlainText("你好，**世界** 👋"));
    }
}

public class LinkSafetyTests
{
    [Theory]
    [InlineData("https://d1v.ai", true)]
    [InlineData("http://localhost:3000/x", true)]
    [InlineData("mailto:dev@example.com", true)]
    [InlineData("file:///C:/Windows/System32/calc.exe", false)]
    [InlineData("javascript:alert(1)", false)]
    [InlineData("ms-settings:privacy", false)]
    [InlineData("../setup.md", false)]
    [InlineData("", false)]
    [InlineData("https://", false)]
    public void OnlyWebAndMailLinksOpen(string target, bool openable)
    {
        Assert.Equal(openable, LinkSafety.IsOpenable(target));
    }
}
