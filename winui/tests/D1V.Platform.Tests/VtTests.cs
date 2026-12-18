using D1V.Platform.Terminal.Vt;

namespace D1V.Platform.Tests;

public class VtTests
{
    private static (TerminalScreen Screen, VtParser Parser) Make(int cols = 20, int rows = 5, int scrollback = 100)
    {
        var screen = new TerminalScreen(cols, rows, scrollback);
        return (screen, new VtParser(screen));
    }

    [Fact]
    public void PrintsTextAndMovesCursor()
    {
        var (s, p) = Make();
        p.Feed("hello");
        Assert.Equal("hello", s.GetScreenLine(0).ToText());
        Assert.Equal(5, s.CursorX);
        Assert.Equal(0, s.CursorY);
    }

    [Fact]
    public void CarriageReturnAndLineFeed()
    {
        var (s, p) = Make();
        p.Feed("ab\r\ncd");
        Assert.Equal("ab", s.GetScreenLine(0).ToText());
        Assert.Equal("cd", s.GetScreenLine(1).ToText());
    }

    [Fact]
    public void AutoWrapMarksSoftWrapAndPendingWrapDefersToNextPrint()
    {
        var (s, p) = Make(cols: 5);
        p.Feed("abcde");
        Assert.Equal(4, s.CursorX); // pending wrap: cursor stays on the last column
        Assert.Equal(0, s.CursorY);
        p.Feed("f");
        Assert.True(s.GetScreenLine(0).Wrapped);
        Assert.Equal("f", s.GetScreenLine(1).ToText());
    }

    [Fact]
    public void UtfEightSplitAcrossFeedsIsDecoded()
    {
        var (s, p) = Make();
        var bytes = "中文"u8.ToArray();
        p.Feed(bytes.AsSpan(0, 2));
        p.Feed(bytes.AsSpan(2));
        Assert.Equal("中文", s.GetScreenLine(0).ToText());
        Assert.Equal(4, s.CursorX); // two wide characters
    }

    [Fact]
    public void WideCharacterOccupiesTwoCells()
    {
        var (s, p) = Make();
        p.Feed("a中b");
        var line = s.GetScreenLine(0);
        Assert.True((line.Cells[1].Flags & CellFlags.Wide) != 0);
        Assert.True((line.Cells[2].Flags & CellFlags.WideTrail) != 0);
        Assert.Equal('b', line.Cells[3].Code);
    }

    [Fact]
    public void WideCharacterAtLastColumnWrapsFirst()
    {
        var (s, p) = Make(cols: 3);
        p.Feed("ab中");
        Assert.Equal("ab", s.GetScreenLine(0).ToText());
        Assert.Equal("中", s.GetScreenLine(1).ToText());
    }

    [Fact]
    public void CombiningMarkJoinsPreviousCell()
    {
        var (s, p) = Make();
        p.Feed("e\u0301x");
        Assert.Equal("e\u0301x", s.GetScreenLine(0).ToText());
        Assert.Equal(2, s.CursorX);
    }

    [Fact]
    public void CursorPositionAndEraseInLine()
    {
        var (s, p) = Make();
        p.Feed("0123456789");
        p.Feed("\x1b[1;4H\x1b[K");
        Assert.Equal("012", s.GetScreenLine(0).ToText());
        p.Feed("\x1b[3;2HX");
        Assert.Equal(" X", s.GetScreenLine(2).ToText());
    }

    [Fact]
    public void EraseDisplayClearsScreenAndThreeClearsScrollback()
    {
        var (s, p) = Make(rows: 2);
        p.Feed("a\r\nb\r\nc");
        Assert.Equal(1, s.ScrollbackCount);
        p.Feed("\x1b[2J");
        Assert.Equal("", s.ScreenText().Trim());
        p.Feed("\x1b[3J");
        Assert.Equal(0, s.ScrollbackCount);
    }

