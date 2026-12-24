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

    /// <summary>Pages of idle sessions kept for an instant open: at most this many, each this small.</summary>
    internal const int WarmPageCount = 3;
    private const int WarmPageChars = 512 * 1024, WarmPageEvents = 200;

    private readonly HashSet<string> _openingTails = new(StringComparer.Ordinal);
    private readonly HashSet<string> _loadingEarlier = new(StringComparer.Ordinal);
    private (string Id, Task<(LocalEventsListResult Value, int Size)> Read)? _warming;
    private readonly List<(string Id, LocalEventsListResult Page)> _warmPages = [];

    /// <summary>Whether a preloaded page of the session waits to be shown (tests).</summary>
    internal bool IsWarm(string sessionId) => _warmPages.Exists(w => w.Id == sessionId);

    /// <summary>
    /// Reads the latest turns of an idle session before it is selected (the pointer rests on its row,
    /// or it is among the most recent): one read at a time, no subscription and no transcript until
    /// the session is opened. Opening it during the read joins that read.
    /// </summary>
    public async Task PreloadAsync(string sessionId)
    {
        if (!Connection.IsConnected || _warming is not null || _openedSessions.Contains(sessionId)) return;
        if (_directory[sessionId] is not { State: LocalSessionState.Idle, LastSeq: > 0 } info || TranscriptFor(sessionId).LastSeq != 0) return;
        if (_warmPages.Exists(w => w.Id == sessionId && w.Page.Events[^1].Seq == info.LastSeq)) return;
        var read = _client.HistoryPageAsync(new LocalEventsListParams(sessionId, 0, TailSize, BeforeSeq: 0));
        _warming = (sessionId, read);
        try
        {
            var (page, size) = await OnUi(read);
            if (size > WarmPageChars || page.Events.Count is 0 or > WarmPageEvents || !Connection.IsConnected) return;
            if (_openedSessions.Contains(sessionId) || page.Events[^1].Seq != info.LastSeq || _directory[sessionId]?.LastSeq != info.LastSeq) return;
            _warmPages.RemoveAll(w => w.Id == sessionId);
            if (_warmPages.Count >= WarmPageCount) _warmPages.RemoveAt(0);
            _warmPages.Add((sessionId, page));
        }
        catch (Exception)
        {
            // Speculative: opening the session reads it again and reports what goes wrong.
        }
        finally
        {
            _warming = null;
        }
    }

    /// <summary>After the lists are in: the most recent idle sessions are read ahead.</summary>
    private async Task PreloadRecentAsync()
    {
        var recent = _sessions.Take(4).Where(s => s.Id != SelectedSessionId && s.State == LocalSessionState.Idle).Take(2).Select(s => s.Id).ToArray();
        await DelayOnUi(_timing.PreloadDelay);
        foreach (var id in recent) await PreloadAsync(id);
    }

    private void Install(string sessionId, LocalEventsListResult page)
    {
        if (page.Events.Count == 0) return;
        var state = TranscriptState(sessionId);
        var first = page.Events[0].Seq;
        state.Begin(first, page.HasMore && first > 1);
        state.Apply(page.Events);
        Touched(state);
    }

    /// <summary>A preloaded page of the session, when it still ends where the session does.</summary>
    private bool InstallWarmPage(string sessionId)
    {
        var index = _warmPages.FindIndex(w => w.Id == sessionId);
        if (index < 0) return false;
        var page = _warmPages[index].Page;
        _warmPages.RemoveAt(index);
        if (_directory[sessionId] is not { State: LocalSessionState.Idle } info || page.Events[^1].Seq != info.LastSeq) return false;
        Install(sessionId, page);
        return true;
    }

    /// <summary>
    /// The first read of a session not seen yet: its latest turns, so it opens at the end instead of
    /// building up from the first message. An older daemon ignores <c>before_seq</c> and answers from
    /// the start. A read that fails is tried once more; then it throws, and Retry is offered (never
    /// the whole log instead). Returns the seq to subscribe after.
    /// </summary>
    private async Task<long> ReadTailAsync(string sessionId)
    {
        _openingTails.Add(sessionId);
        try
        {
            var joined = _warming is { } warming && warming.Id == sessionId ? warming.Read : null;
            if (!InstallWarmPage(sessionId))
            {
                for (var attempt = 0; ; attempt++)
                {
                    try
                    {
                        if (joined is not null && attempt == 0)
                        {
                            var (early, _) = await OnUi(joined);
                            if (early.Events.Count > 0 && early.Events[^1].Seq == _directory[sessionId]?.LastSeq)
                            {
                                Install(sessionId, early);
                                break;
                            }
                        }
                        Install(sessionId, await OnUi(_client.ListEventsAsync(new LocalEventsListParams(sessionId, 0, TailSize, BeforeSeq: 0))));
                        break;
                    }
                    catch (Exception) when (attempt == 0 && Connection.IsConnected)
                    {
                        await DelayOnUi(_timing.OpenRetryDelay);
                    }
                }
            }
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
