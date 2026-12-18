using System.Runtime.CompilerServices;

namespace D1V.Controls;

/// <summary>
/// Runs the asynchronous work of an event handler (a click, a drop, a paste) without letting its
/// failure escape. An exception thrown out of an <c>async void</c> handler goes to the XAML
/// dispatcher and from there to the app's last-chance handler; here it is caught where it happened
/// and reported through <see cref="Failed"/> (the app logs it and shows its "Something went wrong"
/// bar). Event handlers in the views use <c>(_, _) =&gt; AsyncHandler.Run(...)</c> instead of async
/// lambdas, and every <c>async void</c> method catches what it awaits (a source test checks both).
/// </summary>
public static class AsyncHandler
{
    /// <summary>An awaited handler failed: the exception and the member it was started from.</summary>
    public static event Action<Exception, string>? Failed;

    /// <summary>Starts <paramref name="action"/>; a failure is reported, never rethrown.</summary>
    public static async void Run(Func<Task> action, [CallerMemberName] string where = "")
    {
        try { await action(); }
        catch (Exception error) { Report(error, where); }
    }

    /// <summary>Reports a failure caught in a handler. Cancellation is not a failure.</summary>
    public static void Report(Exception error, [CallerMemberName] string where = "")
    {
        if (error is OperationCanceledException) return;
        System.Diagnostics.Debug.WriteLine($"handler {where} failed: {error}");
        try { Failed?.Invoke(error, where); }
        catch (Exception) { }
    }
}
