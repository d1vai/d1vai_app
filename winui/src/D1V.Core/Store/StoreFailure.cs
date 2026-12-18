using System.Diagnostics;

namespace D1V.Core.Store;

/// <summary>Where an unexpected exception came from, for the app's last-chance handler.</summary>
public static class StoreFailure
{
    private static readonly string[] StoreNamespaces = ["D1V.Core.Store", "D1V.Core.Transcript"];

    /// <summary>
    /// True when <paramref name="error"/> (or an exception inside it) was thrown in the store's or the
    /// transcript reducer's code: the session's state may be half-applied, so the app rebuilds it
    /// from <c>events.list</c> (<see cref="LocalAgentStore.RebuildTranscriptAsync"/>) rather than only
    /// redrawing the page.
    /// </summary>
    public static bool IsFromStore(Exception error)
    {
        for (Exception? e = error; e is not null; e = e.InnerException)
        {
            if (e is AggregateException aggregate && aggregate.InnerExceptions.Any(IsFromStore)) return true;
            var frames = new StackTrace(e, fNeedFileInfo: false).GetFrames();
            foreach (var frame in frames)
            {
                var ns = frame.GetMethod()?.DeclaringType?.Namespace;
                if (ns is not null && StoreNamespaces.Any(n => ns == n || ns.StartsWith(n + ".", StringComparison.Ordinal))) return true;
            }
        }
        return false;
    }
}
