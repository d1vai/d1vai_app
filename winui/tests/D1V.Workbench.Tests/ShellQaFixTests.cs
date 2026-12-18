using D1V.Core.Protocol;
using D1V.Tests.Shared;
using D1V.Workbench.Common;
using D1V.Workbench.Sidebar;
using D1V.Workbench.Tasks;

namespace D1V.Workbench.Tests;

/// <summary>Fixes from the Windows desktop QA pass: exit statuses, restart rows, the sidebar's empty row, the archive dialog.</summary>
public sealed class TaskExitStatusTests
{
    [Fact]
    public void OrdinaryCodesStayDecimal()
    {
        Assert.Equal(ViewStrings.TF("Tasks_ExitCode", "0"), TaskExitStatus.Describe(0));
        Assert.Equal(ViewStrings.TF("Tasks_ExitCode", "1"), TaskExitStatus.Describe(1));
        Assert.Equal(ViewStrings.TF("Tasks_ExitCode", "255"), TaskExitStatus.Describe(255));
        Assert.False(TaskExitStatus.IsStatusCode(1));
    }

    [Fact]
    public void CtrlCIsNamedWithItsHexCode()
    {
        // -1073741510 is what the QA pass saw for a task stopped with Ctrl+C or a closed console.
        var text = TaskExitStatus.Describe(-1073741510);
        Assert.Contains("0xC000013A", text);
        Assert.Contains(ViewStrings.T("Tasks_Exit_CtrlC"), text);
        Assert.DoesNotContain("-1073741510", text);
        Assert.NotEqual("Tasks_Exit_CtrlC", ViewStrings.T("Tasks_Exit_CtrlC"));
    }

    [Theory]
    [InlineData(unchecked((int)0xC0000005), "Tasks_Exit_AccessViolation")]
    [InlineData(unchecked((int)0xC00000FD), "Tasks_Exit_StackOverflow")]
    [InlineData(unchecked((int)0xC0000409), "Tasks_Exit_FailFast")]
    [InlineData(unchecked((int)0xC0000135), "Tasks_Exit_DllNotFound")]
    [InlineData(0x40010004, "Tasks_Exit_Terminated")]
    public void CommonStatusesAreNamed(int code, string key)
    {
        var text = TaskExitStatus.Describe(code);
        Assert.Contains(ViewStrings.T(key), text);
        Assert.Contains(TaskExitStatus.CodeText(code), text);
    }

    [Fact]
    public void UnknownStatusesShowHex()
    {
        Assert.Equal("0xC0000123", TaskExitStatus.CodeText(unchecked((int)0xC0000123)));
        Assert.Equal(ViewStrings.TF("Tasks_ExitCode", "0xC0000123"), TaskExitStatus.Describe(unchecked((int)0xC0000123)));
        Assert.Equal("0xFFFFFFFF", TaskExitStatus.CodeText(-1));
    }

    [Fact]
    public void StatusTextUsesTheReadableCodeForFinishedTasks()
    {
        var task = Task("t1", LocalTaskState.Stopped, created: 1) with { ExitCode = -1073741510 };
        Assert.Contains("0xC000013A", TaskExitStatus.StatusText(task, DateTimeOffset.Now));
        var running = Task("t2", LocalTaskState.Queued, created: 1);
        Assert.Equal(D1V.Core.Workbench.TaskBoardModel.StatusText(running, DateTimeOffset.Now), TaskExitStatus.StatusText(running, DateTimeOffset.Now));
    }

    internal static LocalTaskInfo Task(string id, LocalTaskState state, long created, string command = "npm run dev", string session = "s1", string cwd = @"C:\work") => new()
    {
        Id = id,
        Kind = LocalTaskKind.DevServer,
        Title = command,
        Origin = new LocalOrigin(session),
        Command = command,
        Cwd = cwd,
        State = state,
        CreatedAt = created,
    };
}

public sealed class TaskRestartTests
{
    private static LocalTaskInfo T(string id, LocalTaskState state, long created, string command = "npm run dev", string session = "s1") =>
        TaskExitStatusTests.Task(id, state, created, command, session);

    [Fact]
    public void RestartedTaskGivesWayToItsNewRun()
    {
        var old = T("a", LocalTaskState.Stopped, 10);
        var run = T("b", LocalTaskState.Running, 20);
        var (tasks, replacedBy) = TaskRestarts.Apply([old, run], new HashSet<string> { "a" });
        Assert.Equal(["b"], tasks.Select(t => t.Id));
        Assert.Equal("b", replacedBy["a"]);
    }

