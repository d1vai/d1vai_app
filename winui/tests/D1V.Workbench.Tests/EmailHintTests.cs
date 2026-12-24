using D1V.Workbench.Onboarding;

namespace D1V.Workbench.Tests;

/// <summary>The sign-in email hint: never while the user is still typing, and gone once the address is valid.</summary>
public sealed class EmailHintTests
{
    [Theory]
    [InlineData("a")]
    [InlineData("alex@")]
    [InlineData("alex@example")]
    public void NoHintWhileTypingBeforeTheBoxIsLeft(string text)
    {
        Assert.False(EmailHint.Visible(text, touched: false));
    }

    [Theory]
    [InlineData("alex")]
    [InlineData("alex@example")]
    [InlineData("alex@@example.com")]
    public void HintForAnInvalidAddressOnceTheBoxIsLeftOrEnterIsPressed(string text)
    {
        Assert.True(EmailHint.Visible(text, touched: true));
    }

    [Theory]
    [InlineData("alex@example.com")]
    [InlineData("  alex@example.com ")]
    public void NoHintForAValidAddress(string text)
    {
        Assert.False(EmailHint.Visible(text, touched: true));
        Assert.False(EmailHint.Visible(text, touched: false));
    }

    [Fact]
    public void NoHintForAnEmptyBox()
    {
        Assert.False(EmailHint.Visible("", touched: true));
        Assert.False(EmailHint.Visible("   ", touched: true));
    }
}