    [Fact]
    public void ScrollingPushesToScrollbackWithLimit()
    {
        var (s, p) = Make(rows: 2, scrollback: 3);
        for (var i = 0; i < 400; i++) p.Feed($"{i}\r\n");
        Assert.InRange(s.ScrollbackCount, 3, 3 + 256);
        Assert.Equal("399", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void ScrollRegionKeepsLinesOutsideIt()
    {
        var (s, p) = Make(rows: 4);
        p.Feed("top\r\n1\r\n2\r\nbottom");
        p.Feed("\x1b[2;3r"); // region rows 2-3
        p.Feed("\x1b[3;1H\n"); // LF at bottom of region scrolls the region only
        Assert.Equal("top", s.GetScreenLine(0).ToText());
        Assert.Equal("2", s.GetScreenLine(1).ToText());
        Assert.Equal("", s.GetScreenLine(2).ToText());
        Assert.Equal("bottom", s.GetScreenLine(3).ToText());
        Assert.Equal(0, s.ScrollbackCount); // region scrolls never reach scrollback
    }

    [Fact]
    public void SgrColoursAndAttributes()
    {
        var (s, p) = Make();
        p.Feed("\x1b[1;31mA\x1b[38;5;200mB\x1b[38;2;1;2;3;48;2;4;5;6mC\x1b[0mD\x1b[38:2::7:8:9mE");
        var c = s.GetScreenLine(0).Cells;
        Assert.True((c[0].Flags & CellFlags.Bold) != 0);
        Assert.Equal(TermColor.Indexed(1), c[0].Foreground);
        Assert.Equal(TermColor.Indexed(200), c[1].Foreground);
        Assert.Equal(TermColor.Rgb(1, 2, 3), c[2].Foreground);
        Assert.Equal(TermColor.Rgb(4, 5, 6), c[2].Background);
        Assert.Equal(TermColor.Default, c[3].Foreground);
        Assert.Equal(CellFlags.None, c[3].Flags);
        Assert.Equal(TermColor.Rgb(7, 8, 9), c[4].Foreground);
    }

    [Fact]
    public void BrightColours()
    {
        var (s, p) = Make();
        p.Feed("\x1b[92;104mX");
        var cell = s.GetScreenLine(0).Cells[0];
        Assert.Equal(TermColor.Indexed(10), cell.Foreground);
        Assert.Equal(TermColor.Indexed(12), cell.Background);
    }

    [Fact]
    public void AlternateScreenSavesAndRestoresPrimary()
    {
        var (s, p) = Make(rows: 3);
        p.Feed("shell$ ");
        p.Feed("\x1b[?1049h");
        Assert.True(s.IsAlternateScreen);
        p.Feed("\u001b[Hvim");
        Assert.Equal("vim", s.GetScreenLine(0).ToText());
        Assert.Equal(0, s.ScrollbackCount);
        p.Feed("\x1b[?1049l");
        Assert.False(s.IsAlternateScreen);
        Assert.Equal("shell$", s.GetScreenLine(0).ToText());
        Assert.Equal(7, s.CursorX);
    }

    [Fact]
    public void ModesAreTracked()
    {
        var (s, p) = Make();
        p.Feed("\x1b[?1h\x1b[?2004h\x1b[?25l\x1b[?1002h\x1b[?1006h");
        Assert.True(s.ApplicationCursorKeys);
        Assert.True(s.BracketedPaste);
        Assert.False(s.CursorVisible);
        Assert.Equal(MouseTrackingMode.Drag, s.MouseTracking);
        Assert.True(s.SgrMouse);
        p.Feed("\x1b[?1l\x1b[?2004l\x1b[?25h\x1b[?1002l");
        Assert.False(s.ApplicationCursorKeys);
        Assert.False(s.BracketedPaste);
        Assert.True(s.CursorVisible);
        Assert.Equal(MouseTrackingMode.None, s.MouseTracking);
    }

    [Fact]
    public void DeviceStatusReportReplies()
    {
        var (s, p) = Make();
        var replies = new List<string>();
        s.Reply += replies.Add;
        p.Feed("ab\x1b[6n\x1b[c");
        Assert.Equal("\x1b[1;3R", replies[0]);
        Assert.StartsWith("\x1b[?", replies[1]);
    }

    [Fact]
    public void OscSetsTitleWithBelOrStAndWorkingDirectory()
    {
        var (s, p) = Make();
        p.Feed("\x1b]0;first\x07");
        Assert.Equal("first", s.Title);
        p.Feed("\x1b]2;second\x1b\\");
        Assert.Equal("second", s.Title);
        p.Feed("\x1b]7;file:///C:/Users/ada/src\x07");
        Assert.Equal(@"C:\Users\ada\src", s.WorkingDirectory);
        p.Feed("\x1b]9;9;\"D:\\work\"\x07");
        Assert.Equal(@"D:\work", s.WorkingDirectory);
        Assert.Equal("", s.GetScreenLine(0).ToText()); // nothing printed
    }

    [Fact]
    public void SequenceSplitAcrossFeeds()
    {
        var (s, p) = Make();
        p.Feed("\x1b[3");
        p.Feed("1mR");
        Assert.Equal(TermColor.Indexed(1), s.GetScreenLine(0).Cells[0].Foreground);
    }

    [Fact]
    public void InsertAndDeleteCharacters()
    {
        var (s, p) = Make();
        p.Feed("abcdef\x1b[1;2H\x1b[2P");
        Assert.Equal("adef", s.GetScreenLine(0).ToText());
        p.Feed("\x1b[2@");
        Assert.Equal("a  def", s.GetScreenLine(0).ToText());
        p.Feed("\x1b[1;1H\x1b[3X");
        Assert.Equal("   def", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void InsertAndDeleteLines()
    {
        var (s, p) = Make(rows: 3);
        p.Feed("1\r\n2\r\n3\x1b[2;1H\x1b[L");
        Assert.Equal("1\n\n2", s.ScreenText());
        p.Feed("\x1b[M");
        Assert.Equal("1\n2\n", s.ScreenText());
    }

    [Fact]
    public void ReverseIndexAtTopScrollsDown()
    {
        var (s, p) = Make(rows: 2);
        p.Feed("a\x1b[1;1H\x1bM");
        Assert.Equal("\na", s.ScreenText());
    }

    [Fact]
    public void SaveAndRestoreCursor()
    {
        var (s, p) = Make();
        p.Feed("ab\u001b7\u001b[3;5Hx\u001b8y");
        Assert.Equal("aby", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void TabsStopEveryEightColumns()
    {
        var (s, p) = Make();
        p.Feed("a\tb");
        Assert.Equal('b', s.GetScreenLine(0).Cells[8].Code);
    }

    [Fact]
    public void BackspaceMovesLeft()
    {
        var (s, p) = Make();
        p.Feed("abc\b\bX");
        Assert.Equal("aXc", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void RepeatPrecedingCharacter()
    {
        var (s, p) = Make();
        p.Feed("-\x1b[4b");
        Assert.Equal("-----", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void ResizeKeepsCursorLineVisible()
    {
        var (s, p) = Make(cols: 10, rows: 5);
        p.Feed("1\r\n2\r\n3\r\n4\r\n5");
        lock (s.SyncRoot) s.Resize(8, 3);
        Assert.Equal(3, s.Rows);
        Assert.Equal(8, s.Columns);
        Assert.Equal("5", s.GetScreenLine(s.CursorY).ToText());
        Assert.Equal(2, s.ScrollbackCount);
    }

    [Fact]
    public void GetTextJoinsSoftWrappedLines()
    {
        var (s, p) = Make(cols: 4, rows: 4);
        p.Feed("abcdefg\r\nxy");
        var text = s.GetText(new BufferPoint(0, 0), new BufferPoint(2, 4));
        Assert.Equal("abcdefg\r\nxy", text);
    }

    [Fact]
    public void WordAtSelectsPathLikeWords()
    {
        var (s, p) = Make(cols: 40);
        p.Feed("open C:\\src\\app.cs now");
        var (start, end) = s.WordAt(new BufferPoint(0, 8));
        Assert.Equal(@"C:\src\app.cs", s.GetText(start, end));
    }

    [Fact]
    public void CanAndSubAbortSequences()
    {
        var (s, p) = Make();
        p.Feed("\u001b[31\u0018A");
        Assert.Equal(TermColor.Default, s.GetScreenLine(0).Cells[0].Foreground);
        Assert.Equal("A", s.GetScreenLine(0).ToText());
    }

    [Fact]
    public void DcsAndApcStringsAreIgnored()
    {
        var (s, p) = Make();
        p.Feed("\x1bP1$r0m\x1b\\\x1b_hidden\x1b\\ok");
        Assert.Equal("ok", s.GetScreenLine(0).ToText());
    }

    [Theory]
    [InlineData('a', 1)]
    [InlineData('中', 2)]
    [InlineData(0x1F600, 2)]
    [InlineData(0x0301, 0)]
    [InlineData(0xFF21, 2)]
    [InlineData(0x200D, 0)]
    [InlineData('é', 1)]
    public void CharacterWidths(int cp, int expected) => Assert.Equal(expected, CharWidth.Of(cp));
}

public class TerminalInputTests
{
    [Theory]
    [InlineData(TerminalKey.Up, TerminalModifiers.None, false, "\x1b[A")]
    [InlineData(TerminalKey.Up, TerminalModifiers.None, true, "\x1bOA")]
    [InlineData(TerminalKey.Left, TerminalModifiers.Control, false, "\x1b[1;5D")]
    [InlineData(TerminalKey.Right, TerminalModifiers.Shift | TerminalModifiers.Alt, true, "\x1b[1;4C")]
    [InlineData(TerminalKey.Delete, TerminalModifiers.None, false, "\x1b[3~")]
    [InlineData(TerminalKey.PageDown, TerminalModifiers.Control, false, "\x1b[6;5~")]
    [InlineData(TerminalKey.F1, TerminalModifiers.None, false, "\x1bOP")]
    [InlineData(TerminalKey.F5, TerminalModifiers.None, false, "\x1b[15~")]
    [InlineData(TerminalKey.F12, TerminalModifiers.Shift, false, "\x1b[24;2~")]
    [InlineData(TerminalKey.Backspace, TerminalModifiers.None, false, "\x7f")]
    [InlineData(TerminalKey.Backspace, TerminalModifiers.Control, false, "\x08")]
    [InlineData(TerminalKey.Tab, TerminalModifiers.Shift, false, "\x1b[Z")]
    [InlineData(TerminalKey.Enter, TerminalModifiers.None, false, "\r")]
    [InlineData(TerminalKey.Enter, TerminalModifiers.Alt, false, "\x1b\r")]
    public void Keys(TerminalKey key, TerminalModifiers modifiers, bool app, string expected) =>
        Assert.Equal(expected, TerminalInput.EncodeKey(key, modifiers, app));

    [Theory]
    [InlineData('c', TerminalModifiers.Control, "\x03")]
    [InlineData('C', TerminalModifiers.Control, "\x03")]
    [InlineData('[', TerminalModifiers.Control, "\x1b")]
    [InlineData(' ', TerminalModifiers.Control, "\0")]
    [InlineData('b', TerminalModifiers.Alt, "\u001bb")]
    [InlineData('d', TerminalModifiers.Control | TerminalModifiers.Alt, "\x1b\x04")]
    public void ControlCharacters(char ch, TerminalModifiers modifiers, string expected) =>
        Assert.Equal(expected, TerminalInput.EncodeControlChar(ch, modifiers));

    [Fact]
    public void ControlWithUnmappedCharacterIsNull() => Assert.Null(TerminalInput.EncodeControlChar('é', TerminalModifiers.Control));

    [Fact]
    public void PasteNormalisesLineBreaksAndBrackets()
    {
        Assert.Equal("a\rb\rc", TerminalInput.EncodePaste("a\r\nb\nc", bracketed: false));
        Assert.Equal("\x1b[200~x\ry\x1b[201~", TerminalInput.EncodePaste("x\ny", bracketed: true));
        // An embedded end marker cannot close the bracket early.
        Assert.Equal("\x1b[200~a[201~b\x1b[201~", TerminalInput.EncodePaste("a\x1b[201~b", bracketed: true));
        // Security: no control characters but tab and line breaks get through, bracketed or not.
        Assert.Equal("ls\t-la\rrm[2J x", TerminalInput.EncodePaste("ls\t-la\n\x03rm\x1b[2J\x7f\x9b\x00 x", bracketed: false));
        Assert.Equal("\x1b[200~ab\x1b[201~", TerminalInput.EncodePaste("a\u001b\u0008b", bracketed: true));
        // A multi-line paste without bracketed paste would run each line: confirm first.
        Assert.True(TerminalInput.PasteNeedsConfirmation("echo a\nrm -rf x\n", bracketed: false));
        Assert.False(TerminalInput.PasteNeedsConfirmation("echo a\r\n", bracketed: false));
        Assert.False(TerminalInput.PasteNeedsConfirmation("echo a\nb", bracketed: true));
    }

    [Fact]
    public void WheelScrollsViewportOnPrimaryScreen()
    {
        var screen = new TerminalScreen(80, 24);
        Assert.Null(TerminalInput.EncodeWheel(screen, up: true, 0, 0));
    }

    [Fact]
    public void WheelSendsArrowsOnAlternateScreenAndSgrWhenTracking()
    {
        var screen = new TerminalScreen(80, 24);
        var parser = new VtParser(screen);
        parser.Feed("\x1b[?1049h");
        Assert.Equal("\x1b[A\x1b[A\x1b[A", TerminalInput.EncodeWheel(screen, up: true, 0, 0));
        parser.Feed("\x1b[?1000h\x1b[?1006h");
        Assert.Equal("\x1b[<65;5;3M", TerminalInput.EncodeWheel(screen, up: false, 4, 2));
    }
}
