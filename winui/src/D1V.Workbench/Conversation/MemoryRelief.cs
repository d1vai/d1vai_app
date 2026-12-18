using System.Runtime;
using Microsoft.UI.Dispatching;

namespace D1V.Workbench.Conversation;

/// <summary>
/// Returns the memory a finished answer or a closed conversation left behind, once things are quiet.
/// </summary>
/// <remarks>
/// The elements a transcript drops (a streamed answer's intermediate text blocks, a whole page on a
/// session switch) are native XAML objects held by small managed wrappers. The managed heap barely
/// grows, so the collector may not run for minutes, and an idle app never allocates enough to start
/// one: the native memory stayed committed long after the work ended. A request made when a stream
/// ends or a page goes away runs one full, compacting collection a moment later on the UI thread,
/// at most once per <see cref="MinimumInterval"/>; requests while text streams are pushed back until
/// it is quiet for <see cref="QuietDelay"/>.
/// </remarks>
internal static class MemoryRelief
{
    public static TimeSpan QuietDelay { get; set; } = TimeSpan.FromSeconds(2);
    public static TimeSpan MinimumInterval { get; set; } = TimeSpan.FromSeconds(20);

    private static DispatcherQueueTimer? _timer;
    private static long _lastRun = long.MinValue / 2;

    /// <summary>Collections run so far (diagnostics).</summary>
    public static int Runs { get; private set; }

    /// <summary>Asks for a collection after the next quiet moment (UI thread only).</summary>
    public static void Request(DispatcherQueue? queue)
    {
        if (queue is null) return;
        if (_timer is null)
        {
            _timer = queue.CreateTimer();
            _timer.IsRepeating = false;
            _timer.Tick += (sender, _) =>
            {
                sender.Stop();
                Run();
            };
        }
        // Restarting pushes the run back: it happens once things have been quiet for a while.
        _timer.Stop();
        _timer.Interval = QuietDelay;
        _timer.Start();
    }

    private static void Run()
    {
        var now = Environment.TickCount64;
        if (now - _lastRun < (long)MinimumInterval.TotalMilliseconds)
        {
            // Too soon after the last one: try again when the interval is over.
            _timer!.Interval = TimeSpan.FromMilliseconds(Math.Max(100, _lastRun + (long)MinimumInterval.TotalMilliseconds - now));
            _timer.Start();
            return;
        }
        _lastRun = now;
        Runs++;
        GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, blocking: true, compacting: true);
    }
}
