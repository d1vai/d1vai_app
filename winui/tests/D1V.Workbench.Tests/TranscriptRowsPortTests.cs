using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Workbench.Composer;
using D1V.Workbench.Conversation;
using Xunit;

namespace D1V.Workbench.Tests;

public sealed class TranscriptRowsPortTests
{
    [Theory]
    [InlineData("I will read the file. Then", "I will read the file.")]
    [InlineData("**Checking** main.dart for 2.0.7", null)]
    [InlineData("1. Look\n- Read the `config` file\nand", "Read the config file")]
    [InlineData("先看一下配置文件。然后", "先看一下配置文件。")]
    public void TheLiveLineTellsTheLatestFinishedSentence(string thought, string? headline) =>
        Assert.Equal(headline, LiveReasoning.Headline(thought));

    [Fact]
    public void AScrollUpLetsGoEvenNextToTheEnd()
    {
        var follow = new TranscriptFollow { RequiresUserInput = true };
        follow.Update(new TranscriptFollow.Position(500, 500, 1100), userIsScrolling: false);
        follow.Update(new TranscriptFollow.Position(490, 500, 1100), userIsScrolling: true);
        Assert.False(follow.IsFollowing);
    }

    [Theory]
    [InlineData(false, true, false, true)]
    [InlineData(false, false, true, true)]
    [InlineData(true, true, false, false)]
    [InlineData(false, false, false, false)]
    public void APictureWithoutTextIsAttached(bool text, bool bitmap, bool files, bool attaches) =>
        Assert.Equal(attaches, ComposerPaste.OnlyAttachments(text, bitmap, files));
}
