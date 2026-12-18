using System.Diagnostics;
using D1V.Core.Protocol;
using D1V.Core.Workbench;
using Xunit.Abstractions;

namespace D1V.Core.Tests;

/// <summary>
/// The parts of LocalPerformanceTests.swift that measure the workbench's derived view models
/// without the store: sidebar grouping of 500 sessions, the task board over 1,000 tasks and the
/// task output buffer. Each prints <c>PERF &lt;name&gt; &lt;value&gt; &lt;unit&gt;</c> lines; none has a threshold.
/// </summary>
public class WorkbenchPerformanceTests(ITestOutputHelper output)
{
    private void Perf(string name, double value, string unit)
    {
        var line = FormattableString.Invariant($"PERF {name} {value:0.###} {unit}");
        output.WriteLine(line);
        Console.WriteLine(line);
    }

    /// <summary>The median wall time of <paramref name="runs"/> runs, in seconds, after one warm-up run.</summary>
    private static double MedianTime(int runs, Action body)
    {
        body();
        var times = new double[runs];
        for (var i = 0; i < runs; i++)
        {
            var watch = Stopwatch.StartNew();
            body();
            times[i] = watch.Elapsed.TotalSeconds;
        }
        Array.Sort(times);
        return times[runs / 2];
    }

    [Fact]
    public void SidebarDerivedModel()
    {
        var sessions = PerfFixtures.Sessions(500);
        Perf("sidebar.groups.500", MedianTime(21, () => SessionSidebarModel.Groups(sessions, "")) * 1e3, "ms");
        Perf("sidebar.groups.500.query", MedianTime(21, () => SessionSidebarModel.Groups(sessions, "payments 4")) * 1e3, "ms");
        var groups = SessionSidebarModel.Groups(sessions);
        Perf("sidebar.visibleOrder.500", MedianTime(21, () => SessionSidebarModel.VisibleOrder(groups, new SidebarCollapseState(), expandAll: true)) * 1e3, "ms");
        Perf("sidebar.collapseStateDecode", MedianTime(21, () =>
        {
            for (var i = 0; i < 40; i++) SidebarCollapseState.FromStorage("""{"collapsedFolders":["/a"],"expandedSessions":["ses_1"]}""");
        }) * 1e3, "ms/40groups");
        Assert.Equal(500, groups.Sum(g => SessionSidebarModel.AllIds(g).Count));
    }

    [Fact]
    public void TaskBoardDerivedModel()
    {
        var sessions = PerfFixtures.Sessions(500);
        var tasks = PerfFixtures.Tasks(1_000, 500);
        Perf("tasks.groups.session.1000", MedianTime(21, () => TaskBoardModel.Groups(tasks, sessions, TaskFilter.None, TaskGrouping.Session)) * 1e3, "ms");
        Perf("tasks.groups.kind.1000", MedianTime(21, () => TaskBoardModel.Groups(tasks, sessions, TaskFilter.None, TaskGrouping.Kind)) * 1e3, "ms");
        Perf("tasks.groups.search.1000", MedianTime(21, () => TaskBoardModel.Groups(tasks, sessions, new TaskFilter { Search = "3001" }, TaskGrouping.Session)) * 1e3, "ms");
        var now = DateTimeOffset.FromUnixTimeMilliseconds(1_700_000_200_000);
        Perf("tasks.page.session.1000", MedianTime(21, () => TaskBoardModel.Page(tasks, sessions, TaskFilter.None, TaskGrouping.Session, now)) * 1e3, "ms");

        // 2,000 task changes, each followed by a board recompute, as a burst would cause without the store's coalescing.
        var changing = tasks.ToList();
        var watch = Stopwatch.StartNew();
        for (var i = 0; i < 2_000; i++)
        {
            var index = i % changing.Count;
            changing[index] = changing[index] with { Cpu = i % 100, Rss = changing[index].Rss + 1 };
            TaskBoardModel.Groups(changing, sessions, TaskFilter.None, TaskGrouping.Session);
        }
        Perf("tasks.change.2000.regroup", watch.Elapsed.TotalSeconds, "s");
    }

    [Fact]
    public void TaskOutputBufferAppend()
    {
        var chunk = new string('x', 1_023) + "\n";
        var buffer = new TaskOutputBuffer();
        long offset = 0;
        for (var i = 0; i < 300; i++)
        {
            offset += 1_024;
            buffer.Append(new LocalTasksTailResult(chunk, offset));
        }
        Perf("taskOutput.append.1KiB.fullBuffer", MedianTime(50, () =>
        {
            offset += 1_024;
            buffer.Append(new LocalTasksTailResult(chunk, offset));
        }) * 1e6, "us");
        Perf("taskOutput.lines.fullBuffer", MedianTime(11, () => buffer.Lines("")) * 1e3, "ms");
        Assert.True(buffer.Text.Length <= TaskOutputBuffer.Limit);
    }
}
