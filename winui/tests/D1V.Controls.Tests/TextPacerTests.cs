using D1V.Controls.Text;

namespace D1V.Controls.Tests;

public sealed class TextPacerTests
{
    [Fact]
    public void ANewerTextWaitsItsTurnAndOnlyTheNewestIsShown()
    {
        var start = DateTimeOffset.UnixEpoch.AddDays(1);
        var pacer = new TextPacer(TimeSpan.FromSeconds(0.6));
        Assert.Null(pacer.Offer("Reading a", start));
        Assert.Equal(TimeSpan.FromSeconds(0.5), pacer.Offer("Reading b", start.AddSeconds(0.1)));
        pacer.Offer("Reading c", start.AddSeconds(0.2));
        Assert.Equal("Reading a", pacer.Shown);
        Assert.True(pacer.Take(start.AddSeconds(0.6)));
        Assert.Equal("Reading c", pacer.Shown);
        // Back to what is shown: nothing waits any more.
        pacer.Offer("Reading d", start.AddSeconds(0.7));
        pacer.Offer("Reading c", start.AddSeconds(0.8));
        Assert.False(pacer.Take(start.AddSeconds(1.3)));
    }
}
