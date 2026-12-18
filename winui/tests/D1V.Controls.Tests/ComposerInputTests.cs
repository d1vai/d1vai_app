using System.Xml.Linq;
using D1V.Controls.Text;

namespace D1V.Controls.Tests;

public class ComposerInputTests
{
    [Theory]
    [InlineData(false, false, false, ComposerKeyAction.Send)]
    [InlineData(true, false, false, ComposerKeyAction.InsertNewline)]
    [InlineData(false, true, false, ComposerKeyAction.Queue)]
    [InlineData(false, false, true, ComposerKeyAction.None)]
    public void EnterVariants(bool shift, bool control, bool alt, ComposerKeyAction expected)
    {
        Assert.Equal(expected, ComposerInput.Decide(ComposerKey.Enter, shift, control, alt, imeComposing: false, popupOpen: false));
    }

    [Fact]
    public void EnterDuringImeCompositionNeverSends()
    {
        Assert.Equal(ComposerKeyAction.None, ComposerInput.Decide(ComposerKey.Enter, false, false, false, imeComposing: true, popupOpen: false));
        Assert.Equal(ComposerKeyAction.None, ComposerInput.Decide(ComposerKey.Enter, false, true, false, imeComposing: true, popupOpen: true));
    }

    [Fact]
    public void PopupTakesArrowsEnterTabEscape()
    {
        Assert.Equal(ComposerKeyAction.SuggestionNext, ComposerInput.Decide(ComposerKey.Down, false, false, false, false, true));
        Assert.Equal(ComposerKeyAction.SuggestionPrevious, ComposerInput.Decide(ComposerKey.Up, false, false, false, false, true));
        Assert.Equal(ComposerKeyAction.SuggestionAccept, ComposerInput.Decide(ComposerKey.Enter, false, false, false, false, true));
        Assert.Equal(ComposerKeyAction.SuggestionAccept, ComposerInput.Decide(ComposerKey.Tab, false, false, false, false, true));
        Assert.Equal(ComposerKeyAction.SuggestionDismiss, ComposerInput.Decide(ComposerKey.Escape, false, false, false, false, true));
        // Shift+Enter still inserts a newline with the popup open.
        Assert.Equal(ComposerKeyAction.InsertNewline, ComposerInput.Decide(ComposerKey.Enter, true, false, false, false, true));
        Assert.Equal(ComposerKeyAction.None, ComposerInput.Decide(ComposerKey.Up, false, false, false, false, false));
    }

    [Theory]
    [InlineData("/rev", 4, '/', 0, "rev")]
    [InlineData("  /", 3, '/', 2, "")]
    [InlineData("look at @src/li", 15, '@', 8, "src/li")]
    [InlineData("@", 1, '@', 0, "")]
    [InlineData("请看 @文件", 6, '@', 3, "文件")]
    public void FindsTriggers(string text, int caret, char trigger, int start, string query)
    {
        Assert.Equal(new ComposerTrigger(trigger, start, query), ComposerInput.FindTrigger(text, caret));
    }

    [Theory]
    [InlineData("a/b", 3)]
    [InlineData("mail me@x", 9)]
    [InlineData("@done ", 6)]
    [InlineData("text /cmd", 9)]
    public void NoTriggerWhereItDoesNotApply(string text, int caret)
    {
        Assert.Null(ComposerInput.FindTrigger(text, caret));
    }

    [Fact]
    public void ApplyingASuggestionReplacesTheQuery()
    {
        var trigger = ComposerInput.FindTrigger("open @src/li now", 12)!.Value;
        var (text, caret) = ComposerInput.ApplySuggestion("open @src/li now", trigger, "@src/lib/pay.ts");
        Assert.Equal("open @src/lib/pay.ts now", text);
        Assert.Equal("open @src/lib/pay.ts ".Length, caret);

        var command = ComposerInput.FindTrigger("/re", 3)!.Value;
        Assert.Equal(("/review ", 8), ComposerInput.ApplySuggestion("/re", command, "/review"));
    }

    [Fact]
    public void SelectionWrapsAndHeightClamps()
    {
        Assert.Equal(0, ComposerInput.MoveSelection(-1, 1, 3));
        Assert.Equal(2, ComposerInput.MoveSelection(-1, -1, 3));
        Assert.Equal(0, ComposerInput.MoveSelection(2, 1, 3));
        Assert.Equal(2, ComposerInput.MoveSelection(0, -1, 3));
        Assert.Equal(-1, ComposerInput.MoveSelection(0, 1, 0));
        Assert.Equal(20 + 12, ComposerInput.TextBoxHeight(0, 20, 12));
        Assert.Equal(8 * 20 + 12, ComposerInput.TextBoxHeight(30, 20, 12));
    }

    [Fact]
    public void CanSendRules()
    {
        Assert.False(ComposerInput.CanSend("  \n", 0, false));
        Assert.True(ComposerInput.CanSend("  \n", 1, false));
        Assert.False(ComposerInput.CanSend("hi", 0, true));
    }

    [Fact]
    public void FilterRanksPrefixThenSubstringThenFuzzy()
    {
        var items = new[] { "compact", "review", "preview", "rename-everything" };
        Assert.Equal(new[] { "review", "preview", "rename-everything" }, ComposerInput.Filter(items, "rev", s => s).Take(3));
    }
}

public class StringResourceTests
{
    private static Dictionary<string, string> Load(string culture)
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Strings", culture, "Resources.resw");
        return XDocument.Load(path).Root!.Elements("data").ToDictionary(e => (string)e.Attribute("name")!, e => (string)e.Element("value")!);
    }

    [Fact]
    public void EnglishAndChineseHaveTheSameKeys()
    {
        var en = Load("en-US");
        var zh = Load("zh-Hans");
        Assert.True(en.Count > 50);
        Assert.Empty(en.Keys.Except(zh.Keys));
        Assert.Empty(zh.Keys.Except(en.Keys));
        Assert.All(zh, pair => Assert.False(string.IsNullOrWhiteSpace(pair.Value), pair.Key));
    }

    [Fact]
    public void FormatPlaceholdersMatch()
    {
        var en = Load("en-US");
        var zh = Load("zh-Hans");
        foreach (var (key, value) in en)
        {
            for (var i = 0; i < 4; i++)
                Assert.True(value.Contains($"{{{i}}}") == zh[key].Contains($"{{{i}}}"), $"{key} placeholder {{{i}}}");
        }
    }
}