    [Fact]
    public void StaysUntilTheNewRunExistsOrWhenRestartFailed()
    {
        var old = T("a", LocalTaskState.Stopped, 10);
        var (tasks, replacedBy) = TaskRestarts.Apply([old], new HashSet<string> { "a" });
        Assert.Single(tasks);
        Assert.Empty(replacedBy);
    }

    [Fact]
    public void RunsNotRestartedFromTheAppStayTwoRows()
    {
        var first = T("a", LocalTaskState.Succeeded, 10);
        var second = T("b", LocalTaskState.Running, 20);
        Assert.Equal(2, TaskRestarts.Apply([first, second], new HashSet<string>()).Tasks.Count);
    }

    [Fact]
    public void OnlyTheSameCommandSessionAndFolderReplace()
    {
        var old = T("a", LocalTaskState.Failed, 10);
        var other = T("b", LocalTaskState.Running, 20, command: "npm test");
        var elsewhere = T("c", LocalTaskState.Running, 20, session: "s2");
        var earlier = T("d", LocalTaskState.Succeeded, 5);
        var (tasks, _) = TaskRestarts.Apply([old, other, elsewhere, earlier], new HashSet<string> { "a" });
        Assert.Contains(tasks, t => t.Id == "a");
    }

    [Fact]
    public void ChainsPointAtTheLatestRun()
    {
        var a = T("a", LocalTaskState.Stopped, 10);
        var b = T("b", LocalTaskState.Stopped, 20);
        var c = T("c", LocalTaskState.Running, 30);
        var (tasks, replacedBy) = TaskRestarts.Apply([a, b, c], new HashSet<string> { "a", "b" });
        Assert.Equal(["c"], tasks.Select(t => t.Id));
        Assert.Equal("c", replacedBy["a"]);
        Assert.Equal("c", replacedBy["b"]);
    }

    [Fact]
    public void ARunningTaskIsNeverHidden()
    {
        var a = T("a", LocalTaskState.Running, 10);
        var b = T("b", LocalTaskState.Running, 20);
        Assert.Equal(2, TaskRestarts.Apply([a, b], new HashSet<string> { "a" }).Tasks.Count);
    }
}

public sealed class SidebarEmptyRowTests
{
    [Fact]
    public void AnEmptySearchSaysNoMatchesEvenWithoutSessions()
    {
        Assert.Equal(SidebarEmptyKind.NoMatches, SidebarModel.EmptyKind(searching: true, sessionCount: 0, connected: true, launchProblem: false, incompatible: false));
        Assert.Equal(SidebarEmptyKind.NoMatches, SidebarModel.EmptyKind(searching: true, sessionCount: 3, connected: true, launchProblem: false, incompatible: false));
        Assert.Equal(SidebarEmptyKind.NoMatches, SidebarModel.EmptyKind(searching: true, sessionCount: 3, connected: false, launchProblem: false, incompatible: false));
    }

    [Fact]
    public void WithoutASearchTheUsualRowsShow()
    {
        Assert.Equal(SidebarEmptyKind.NoSessions, SidebarModel.EmptyKind(false, 0, connected: true, false, false));
        Assert.Equal(SidebarEmptyKind.Connecting, SidebarModel.EmptyKind(false, 0, connected: false, false, false));
        Assert.Equal(SidebarEmptyKind.LaunchProblem, SidebarModel.EmptyKind(false, 0, connected: false, launchProblem: true, false));
        Assert.Equal(SidebarEmptyKind.LaunchProblem, SidebarModel.EmptyKind(true, 0, connected: false, false, incompatible: true));
    }

    [Fact]
    public void TheNoMatchesTitleIsNotTheNoSessionsTitle() =>
        Assert.NotEqual(ViewStrings.T("Sidebar_NoSessions"), ViewStrings.T("Sidebar_NoMatches"));
}

public sealed class ShellDialogSourceTests
{
    [SourceFact]
    public void ArchiveConfirmationDefaultsToCancel()
    {
        var source = File.ReadAllText(Path.Combine(SourceTree.Require(), "src", "D1V.Workbench", "Sidebar", "SessionListView.cs"));
        var start = source.IndexOf("ConfirmArchive(string sessionId)", StringComparison.Ordinal);
        Assert.True(start > 0);
        var body = source.Substring(start, Math.Min(1200, source.Length - start));
        Assert.Contains("DefaultButton = ContentDialogButton.Close", body);
        Assert.DoesNotContain("DefaultButton = ContentDialogButton.Primary", body);
    }
}
