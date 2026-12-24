using System.Text.RegularExpressions;
using D1V.Platform.Terminal;
using D1V.Platform.Terminal.Vt;

namespace D1V.Platform.Tests;

/// <summary>
/// "Clear" against a real ConPTY (Windows only; a shell that is not installed is skipped). The screen is filled
/// with 15 lines, cleared, and one more command is run. ConPTY keeps its own screen and cursor, so clearing only
/// our emulator leaves the shell drawing at the wrong row. The checks compare our screen with what a clear must
/// leave: no old line, the command and its output at the top, the prompt directly under the output, and our
/// cursor on the prompt line.
/// </summary>
public sealed class TerminalClearConPtyTests
{
    /// <summary>How the screen is cleared before the command runs.</summary>
    public enum Mode
    {
        /// <summary>Only our emulator is cleared. The shell is not told: this must be detected as out of step.</summary>
        EmulatorOnly,
        /// <summary>Ctrl+L (the shell's own clear, PSReadLine and readline), then our scrollback is dropped.</summary>
        ShellCtrlL,
        /// <summary>The shell's clear command, typed at an idle prompt (cmd's <c>cls</c>, <c>clear</c> in Git Bash, <c>Clear-Host</c>), then our scrollback is dropped.</summary>
        ShellCommand,
    }

    /// <summary>What a shell needs: its program, the commands, and a pattern for its prompt line.</summary>
    private sealed record ShellCase(string Name, string Executable, string[] Arguments, Regex Prompt,
        string Fill, string Ready, string After, string ClearCommand, bool HasCtrlL, int TopRow);

    private static readonly string SystemFolder = Environment.SystemDirectory;

    private static ShellCase? FindShell(string name)
    {
        if (!OperatingSystem.IsWindows()) return null;
        switch (name)
        {
            case "powershell":
            {
                var exe = Path.Combine(SystemFolder, "WindowsPowerShell", "v1.0", "powershell.exe");
                return File.Exists(exe)
                    ? new ShellCase("powershell", exe, ["-NoLogo", "-NoProfile"], new Regex(@"^PS [^>]*>\s*$"),
                        "1..15 | % { 'L' + $_ }", "Write-Output ('RD' + 'Y')", "Write-Output ('AF' + 'TER')", "Clear-Host", HasCtrlL: true, TopRow: 1)
                    : null;
            }
            case "cmd":
            {
                var exe = Path.Combine(SystemFolder, "cmd.exe");
                return File.Exists(exe)
                    ? new ShellCase("cmd", exe, ["/Q", "/K", "prompt $P$G"], new Regex(@"^[A-Za-z]:\\[^>]*>\s*$"),
                        "for /L %i in (1,1,15) do @echo L%i", "echo RD^Y", "echo AF^TER", "cls", HasCtrlL: false, TopRow: 1)
                    : null;
            }
            case "bash":
            {
                var bash = new[] { @"C:\Program Files\Git\bin\bash.exe", @"C:\Program Files (x86)\Git\bin\bash.exe" }.FirstOrDefault(File.Exists);
                return bash is null ? null
                    : new ShellCase("bash", bash, ["--login", "-i"], new Regex(@"\$\s*$"),
                        "for i in $(seq 1 15); do echo L$i; done", "echo RD\"\"Y", "echo AF\"\"TER", "clear", HasCtrlL: true, TopRow: 2);
            }
            default:
                return null;
        }
    }

    /// <summary>Starts exactly the given program (no shell search).</summary>
    private sealed class FixedShell(string executable, IReadOnlyList<string> arguments) : IShellLocator
    {
        public (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred) => (executable, arguments);
    }

    private static TerminalSession Start(ShellCase shell) =>
        new("clear-test-" + shell.Name, SystemFolder, new PseudoConsoleFactory(), new FixedShell(shell.Executable, shell.Arguments), null, 100, 30);

    private static List<string> AllLines(TerminalScreen screen)
    {
        lock (screen.SyncRoot)
        {
            var lines = new List<string>();
            for (var i = 0; i < screen.TotalLines; i++) lines.Add(screen.GetLine(i).ToText().TrimEnd());
            return lines;
        }
    }

