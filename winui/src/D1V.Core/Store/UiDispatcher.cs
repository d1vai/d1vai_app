using System.Collections.Concurrent;
using System.Runtime.CompilerServices;

namespace D1V.Core.Store;

/// <summary>
/// The thread the store's state lives on (Swift's <c>@MainActor</c>). Every read and write of the
/// store happens there; work from other threads is posted to it. WinUI passes a dispatcher over
/// its <c>DispatcherQueue</c> (or <see cref="SynchronizationContextDispatcher"/> over the UI
/// thread's context); tests use <see cref="SingleThreadDispatcher"/>.
/// </summary>
public interface IUiDispatcher
{
    /// <summary>True when called on the dispatcher's thread.</summary>
    bool HasThreadAccess { get; }

    /// <summary>Runs <paramref name="action"/> on the dispatcher's thread, later, in posting order.</summary>
    void Post(Action action);
}

public static class UiDispatcherExtensions
{
    /// <summary><c>await dispatcher.SwitchTo()</c> continues on the dispatcher's thread.</summary>
    public static DispatcherAwaitable SwitchTo(this IUiDispatcher dispatcher) => new(dispatcher);

    /// <summary>Runs <paramref name="read"/> on the dispatcher's thread and returns its value.</summary>
    public static Task<T> InvokeAsync<T>(this IUiDispatcher dispatcher, Func<T> read)
    {
        if (dispatcher.HasThreadAccess) return Task.FromResult(read());
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        dispatcher.Post(() =>
        {
            try { done.SetResult(read()); }
            catch (Exception e) { done.SetException(e); }
        });
        return done.Task;
    }
}

/// <summary>Awaiting it moves the rest of the method to the dispatcher's thread (no hop when already there).</summary>
public readonly struct DispatcherAwaitable(IUiDispatcher dispatcher) : INotifyCompletion
{
    public DispatcherAwaitable GetAwaiter() => this;
    public bool IsCompleted => dispatcher.HasThreadAccess;
    public void OnCompleted(Action continuation) => dispatcher.Post(continuation);
    public void GetResult() { }
}

/// <summary>A dispatcher over a <see cref="SynchronizationContext"/>, e.g. WinUI's <c>DispatcherQueueSynchronizationContext</c>.</summary>
public sealed class SynchronizationContextDispatcher(SynchronizationContext context) : IUiDispatcher
{
    /// <summary>Over the calling thread's context; call it on the UI thread.</summary>
    public static SynchronizationContextDispatcher ForCurrentThread() =>
        new(SynchronizationContext.Current ?? throw new InvalidOperationException("the calling thread has no SynchronizationContext"));

    public bool HasThreadAccess => SynchronizationContext.Current == context;
    public void Post(Action action) => context.Post(static state => ((Action)state!)(), action);
}

/// <summary>
/// A thread of its own with a <see cref="SynchronizationContext"/> that posts back to it, so
/// <c>await</c> in code run there continues there: the main actor of tests and of a headless host.
/// </summary>
public sealed class SingleThreadDispatcher : IUiDispatcher, IDisposable
{
    private readonly BlockingCollection<Action> _queue = new();
    private readonly Thread _thread;
    private readonly Context _context;

    public SingleThreadDispatcher(string name = "D1V store")
    {
        _context = new Context(this);
        _thread = new Thread(Loop) { IsBackground = true, Name = name };
        _thread.Start();
    }

    public bool HasThreadAccess => Thread.CurrentThread == _thread;

    public void Post(Action action)
    {
        try { _queue.Add(action); }
        catch (InvalidOperationException) { } // disposed
    }

    /// <summary>Runs <paramref name="body"/> on the thread; its awaits continue there.</summary>
    public Task Run(Func<Task> body)
    {
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Post(async () =>
        {
            try { await body(); done.SetResult(); }
            catch (Exception e) { done.SetException(e); }
        });
        return done.Task;
    }

    public Task<T> Run<T>(Func<Task<T>> body)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        Post(async () =>
        {
            try { done.SetResult(await body()); }
            catch (Exception e) { done.SetException(e); }
        });
        return done.Task;
    }

    private void Loop()
    {
        SynchronizationContext.SetSynchronizationContext(_context);
        foreach (var action in _queue.GetConsumingEnumerable())
        {
            try { action(); }
            catch (Exception e) { UnhandledException?.Invoke(e); }
        }
    }

    /// <summary>An exception thrown by a posted action (async void bodies end up here).</summary>
    public event Action<Exception>? UnhandledException;

    public void Dispose() => _queue.CompleteAdding();

    private sealed class Context(SingleThreadDispatcher owner) : SynchronizationContext
    {
        public override void Post(SendOrPostCallback d, object? state) => owner.Post(() => d(state));

        public override void Send(SendOrPostCallback d, object? state)
        {
            if (owner.HasThreadAccess) { d(state); return; }
            using var done = new ManualResetEventSlim();
            owner.Post(() => { try { d(state); } finally { done.Set(); } });
            done.Wait();
        }

        public override SynchronizationContext CreateCopy() => this;
    }
}
