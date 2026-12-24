using D1V.Controls.Text;

namespace D1V.Controls.Tests;

public class TranscriptRound2Tests
{
    [Fact]
    public void CodeAtTheStartOfALineStaysInsideTheColumn()
    {
        var pill = Assert.Single(CodePills.Layout([new(0, 0, 100, 20)], 13.5, 400));
        Assert.Equal(0, pill.Left);
        Assert.True(pill.Right <= 100);
        // Lower than the line, so pills of two lines never touch.
        Assert.True(pill.Height < 20);
    }

    [Fact]
    public void CodeInTheMiddleHasRoomOnBothSides()
    {
        var pill = Assert.Single(CodePills.Layout([new(50, 20, 120, 22)], 13.5, 400));
        Assert.True(pill.Left < 50 && pill.Right < 120 && pill.Right > 110);
    }

    [Fact]
    public void WrappedCodeGetsOnePillPerLine()
    {
        var pills = CodePills.Layout([new(360, 0, 368, 22), new(368, 0, 398, 22), new(0, 22, 8, 22), new(8, 22, 40, 22)], 13.5, 400);
        Assert.Equal(2, pills.Count);
        Assert.True(pills[0].Right <= 400);
        Assert.Equal(0, pills[1].Left);
        Assert.True(pills[0].Top + pills[0].Height <= pills[1].Top);
    }

    [Theory]
    [InlineData("abc", 2)]
    [InlineData("a", 0)]
    [InlineData("a\U0001F600", 1)]
    public void TheLastCharacterStaysWhole(string text, int start) => Assert.Equal(start, CodePills.LastElementStart(text));

    private const string Families = "Segoe UI, Microsoft YaHei UI, Yu Gothic UI, Malgun Gothic";

    [Theory]
    [InlineData("これは日本語です", "Segoe UI, Yu Gothic UI, Microsoft YaHei UI, Malgun Gothic")]
    [InlineData("한국어", "Segoe UI, Malgun Gothic, Microsoft YaHei UI, Yu Gothic UI")]
    [InlineData("这是中文・没有假名ー", Families)]
    [InlineData("English", Families)]
    public void KanaAndHangulTakeTheirOwnFontsFirst(string text, string expected) => Assert.Equal(expected, ScriptFonts.Order(Families, text));

    [Theory]
    [InlineData(@"C:\a\shot.PNG", true)]
    [InlineData(@"C:\a\notes.md", true)]
    [InlineData(@"C:\a\run.bat", false)]
    [InlineData(@"C:\a\setup.exe. ", false)]
    [InlineData(@"C:\a\page.html", false)]
    [InlineData(@"C:\a\noextension", false)]
    public void OnlyFilesThatAreJustReadOpenDirectly(string path, bool opens)
    {
        // Path splitting follows the OS; the tests also run on a Mac.
        Assert.Equal(opens, AttachmentOpen.OpensDirectly(path.Replace('\\', '/')));
    }
}
