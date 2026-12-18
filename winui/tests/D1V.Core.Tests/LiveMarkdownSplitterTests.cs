using D1V.Core.Transcript;

namespace D1V.Core.Tests;

/// <summary>
/// Port of LiveMarkdownSplitterTests.swift. The Swift test checks parse(settled) + parse(rest) ==
/// parse(whole) with the app's Markdown parser; Core has no parser (the WinUI layer brings one), so
/// this port checks the cut's own rules on the same documents: every cut is at the start of a line
/// after a blank line, outside any fence, not indented, not a list item, and never moves back.
/// </summary>
public class LiveMarkdownSplitterTests
{
    private static readonly string[] Blocks =
    [
        "## Heading\n\nA paragraph with `code` and **bold** text that runs on for a while.",
        "1. first item\n2. second item\n\n3. third item after a blank line\n   continued under it",
        "- bullet\n\n  indented paragraph in the bullet\n- another",
        "```swift\nlet a = 1\n\n\nlet b = 2\n```",
        "> quoted line\n> more quote\n\n> another quote",
        "| a | b |\n| --- | --- |\n| 1 | 2 |",
        "Lazy list:\n* one\nlazy continuation\n\nAfter the list.",
        "~~~\nfence with tildes\n\n~~~~",
        "---",
        "```\nunterminated at the end of a block but closed later\n\n```",
    ];

    private static LocalLiveStream NewStream() => new(new LocalLiveStreamKey("t", ["main"], D1V.Core.Protocol.LocalStreamChannel.Text), "");

    /// <summary>The offsets where a cut is allowed, by the CommonMark block rules the splitter relies on.</summary>
    private static HashSet<int> AllowedCuts(string text)
    {
        var allowed = new HashSet<int> { 0 };
        var lines = text.Split('\n');
        var offset = 0;
        var inFence = false;
        var fenceChar = '\0';
        var fenceLength = 0;
        var blankBefore = false;
        foreach (var line in lines)
        {
            var trimmed = line.Trim(' ');
            if (inFence)
            {
                if (trimmed.Length >= fenceLength && trimmed.All(c => c == fenceChar)) inFence = false;
            }
            else if (trimmed.Length == 0)
            {
                blankBefore = true;
                offset += line.Length + 1;
                continue;
            }
            else
            {
                var isList = line.StartsWith("- ") || line.StartsWith("* ") || line.StartsWith("+ ") ||
                             (char.IsAsciiDigit(line[0]) && (line.Contains(". ") || line.Contains(") ")));
                if (blankBefore && line[0] != ' ' && !isList) allowed.Add(offset);
                foreach (var c in "`~")
                {
                    var run = trimmed.TakeWhile(x => x == c).Count();
                    if (run >= 3) { inFence = true; fenceChar = c; fenceLength = run; }
                }
            }
            blankBefore = false;
            offset += line.Length + 1;
        }
        return allowed;
    }

    private static void AssertCutsAreSafe(string document, int chunk)
    {
        var stream = NewStream();
        var allowed = AllowedCuts(document);
        var moved = false;
        var last = 0;
        for (var start = 0; start < document.Length; start += chunk)
        {
            stream.Append(document.Substring(start, Math.Min(chunk, document.Length - start)));
            Assert.True(stream.SettledLength >= last, "the cut never moves back");
            last = stream.SettledLength;
            if (stream.SettledLength > 0)
            {
                moved = true;
                Assert.Contains(stream.SettledLength, allowed);
                Assert.True(stream.Length - stream.SettledLength >= 0);
            }
            Assert.Equal(stream.Text, stream.SettledText + stream.UnsettledText);
        }
        Assert.Equal(document, stream.Text);
        Assert.True(moved, "never settled");
    }

    [Theory]
    [InlineData(3)]
    [InlineData(20)]
    [InlineData(131)]
    public void CutsKeepTheBlocksOfTheWholeText(int chunk)
    {
        var document = "";
        for (var round = 0; round < 30; round++)
            document += Blocks[round % Blocks.Length] + "\n\n" + string.Concat(Enumerable.Repeat($"Filler sentence number {round}. ", 12)) + "\n\n";
        AssertCutsAreSafe(document, chunk);
    }

    [Fact]
    public void AnOpenFenceIsNeverCut()
    {
        var stream = NewStream();
        const string intro = "Intro paragraph.\n\n";
        stream.Append(intro + "```\n");
        for (var index = 0; index < 400; index++) stream.Append($"line {index}\n\nmore\n");
        // At most before the fence: never inside it.
        Assert.Equal(intro.Length, stream.SettledLength);
        Assert.Equal(intro + "```\n" + string.Concat(Enumerable.Range(0, 400).Select(i => $"line {i}\n\nmore\n")), stream.Text);
    }

    [Fact]
    public void CarriageReturnsAndTabsTurnCuttingOff()
    {
        var stream = NewStream();
        stream.Append("a\r\n\r\n");
        for (var index = 0; index < 400; index++) stream.Append($"Paragraph {index} with enough words.\n\n");
        Assert.Equal(0, stream.SettledLength);
    }

    [Fact]
    public void ShortTailsAreNotCut()
    {
        var stream = NewStream();
        stream.Append("One.\n\nTwo.\n\nThree.\n");
        Assert.Equal(0, stream.SettledLength); // under the minimum tail the whole text is parsed
    }
}
