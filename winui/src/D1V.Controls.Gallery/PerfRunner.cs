using System.Diagnostics;
using System.Text;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Controls.Gallery;

/// <summary>
/// Timings on the real UI thread with real layout: Markdown streaming (incremental vs rebuilding
/// the whole answer per delta) and a 22,000-line diff. The transcript's own timings are in the app's
/// screenshot run and the Core performance tests.
/// </summary>
internal static class PerfRunner
{
    public static async Task<string> Run(Border host)
    {
        var report = new StringBuilder();
        report.AppendLine($"D1V.Controls perf, {DateTime.Now:yyyy-MM-dd HH:mm}, {Environment.ProcessorCount} CPUs, {System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture}, scale {host.XamlRoot?.RasterizationScale:0.##}");
        // The full-rebuild baseline goes last: it churns through hundreds of megabytes of text elements.
        await Phase("diff", () => LargeDiff(host, report, 2000));
        await Phase("streaming", () => Streaming(host, report));
        return report.ToString();
    }

    private static async Task Phase(string name, Func<Task> run)
    {
        GalleryLog.Write($"{name}: start, managed heap {GC.GetTotalMemory(false) >> 20} MB, working set {Environment.WorkingSet >> 20} MB");
        await run();
        GC.Collect();
        GC.WaitForPendingFinalizers();
        GalleryLog.Write($"{name}: done, managed heap {GC.GetTotalMemory(false) >> 20} MB, working set {Environment.WorkingSet >> 20} MB");
    }

    private static Border Column(Border host, UIElement content)
    {
        var column = new Border { Width = Pages.ContentWidth, Child = content, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        host.Child = new ScrollViewer { Content = column };
        return column;
    }

    private static async Task Streaming(Border host, StringBuilder report)
    {
        var deltas = Demo.StreamedDeltas(400);
        var total = deltas.Sum(d => d.Length);

        // Incremental: StreamingMarkdownView, one Flush + layout per delta.
        var streaming = new StreamingMarkdownView();
        Column(host, streaming);
        await GalleryWindow.Settle(200);
        var perDelta = new List<double>(deltas.Count);
        var watch = new Stopwatch();
        foreach (var delta in deltas)
        {
            watch.Restart();
            streaming.Append(delta);
            streaming.Flush();
            streaming.UpdateLayout();
            perDelta.Add(watch.Elapsed.TotalMilliseconds);
            if (perDelta.Count % 100 == 0) GalleryLog.Write($"  incremental {perDelta.Count}: {perDelta.Sum():F0} ms, working set {Environment.WorkingSet >> 20} MB");
        }
        await GalleryWindow.Settle(100);
        var incrementalTotal = perDelta.Sum();
        report.AppendLine($"Streaming: {deltas.Count} deltas, {total:N0} chars, {streaming.Document.AllBlocks.Count} blocks");
        report.AppendLine($"  incremental (parse + elements + layout): total {incrementalTotal:F0} ms, mean {perDelta.Average():F2} ms, p95 {Percentile(perDelta, 0.95):F2} ms, max {perDelta.Max():F1} ms; {streaming.ElementsCreated} block elements created");

        if (Environment.GetCommandLineArgs().Contains("--quick")) return;

        // Baseline: a MarkdownView given the whole text so far on every delta (full parse and rebuild).
        var full = new MarkdownView();
        Column(host, full);
        await GalleryWindow.Settle(200);
        var perFull = new List<double>(deltas.Count);
        var text = new StringBuilder();
        var budget = Stopwatch.StartNew();
        for (var i = 0; i < deltas.Count; i++)
        {
            text.Append(deltas[i]);
            watch.Restart();
            full.Text = text.ToString();
            full.Rebuild();
            full.UpdateLayout();
            perFull.Add(watch.Elapsed.TotalMilliseconds);
            // Thrown-away text elements hold native memory the GC does not see; collect outside the timing.
            if (i % 25 == 24)
            {
                GC.Collect();
                await Task.Yield();
                GalleryLog.Write($"  baseline {i + 1}/{deltas.Count}: {perFull.Sum():F0} ms so far, working set {Environment.WorkingSet >> 20} MB");
            }
            if (budget.Elapsed > TimeSpan.FromSeconds(90)) break;
        }
        var measured = perFull.Count;
        report.AppendLine($"  full rebuild per delta (baseline, {measured} of {deltas.Count} deltas measured): total {perFull.Sum():F0} ms, mean {perFull.Average():F2} ms, p95 {Percentile(perFull, 0.95):F2} ms, max {perFull.Max():F1} ms");
        var incrementalSame = perDelta.Take(measured).Sum();
        report.AppendLine($"  same deltas, incremental {incrementalSame:F0} ms vs full {perFull.Sum():F0} ms: {perFull.Sum() / Math.Max(1, incrementalSame):F1}x");
    }

    private static async Task LargeDiff(Border host, StringBuilder report, int hunks)
    {
        var text = Demo.LargeDiff(hunks);
        var watch = Stopwatch.StartNew();
        var view = new DiffView { DiffText = text, Title = "catalog.ts" };
        var lines = view.Parsed.Lines.Count;
        var parse = watch.Elapsed.TotalMilliseconds;
        host.Child = view;
        view.UpdateLayout();
        var first = watch.Elapsed.TotalMilliseconds;
        await GalleryWindow.Settle(100);
        report.AppendLine($"Diff: {lines:N0} lines ({text.Length / 1024:N0} KB); parse {parse:F0} ms, parse + first layout {first:F0} ms");
        if (view.Scroller is { } scroller)
        {
            var steps = new List<double>();
            for (var offset = 0.0; offset < scroller.ScrollableHeight && steps.Count < 300; offset += scroller.ViewportHeight)
            {
                watch.Restart();
                scroller.ChangeView(null, offset, null, true);
                view.UpdateLayout();
                steps.Add(watch.Elapsed.TotalMilliseconds);
            }
            if (steps.Count > 0) report.AppendLine($"  page-by-page scroll: {steps.Count} pages, mean {steps.Average():F2} ms, max {steps.Max():F1} ms");
            var frames = await FrameTimes(scroller, 120, 60);
            report.AppendLine($"  60 px per frame for 120 frames: mean frame {frames.Average():F1} ms, p95 {Percentile(frames, 0.95):F1} ms");
        }
    }

    private static async Task<List<double>> FrameTimes(ScrollViewer scroller, int count, double step)
    {
        scroller.ChangeView(null, 0, null, true);
        await GalleryWindow.Settle(100);
        var times = new List<double>();
        var watch = Stopwatch.StartNew();
        var done = new TaskCompletionSource();
        var offset = 0.0;
        void OnRendering(object? sender, object e)
        {
            times.Add(watch.Elapsed.TotalMilliseconds);
            watch.Restart();
            offset += step;
            scroller.ChangeView(null, offset, null, true);
            if (times.Count >= count + 1)
            {
                Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= OnRendering;
                done.TrySetResult();
            }
        }
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += OnRendering;
        await done.Task;
        times.RemoveAt(0);
        return times;
    }

    private static double Percentile(List<double> values, double p)
    {
        var sorted = values.OrderBy(v => v).ToList();
        return sorted[Math.Min(sorted.Count - 1, (int)Math.Ceiling(p * sorted.Count) - 1)];
    }
}
