using System.Diagnostics;
using Microsoft.UI.Xaml.Media;

namespace D1V.Workbench.Common;

/// <summary>
/// Runs an update at most once per rendered frame, however often it is requested: the store may
/// raise thousands of task changes a second, the view rebuilds once before the next frame. Keeps
/// counts and timings for the perf runs.
/// </summary>
public sealed class FrameCoalescer
{
    private readonly Action _update;
    private bool _scheduled;

    public FrameCoalescer(Action update) => _update = update;

    public long Requests { get; private set; }
    public long Runs { get; private set; }
    public TimeSpan TotalTime { get; private set; }
    public TimeSpan LongestRun { get; private set; }

    /// <summary>All coalescers' runs together (perf report).</summary>
    public static long AllRuns { get; private set; }
    public static TimeSpan AllTime { get; private set; }

    public void Request()
    {
        Requests++;
        if (_scheduled) return;
        _scheduled = true;
        CompositionTarget.Rendering += OnRendering;
    }

    /// <summary>Runs now if an update is pending (before measuring or capturing).</summary>
    public void Flush()
    {
        if (!_scheduled) return;
        CompositionTarget.Rendering -= OnRendering;
        Run();
    }

    public void Cancel()
    {
        if (!_scheduled) return;
        _scheduled = false;
        CompositionTarget.Rendering -= OnRendering;
    }

    private void OnRendering(object? sender, object e)
    {
        CompositionTarget.Rendering -= OnRendering;
        Run();
    }

    private void Run()
    {
        _scheduled = false;
        var start = Stopwatch.GetTimestamp();
        _update();
        var elapsed = Stopwatch.GetElapsedTime(start);
        Runs++;
        AllRuns++;
        TotalTime += elapsed;
        AllTime += elapsed;
        if (elapsed > LongestRun) LongestRun = elapsed;
    }
}