    /// <summary>The visible rows, with the cursor's row and column.</summary>
    private static (List<string> Rows, int CursorRow, int CursorColumn) Visible(TerminalScreen screen)
    {
        lock (screen.SyncRoot)
        {
            var rows = new List<string>();
            for (var i = 0; i < screen.Rows; i++) rows.Add(screen.GetScreenLine(i).ToText().TrimEnd());
            return (rows, screen.CursorY, screen.CursorX);
        }
    }

    private static bool AtPrompt(TerminalScreen screen, ShellCase shell)
    {
        var (rows, _, _) = Visible(screen);
        var last = rows.LastOrDefault(l => l.Length > 0);
        return last is not null && shell.Prompt.IsMatch(last);
    }

    /// <summary>Waits until <paramref name="condition"/> holds on the whole buffer (scrollback and screen).</summary>
    private static async Task WaitFor(TerminalScreen screen, Func<IReadOnlyList<string>, bool> condition, string what)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(20);
        while (!condition(AllLines(screen)))
        {
            if (DateTime.UtcNow > deadline)
                throw new TimeoutException($"Timed out waiting for {what}. Screen:\n{string.Join("\n", AllLines(screen))}");
            await Task.Delay(50);
        }
    }

    /// <summary>
    /// What is wrong with the screen after a clear and one command, or nothing. Stale output anywhere, the
    /// command not at the top, output or prompt out of place, or our cursor away from the prompt.
    /// </summary>
    private static List<string> Problems(TerminalScreen screen, ShellCase shell)
    {
        var problems = new List<string>();
        if (AllLines(screen).Any(l => Regex.IsMatch(l, "^L([1-9]|1[0-5])$"))) problems.Add("old output is still on the screen or in the scrollback");
        var (rows, cursorRow, cursorColumn) = Visible(screen);
        var first = rows.FindIndex(l => l.Length > 0);
        var prompt = rows.FindLastIndex(l => l.Length > 0);
        var after = rows.IndexOf("AFTER");
        if (first < 0 || after < 0) return problems.Append("the command output is not on the screen").ToList();
        if (first > shell.TopRow) problems.Add($"the screen starts at row {first}, not at the top");
        // The command is typed on the top row (or the one under a blank row), with its output directly below.
        var command = rows.FindIndex(l => l.Contains(shell.After, StringComparison.Ordinal));
        if (command < 0) problems.Add("the command is not on the screen");
        else
        {
            if (command > shell.TopRow) problems.Add($"the command is at row {command}, not at the top");
            if (command != after - 1) problems.Add($"the command is at row {command} and its output at row {after}");
        }
        // A stale prompt left above the new one is a symptom of the same desynchronisation.
        var prompts = rows.Count(l => shell.Prompt.IsMatch(l));
        if (prompts != 1) problems.Add($"{prompts} prompts are on the screen");
        if (after > prompt || !shell.Prompt.IsMatch(rows[prompt])) problems.Add("the prompt is not below the output");
        var blankBetween = rows.Skip(after + 1).Take(Math.Max(0, prompt - after - 1)).Count(l => l.Length == 0);
        if (blankBetween > 1) problems.Add($"{blankBetween} blank rows between the output and the prompt");
        if (cursorRow != prompt || cursorColumn < rows[prompt].Length)
            problems.Add($"our cursor is at row {cursorRow}, column {cursorColumn}; the prompt is at row {prompt}");
        return problems;
    }

    /// <summary>Runs the scenario and returns the screen's problems (see <see cref="Problems"/>).</summary>
    private static async Task<List<string>> Scenario(ShellCase shell, Mode mode)
    {
        using var session = Start(shell);
        session.Start();
        var screen = session.Screen;
        try
        {
            // Ready: the shell has started, and a command it runs prints RDY at a prompt.
            await WaitFor(screen, _ => AtPrompt(screen, shell), "the first prompt");
            session.Send(shell.Ready + "\r");
            await WaitFor(screen, lines => lines.Any(l => l == "RDY") && AtPrompt(screen, shell), "the first command");
            session.Send(shell.Fill + "\r");
            await WaitFor(screen, lines => lines.Any(l => l == "L15") && AtPrompt(screen, shell), "15 lines");

            switch (mode)
            {
                case Mode.EmulatorOnly:
                    TerminalClear.EraseScreen(screen);
                    break;
                case Mode.ShellCtrlL:
                    session.Send("\f");
                    await WaitFor(screen, _ => AtPrompt(screen, shell) && Visible(screen).Rows.All(l => l != "L15"), "the shell's own clear");
                    Console.WriteLine($"   {shell.Name} {mode}: scrollback before ED 3 = {screen.ScrollbackCount}");
                    TerminalClear.DropScrollback(screen);
                    break;
                case Mode.ShellCommand:
                    session.Send(shell.ClearCommand + "\r");
                    await WaitFor(screen, _ => AtPrompt(screen, shell) && Visible(screen).Rows.All(l => l != "L15"), "the shell's clear command");
                    Console.WriteLine($"   {shell.Name} {mode}: scrollback before ED 3 = {screen.ScrollbackCount}");
                    TerminalClear.DropScrollback(screen);
                    break;
            }

            session.Send(shell.After + "\r");
            await WaitFor(screen, lines => lines.Any(l => l == "AFTER") && AtPrompt(screen, shell), "the command after the clear");
            await Task.Delay(100); // let the rest of the prompt arrive

            var (rows, cursorRow, cursorColumn) = Visible(screen);
            Console.WriteLine($"== {shell.Name} {mode}: scrollback={screen.ScrollbackCount} cursor=({cursorColumn},{cursorRow})");
            foreach (var row in rows.Select((text, index) => (text, index)).Where(r => r.text.Length > 0 || r.index < 3)) Console.WriteLine($"  {row.index,2} | {row.text}");
            return Problems(screen, shell);
        }
        finally
        {
            session.Send("exit\r");
        }
    }

    [Theory]
    [InlineData("powershell", Mode.ShellCtrlL)]
    [InlineData("powershell", Mode.ShellCommand)]
    [InlineData("cmd", Mode.ShellCommand)]
    [InlineData("bash", Mode.ShellCtrlL)]
    [InlineData("bash", Mode.ShellCommand)]
    public async Task ClearLeavesOurScreenInStepWithConPty(string name, Mode mode)
    {
        var shell = FindShell(name);
        if (shell is null) return; // not Windows, or the shell is not installed here
        Assert.Empty(await Scenario(shell, mode));
    }

    /// <summary>The check itself: clearing only our emulator is reported as out of step with ConPTY.</summary>
    [Fact]
    public async Task EmulatorOnlyClearIsReportedAsOutOfStep()
    {
        var shell = FindShell("powershell");
        if (shell is null) return;
        var problems = await Scenario(shell, Mode.EmulatorOnly);
        Assert.NotEmpty(problems);
    }

    [Theory]
    [InlineData("powershell.exe", "\f")]
    [InlineData(@"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe", "\f")]
    [InlineData("pwsh", "\f")]
    [InlineData(@"C:\Program Files\Git\bin\bash.exe", "\f")]
    [InlineData("cmd.exe", "cls\r")]
    [InlineData("custom-shell.exe", null)]
    [InlineData(null, null)]
    public void ShellClearInputIsKnownOnlyForTheShellsWeClear(string? executable, string? expected)
    {
        Assert.Equal(expected, TerminalClear.ShellClearInput(executable));
    }

    /// <summary>Git's bin\bash.exe is a wrapper around another bash.exe: that one is the shell, not a running program.</summary>
    [Fact]
    public async Task IdleGitBashIsNotSeenAsBusy()
    {
        var shell = FindShell("bash");
        if (shell is null) return;
        using var session = Start(shell);
        session.Start();
        try
        {
            await WaitFor(session.Screen, _ => AtPrompt(session.Screen, shell), "the first prompt");
            var pid = session.ProcessId ?? throw new InvalidOperationException("the shell is not running");
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(10);
            while (ChildProcesses.HasAny(pid, shell.Executable) && DateTime.UtcNow < deadline) await Task.Delay(100);
            Assert.False(ChildProcesses.HasAny(pid, shell.Executable));
        }
        finally
        {
            session.Send("exit\r");
        }
    }

    /// <summary>A program run under the shell is a child process, so the prompt is busy until it ends.</summary>
    [Fact]
    public async Task AProgramUnderPowerShellIsSeenAsBusy()
    {
        var shell = FindShell("powershell");
        if (shell is null) return;
        using var session = Start(shell);
        session.Start();
        try
        {
            await WaitFor(session.Screen, _ => AtPrompt(session.Screen, shell), "the first prompt");
            var pid = session.ProcessId ?? throw new InvalidOperationException("the shell is not running");
            Assert.False(ChildProcesses.HasAny(pid));

            session.Send("ping -n 3 127.0.0.1\r");
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(10);
            while (!ChildProcesses.HasAny(pid) && DateTime.UtcNow < deadline) await Task.Delay(50);
            Assert.True(ChildProcesses.HasAny(pid), "the program is not seen as a child of the shell");

            await WaitFor(session.Screen, _ => AtPrompt(session.Screen, shell) && !ChildProcesses.HasAny(pid), "the program to finish");
        }
        finally
        {
            session.Send("exit\r");
        }
    }

    /// <summary>cmd's clear is a typed command: text on the line, a running program or a fresh key stops it.</summary>
    [Fact]
    public void ClsIsNotSentWhileTextIsTypedOnThePromptLine()
    {
        var screen = new TerminalScreen(80, 5, 100);
        var parser = new VtParser(screen);
        parser.Feed("C:\\Windows\\System32>");
        Assert.Equal("cls\r", TerminalClear.ClearInputWhenIdle(screen, "cmd.exe", programRunning: false, recentlyTyped: false));
        Assert.Null(TerminalClear.ClearInputWhenIdle(screen, "cmd.exe", programRunning: false, recentlyTyped: true));

        parser.Feed("del foo");
        Assert.Null(TerminalClear.ClearInputWhenIdle(screen, "cmd.exe", programRunning: false, recentlyTyped: false));
    }

    /// <summary>Ctrl+L runs nothing, so a custom prompt or half-typed text does not take Clear away; a running program does.</summary>
    [Theory]
    [InlineData("powershell.exe")]
    [InlineData("pwsh.exe")]
    [InlineData("bash.exe")]
    public void CtrlLIsOfferedAtAnyPromptUnlessAProgramRuns(string executable)
    {
        var screen = new TerminalScreen(80, 5, 100);
        new VtParser(screen).Feed("~/project on main \u276f echo x");
        Assert.Equal("\f", TerminalClear.ClearInputWhenIdle(screen, executable, programRunning: false, recentlyTyped: true));
        Assert.Null(TerminalClear.ClearInputWhenIdle(screen, executable, programRunning: true, recentlyTyped: false));
    }

    /// <summary>
    /// Half-typed text (typed, not submitted) is never executed by a clear: cmd's guard sends nothing, and the
    /// shell's own Ctrl+L (PowerShell, Git Bash) redraws the line without running it. Nothing typed may run.
    /// </summary>
    [Theory]
    [InlineData("powershell")]
    [InlineData("cmd")]
    [InlineData("bash")]
    public async Task HalfTypedTextIsNeverExecutedByClear(string name)
    {
        var shell = FindShell(name);
        if (shell is null) return;
        using var session = Start(shell);
        session.Start();
        var screen = session.Screen;
        try
        {
            await WaitFor(screen, _ => AtPrompt(screen, shell), "the first prompt");
            session.Send("echo HALF"); // typed, not submitted
            await WaitFor(screen, _ => Visible(screen).Rows.Any(r => r.Contains("echo HALF", StringComparison.Ordinal)), "the typed text");
            await Task.Delay(1200); // past the terminal's "just typed" window

            // What the terminal does on Clear: Ctrl+L (PowerShell, Git Bash) redraws the line without running it;
            // cmd's cls would be typed after the text, so nothing is sent.
            var input = TerminalClear.ClearInputWhenIdle(screen, shell.Executable, programRunning: false, recentlyTyped: false);
            Assert.Equal(shell.HasCtrlL ? "\f" : null, input);
            if (input is not null) session.Send(input);
            await Task.Delay(1500);

            var lines = AllLines(screen);
            Assert.DoesNotContain(lines, l => l == "HALF");
            Assert.DoesNotContain(lines, l => l.Contains("HALFcls", StringComparison.Ordinal));
            Assert.DoesNotContain(lines, l => l.Contains("not recognized", StringComparison.OrdinalIgnoreCase) || l.Contains("Could not find", StringComparison.OrdinalIgnoreCase));
            // The text is still pending on the prompt line, so it can still be edited.
            Assert.True(TerminalClear.HasTypedText(screen, shell.Prompt));
            Assert.Contains(Visible(screen).Rows, r => r.Contains("echo HALF", StringComparison.Ordinal));
        }
        finally
        {
            session.Send("\x03"); // cancel the typed line
        }
    }
}
