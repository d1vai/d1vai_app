using D1V.Core.Protocol;
using D1V.Workbench.Onboarding;
using D1V.Workbench.Settings;

namespace D1V.Workbench.Tests;

/// <summary>The rules behind the settings and sign-in screens: card layout, usage labels, the shortcut recorder, the terms links.</summary>
public sealed class SettingsDesignTests
{
    [Theory]
    [InlineData(760, 20, 300, false)] // the diagnostics buttons beside their text at full width
    [InlineData(540, 20, 300, true)]  // under it in the default window
    [InlineData(336, 20, 240, true)]  // a text box at the minimum window width
    [InlineData(336, 20, 80, false)]  // a switch stays at the right
    [InlineData(0, 20, 300, false)]   // not laid out yet
    public void AControlMovesUnderItsTextWhenTheCardIsNarrow(double card, double icon, double control, bool stacked) =>
        Assert.Equal(stacked, SettingsLayoutRules.StacksControl(card, icon, control));

    [Fact]
    public void LimitLabelsAndAccountNamesAreReadable()
    {
        Assert.DoesNotContain("5h", UsageText.Period("5h"));
        Assert.Contains("5", UsageText.Period("5h"));
        Assert.Contains("7", UsageText.Period("weekly"));
        Assert.Equal("monthly", UsageText.Period("monthly"));
        Assert.NotEqual("default", UsageText.Account("default"));
        Assert.Equal("work", UsageText.Account("work"));
        var window = new LocalAgentUsage.Window("7d", 5, "Claude and GPT");
        Assert.Contains(UsageText.Group("Claude and GPT"), UsageText.Window(window));
        Assert.DoesNotContain("7d", UsageText.Window(window));
    }

    [Theory]
    [InlineData('D', true, true, false, false, ShortcutKeyKind.Accept, "Ctrl+Alt+D")]
    [InlineData(0x20, false, false, true, true, ShortcutKeyKind.Accept, "Shift+Win+Space")]
    [InlineData(0x7B, false, true, false, false, ShortcutKeyKind.Accept, "Alt+F12")]
    [InlineData(0x11, true, false, false, false, ShortcutKeyKind.Pending, "Ctrl")]
    [InlineData('D', false, false, false, false, ShortcutKeyKind.Invalid, "")]
    [InlineData('D', false, false, true, false, ShortcutKeyKind.Invalid, "")]
    [InlineData(0x1B, false, false, false, false, ShortcutKeyKind.Cancel, "")]
    [InlineData(0x08, false, false, false, false, ShortcutKeyKind.Clear, "")]
    [InlineData(0x09, false, false, true, false, ShortcutKeyKind.Leave, "")]
    public void TheRecorderReadsKeys(int key, bool control, bool alt, bool shift, bool win, ShortcutKeyKind kind, string text)
    {
        var press = ShortcutRecording.Press(key, control, alt, shift, win);
        Assert.Equal(kind, press.Kind);
        Assert.Equal(text, press.Text);
    }

    [Theory]
    [InlineData("By continuing you agree to the D1V {0} and {1}.", "By continuing you agree to the D1V Terms and Privacy.")]
    [InlineData("继续即表示你同意 D1V 的{0}和{1}。", "继续即表示你同意 D1V 的Terms和Privacy。")]
    public void TheTermsLineHasTwoLinks(string format, string expected)
    {
        var parts = TermsText.Parts(format, "Terms", "Privacy");
        Assert.Equal(expected, string.Concat(parts.Select(p => p.Text)));
        Assert.Equal([TermsText.Terms, TermsText.Privacy], parts.Select(p => p.Url).OfType<Uri>());
    }
}
