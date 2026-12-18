using D1V.Workbench.Inspector;

namespace D1V.Workbench.Tests;

/// <summary>Security: a double-click in the Files pane must not run what the agent wrote.</summary>
public class FileOpenPolicyTests
{
    [Theory]
    [InlineData(@"C:\work\run.bat")]
    [InlineData(@"C:\work\RUN.CMD")]
    [InlineData(@"C:\work\link.lnk")]
    [InlineData(@"C:\work\site.url")]
    [InlineData(@"C:\work\app.hta")]
    [InlineData(@"C:\work\setup.msi")]
    [InlineData(@"C:\work\tool.exe")]
    [InlineData(@"C:\work\x.ps1")]
    [InlineData(@"C:\work\x.vbs")]
    [InlineData(@"C:\work\x.js")]
    [InlineData(@"C:\work\x.scr")]
    [InlineData(@"C:\work\x.reg")]
    [InlineData(@"C:\work\tool.exe.")]   // Windows drops trailing dots and spaces
    [InlineData(@"C:\work\tool.exe ")]
    [InlineData(@"C:\work\notes.txt.bat")]
    public void ProgramsScriptsAndShortcutsOnlyPreview(string path)
    {
        Assert.True(FileOpenPolicy.IsRisky(path));
        Assert.Equal(FileOpenAction.Preview, FileOpenPolicy.OnActivate(path));
        Assert.Equal(FileOpenAction.Confirm, FileOpenPolicy.OnOpenCommand(path));
    }

    [Theory]
    [InlineData(@"C:\work\README.md")]
    [InlineData(@"C:\work\main.rs")]
    [InlineData(@"C:\work\photo.png")]
    [InlineData(@"C:\work\report.pdf")]
    [InlineData(@"C:\work\Makefile")]
    [InlineData(@"C:\work\bat.txt")]
    public void DocumentsOpen(string path)
    {
        Assert.False(FileOpenPolicy.IsRisky(path));
        Assert.Equal(FileOpenAction.Open, FileOpenPolicy.OnActivate(path));
        Assert.Equal(FileOpenAction.Open, FileOpenPolicy.OnOpenCommand(path));
    }
}
