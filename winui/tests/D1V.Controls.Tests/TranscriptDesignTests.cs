using D1V.Controls.Text;

namespace D1V.Controls.Tests;

/// <summary>The non-visual rules of the transcript's cards: middle ellipsis and the approval diff's height.</summary>
public class TranscriptDesignTests
{
    private static Func<string, bool> Within(int characters) => s => s.Length <= characters;

    [Fact]
    public void APathThatFitsIsLeftAlone() =>
        Assert.Equal("src/lib/a.ts", MiddleEllipsis.Fit("src/lib/a.ts", Within(40)));

    [Fact]
    public void ALongPathKeepsItsStartAndItsFileName()
    {
        var shown = MiddleEllipsis.Fit("src/lib/components/checkout/payments/PayButtons.svelte", Within(31));
        Assert.Equal(31, shown.Length);
        Assert.StartsWith("src/", shown);
        Assert.EndsWith("PayButtons.svelte", shown);
        Assert.Contains("…", shown);
    }

    [Fact]
    public void NoRoomLeavesOnlyTheEllipsis() => Assert.Equal("…", MiddleEllipsis.Fit("abcdef", Within(0)));

    [Fact]
    public void ASurrogatePairIsNeverSplit()
    {
        var text = string.Concat(Enumerable.Repeat("文件\U0001F4C1", 12));
        for (var kept = 0; kept < text.Length; kept++)
        {
            var shown = MiddleEllipsis.Cut(text, kept);
            for (var i = 0; i < shown.Length; i++)
            {
                if (char.IsHighSurrogate(shown[i])) Assert.True(i + 1 < shown.Length && char.IsLowSurrogate(shown[i + 1]));
                if (char.IsLowSurrogate(shown[i])) Assert.True(i > 0 && char.IsHighSurrogate(shown[i - 1]));
            }
        }
    }

    [Theory]
    [InlineData(0, 260)]     // not laid out yet
    [InlineData(900, 260)]   // a tall window: the Mac's cap
    [InlineData(440, 180)]   // a short one: the buttons stay in view
    [InlineData(200, 96)]    // never so low that the diff cannot be read
    public void TheApprovalDiffLeavesRoomForItsButtons(double viewport, double height) =>
        Assert.Equal(height, ApprovalCardRules.DiffHeight(viewport));
}
