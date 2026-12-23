using D1V.Core.Client;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Store;

// Sessions open at their latest turns and load earlier ones on demand; approval cards the daemon no
// longer waits on are closed (port of the matching parts of LocalAgentStore.swift).
public sealed partial class LocalAgentStore
{
    /// <summary>Events read when a session is opened for the first time: small, to paint at once.</summary>
    internal const int TailSize = 64;

    /// <summary>Events per earlier page.</summary>
    internal const int OpenPageSize = 200;

    private readonly HashSet<string> _openingTails = new(StringComparer.Ordinal);
    private readonly HashSet<string> _loadingEarlier = new(StringComparer.Ordinal);

    /// <summary>
    /// The first read of a session not seen yet: its latest turns, so it opens at the end instead of
    /// building up from the first message. An older daemon ignores <c>before_seq</c> and answers from
    /// the start. Returns the seq to subscribe after.
    /// </summary>
    private async Task<long> ReadTailAsync(string sessionId)
    {
        _openingTails.Add(sessionId);
        try
        {
            var page = await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, 0, TailSize, BeforeSeq: 0)));
            if (page.Events.Count > 0)
            {
                var state = TranscriptState(sessionId);
                var first = page.Events[0].Seq;
                state.Begin(first, page.HasMore && first > 1);
                state.Apply(page.Events);
                Touched(state);
            }
        }
        catch (Exception)
        {
            // The subscription reads the whole log, as before.
        }
        finally
        {
            _openingTails.Remove(sessionId);
        }
        return TranscriptFor(sessionId).LastSeq;
    }

    /// <summary>
    /// Loads the page of events before the ones held (the reader reached the top). Does nothing
    /// while a page is on its way or when there is nothing older. A failure shows on the state
    /// (<see cref="LocalTranscriptState.EarlierError"/>) until a later call succeeds.
    /// </summary>
    public async Task LoadEarlierAsync(string sessionId)
    {
        var state = TranscriptState(sessionId);
        if (!state.Transcript.HasEarlier || state.Transcript.FirstHeldSeq is not { } first || !_loadingEarlier.Add(sessionId)) return;
        try
        {
            state.FailEarlier(null);
            var page = await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, 0, OpenPageSize, BeforeSeq: first)));
            // A rebuild emptied the transcript meanwhile: the page no longer belongs to it.
            if (state.Transcript.FirstHeldSeq != first) return;
            // An older daemon answers from the start, not the page before: it has no paging.
            if (page.Events.Count == 0 || page.Events[^1].Seq + 1 != first) state.EndEarlier();
            else state.Prepend(page.Events, page.HasMore && page.Events[0].Seq > 1);
        }
        catch (Exception e)
        {
            state.FailEarlier(Message(e));
        }
        finally
        {
            _loadingEarlier.Remove(sessionId);
            Touched(state);
        }
    }

    /// <summary>
    /// An approval card whose answer the daemon could not use. Closes it, reads what the session
    /// really did since (the turn may have gone on or ended) and says so in one line.
    /// </summary>
    private async Task StaleApprovalAsync(string approvalId, string sessionId)
    {
        var state = TranscriptState(sessionId);
        if (state.CloseApproval(approvalId)) Touched(state);
        try
        {
            var page = await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, state.Transcript.LastSeq, BackfillLimit(sessionId))));
            state.Apply(page.Events);
            Touched(state);
        }
        catch (Exception)
        {
            // The subscription brings what was missed.
        }
        await RefreshLiveTextAsync(sessionId);
        LastError = L.T("That request was already answered or has expired.");
    }
}
