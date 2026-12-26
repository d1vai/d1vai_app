using System.Text.Json;
using System.Threading.Channels;
using D1V.Core.Json;
using D1V.Core.Protocol;
using D1V.Core.Transcript;
using D1V.Core.Transport;

namespace D1V.Core.Client;

// Port of LocalClient.swift: JSON-RPC over a line transport, with hello and version check,
// request timeouts, reconnect with backoff, subscription replay from a cursor and provider calls.

public enum LocalConnectionKind { Idle, Connecting, Connected, Reconnecting, Incompatible, Stopped }

/// <param name="Methods">While connected: the methods the daemon listed in <c>hello</c>, or null when it did not list them (an older daemon).</param>
public sealed record LocalConnectionState(LocalConnectionKind Kind, string? DaemonVersion = null, int Attempt = 0, int DaemonProtocol = 0,
    ValueList<string>? Methods = null)
{
    public static readonly LocalConnectionState Idle = new(LocalConnectionKind.Idle);
    public static readonly LocalConnectionState Connecting = new(LocalConnectionKind.Connecting);
    public static readonly LocalConnectionState Stopped = new(LocalConnectionKind.Stopped);
    public static LocalConnectionState Connected(string daemonVersion, ValueList<string>? methods = null) =>
        new(LocalConnectionKind.Connected, daemonVersion, Methods: methods);
    public static LocalConnectionState Reconnecting(int attempt) => new(LocalConnectionKind.Reconnecting, Attempt: attempt);
    public static LocalConnectionState Incompatible(int daemonProtocol) => new(LocalConnectionKind.Incompatible, DaemonProtocol: daemonProtocol);

    public bool IsConnected => Kind == LocalConnectionKind.Connected;

    /// <summary>
    /// What the daemon's <c>hello</c> list says about <paramref name="method"/>: null when there is no list
    /// (not connected, or an older daemon), so only a <c>method_not_found</c> answer can tell.
    /// </summary>
    public bool? Lists(string method) => Methods is { } methods ? methods.Contains(method, StringComparer.Ordinal) : null;
}

/// <summary>Something the daemon pushed, or a change of the connection.</summary>
public abstract record LocalNotification
{
    public sealed record Event(LocalEvent Value) : LocalNotification;
    public sealed record StreamDelta(LocalStreamDelta Value) : LocalNotification;
    public sealed record SessionChanged(LocalSessionInfo Value) : LocalNotification;
    public sealed record TaskChanged(LocalTaskInfo Value) : LocalNotification;
    public sealed record InboxChanged(LocalInboxChanged Value) : LocalNotification;
    public sealed record SchedulesChanged(LocalSchedulesList Value) : LocalNotification;
    public sealed record Connection(LocalConnectionState State) : LocalNotification;
    public sealed record Unknown(string Method) : LocalNotification;
}

/// <remarks><see cref="FrameTooLarge"/>: the connection ended because the daemon sent a frame over the transport's limit
/// (<see cref="LineFramer.MaxLineBytes"/>); every call that was waiting fails with it. The client reconnects.</remarks>
public enum LocalClientErrorKind { NotConnected, TimedOut, Disconnected, Rpc, VersionMismatch, InvalidReply, FrameTooLarge }

public sealed class LocalClientException : Exception
{
    public LocalClientErrorKind Kind { get; }
    public string? Method { get; }
    public LocalRpcError? Rpc { get; }
    public int DaemonProtocol { get; }

    private LocalClientException(LocalClientErrorKind kind, string message, string? method = null, LocalRpcError? rpc = null, int daemonProtocol = 0)
        : base(message)
    {
        Kind = kind;
        Method = method;
        Rpc = rpc;
        DaemonProtocol = daemonProtocol;
    }

    public static LocalClientException NotConnected() => new(LocalClientErrorKind.NotConnected, "not connected to the local agent");
    public static LocalClientException TimedOut(string method) => new(LocalClientErrorKind.TimedOut, $"{method} timed out", method);
    public static LocalClientException Disconnected() => new(LocalClientErrorKind.Disconnected, "the connection to the local agent ended");
    public static LocalClientException FromRpc(LocalRpcError error) => new(LocalClientErrorKind.Rpc, error.Message, rpc: error);
    public static LocalClientException VersionMismatch(int daemonProtocol) =>
        new(LocalClientErrorKind.VersionMismatch, $"the local agent speaks protocol {daemonProtocol}", daemonProtocol: daemonProtocol);
    public static LocalClientException FrameTooLarge() =>
        new(LocalClientErrorKind.FrameTooLarge, "the local agent sent a frame larger than the limit; the connection was reset");
    public static LocalClientException InvalidReply(string method) => new(LocalClientErrorKind.InvalidReply, $"{method} answered in an unexpected shape", method);

    /// <summary>True when the daemon does not know the method (an older daemon).</summary>
    public bool IsMethodNotFound => Kind == LocalClientErrorKind.Rpc && Rpc?.Code == LocalErrorCode.MethodNotFound;
    public bool IsRpc(LocalErrorCode code) => Kind == LocalClientErrorKind.Rpc && Rpc?.Code == code;
}

public static class LocalErrorExtensions
{
    /// <summary>True when the daemon does not know the method (an older daemon).</summary>
    public static bool IsMethodNotFound(this Exception error) => error is LocalClientException { IsMethodNotFound: true };
}

/// <summary>Reconnect delays: base × 2^(attempt−1), at most <c>Maximum</c>.</summary>
public sealed record LocalBackoff(TimeSpan Base, TimeSpan Maximum)
{
    public static readonly LocalBackoff Default = new(TimeSpan.FromMilliseconds(250), TimeSpan.FromSeconds(8));

    public TimeSpan Delay(int attempt)
    {
        var exponent = Math.Min(Math.Max(attempt - 1, 0), 20);
        var delay = Base * (1L << exponent);
        return delay < Maximum ? delay : Maximum;
    }
}

public delegate Task<LocalProviderResult> LocalProviderHandler(LocalProviderCall call, CancellationToken cancellationToken);

/// <summary>
/// One logical connection to the daemon that survives restarts of either side. Thread-safe;
/// notifications are delivered on <see cref="Notifications"/> in arrival order.
/// </summary>
public sealed class LocalClient
{
    public delegate Task<ILocalTransport> Connector(CancellationToken cancellationToken);

    private readonly object _lock = new();
    private readonly Connector _connector;
    private readonly string _clientName;
    private readonly string _clientVersion;
    private readonly TimeSpan _requestTimeout;
    private readonly LocalBackoff _backoff;
    private readonly Channel<LocalNotification> _notifications =
        Channel.CreateUnbounded<LocalNotification>(new UnboundedChannelOptions { SingleReader = false, SingleWriter = false });

    private ILocalTransport? _transport;
    /// <summary>
    /// Completes with the current connection once its <c>hello</c> was answered and checked. Calls made
    /// between connecting and that answer wait on it: the daemon refuses anything before <c>hello</c>.
    /// </summary>
    private TaskCompletionSource<ILocalTransport>? _helloDone;
    private CancellationTokenSource? _run;
    private Task? _runTask;
    private long _nextId = 1;
    private readonly Dictionary<long, TaskCompletionSource<JsonDocument>> _pending = [];
    private LocalProviderHandler? _providerHandler;
    private readonly Dictionary<string, long> _subscriptions = new(StringComparer.Ordinal);
    private readonly Dictionary<string, LocalProvidersRegisterParams> _registeredProviders = new(StringComparer.Ordinal);
    /// <summary>Methods the current connection's daemon answered with <c>method_not_found</c>. Cleared by every <c>hello</c>.</summary>
    private readonly HashSet<string> _notFound = new(StringComparer.Ordinal);

    public LocalClient(Connector connector, string clientName = "app", string clientVersion = "0", TimeSpan? requestTimeout = null,
        LocalBackoff? backoff = null)
    {
        _connector = connector;
        _clientName = clientName;
        _clientVersion = clientVersion;
        _requestTimeout = requestTimeout ?? TimeSpan.FromSeconds(15);
        _backoff = backoff ?? LocalBackoff.Default;
    }

    public ChannelReader<LocalNotification> Notifications => _notifications.Reader;
    public LocalConnectionState State { get; private set; } = LocalConnectionState.Idle;
    public LocalHelloResult? Daemon { get; private set; }

    /// <summary>
    /// Whether the connected daemon offers <paramref name="method"/>. With a <c>methods</c> list in its
    /// <c>hello</c>, the list answers from the start; without one (an older daemon), every method counts
    /// as offered until a call answers <c>method_not_found</c>. Both reset when a new connection says hello.
    /// </summary>
    public bool Supports(string method)
    {
        lock (_lock)
        {
            if (_notFound.Contains(method)) return false;
            return Daemon?.Methods is not { } methods || methods.Contains(method, StringComparer.Ordinal);
        }
    }

    /// <summary>The per-session cursors restored after a reconnect ("" is the global subscription).</summary>
    public IReadOnlyDictionary<string, long> ActiveSubscriptions
    {
        get { lock (_lock) return new Dictionary<string, long>(_subscriptions); }
    }

    // MARK: Lifecycle

    public void Start()
    {
        lock (_lock)
        {
            if (_runTask is not null) return;
            _run = new CancellationTokenSource();
            var token = _run.Token;
            _runTask = Task.Run(() => RunAsync(token));
        }
    }

    public void Stop()
    {
        ILocalTransport? transport;
        lock (_lock)
        {
            _run?.Cancel();
            _run = null;
            _runTask = null;
            transport = _transport;
            _transport = null;
            _helloDone?.TrySetException(LocalClientException.Disconnected());
            _helloDone = null;
        }
        transport?.Close();
        FailPending(LocalClientException.Disconnected());
        SetState(LocalConnectionState.Stopped);
    }

    public void SetProviderHandler(LocalProviderHandler? handler)
    {
        lock (_lock) _providerHandler = handler;
    }

    private void SetState(LocalConnectionState state)
    {
        lock (_lock)
        {
            if (State == state) return;
            State = state;
        }
        _notifications.Writer.TryWrite(new LocalNotification.Connection(state));
    }

    private async Task RunAsync(CancellationToken token)
    {
        var attempt = 0;
        while (!token.IsCancellationRequested)
        {
            SetState(attempt == 0 ? LocalConnectionState.Connecting : LocalConnectionState.Reconnecting(attempt));
            // This loop's own connection: after Stop() and Start() a newer loop may own _transport.
            ILocalTransport? current = null;
            TaskCompletionSource<ILocalTransport>? helloDone = null;
            try
            {
                var transport = await _connector(token).ConfigureAwait(false);
                current = transport;
                token.ThrowIfCancellationRequested();
                helloDone = new TaskCompletionSource<ILocalTransport>(TaskCreationOptions.RunContinuationsAsynchronously);
                lock (_lock)
                {
                    _transport = transport;
                    _helloDone = helloDone;
                }
                var reader = Task.Run(() => ReadAsync(transport, token));
                var hello = await HelloAsync(token).ConfigureAwait(false);
                if (hello.Protocol != LocalProtocolVersion.Version) throw LocalClientException.VersionMismatch(hello.Protocol);
                token.ThrowIfCancellationRequested();
                lock (_lock)
                {
                    // Possibly another daemon than before: forget what the last one lacked.
                    Daemon = hello;
                    _notFound.Clear();
                }
                // Calls that waited for the handshake go out now, before the restored subscriptions.
                helloDone.TrySetResult(transport);
                attempt = 0;
                await RestoreAfterConnectAsync().ConfigureAwait(false);
                if (!token.IsCancellationRequested) SetState(LocalConnectionState.Connected(hello.DaemonVersion, hello.Methods));
                await reader.ConfigureAwait(false);
            }
            catch (Exception error)
            {
                helloDone?.TrySetException(error is LocalClientException { Kind: LocalClientErrorKind.VersionMismatch } mismatch
                    ? mismatch
                    : LocalClientException.Disconnected());
                Drop(current);
                if (token.IsCancellationRequested) return;
                int? incompatible = error switch
                {
                    LocalClientException { Kind: LocalClientErrorKind.VersionMismatch } v => v.DaemonProtocol,
                    LocalClientException e when e.IsRpc(LocalErrorCode.VersionMismatch) => 0,
                    _ => null,
                };
                if (incompatible is { } version)
                {
                    SetState(LocalConnectionState.Incompatible(version));
                    lock (_lock) _runTask = null;
                    return;
                }
            }
            if (token.IsCancellationRequested) return;
            attempt += 1;
            SetState(LocalConnectionState.Reconnecting(attempt));
            try { await Task.Delay(_backoff.Delay(attempt), token).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
        }
    }

    private async Task ReadAsync(ILocalTransport transport, CancellationToken token)
    {
        LocalClientException ended = LocalClientException.Disconnected();
        try
        {
            await foreach (var line in transport.ReadLinesAsync(token).ConfigureAwait(false)) Handle(line);
        }
        catch (LocalTransportException e) when (e.Error == LocalTransportError.FrameTooLarge)
        {
            // Tell the waiting calls why, so a caller that asked for a large page can ask for a smaller one.
            ended = LocalClientException.FrameTooLarge();
        }
        catch (Exception)
        {
            // The connection failed; it ends below like a clean close.
        }
        ConnectionEnded(transport, ended);
    }

    private void Drop(ILocalTransport? connection)
    {
        if (connection is null) return;
        connection.Close();
        bool owned;
        lock (_lock)
        {
            owned = ReferenceEquals(_transport, connection);
            if (owned)
            {
                _transport = null;
                _helloDone?.TrySetException(LocalClientException.Disconnected());
                _helloDone = null;
            }
        }
        if (owned) FailPending(LocalClientException.Disconnected());
    }

    private void ConnectionEnded(ILocalTransport ended, LocalClientException error)
    {
        lock (_lock)
        {
            if (!ReferenceEquals(_transport, ended)) return;
            _transport = null;
            _helloDone?.TrySetException(error);
            _helloDone = null;
        }
        FailPending(error);
    }

    private async Task RestoreAfterConnectAsync()
    {
        KeyValuePair<string, long>[] subscriptions;
        LocalProvidersRegisterParams[] providers;
        lock (_lock)
        {
            subscriptions = _subscriptions.OrderBy(s => s.Key, StringComparer.Ordinal).ToArray();
            providers = _registeredProviders.Values.ToArray();
        }
        foreach (var (sessionId, afterSeq) in subscriptions)
        {
            var parameters = new LocalEventsSubscribeParams(sessionId.Length == 0 ? null : sessionId, sessionId.Length == 0 ? 0 : afterSeq);
            try { await CallAsync<LocalEventsSubscribeParams, LocalEmpty>(LocalMethod.EventsSubscribe, parameters).ConfigureAwait(false); }
            catch (Exception) { /* the next reconnect tries again */ }
        }
        foreach (var parameters in providers)
        {
            try { await CallAsync<LocalProvidersRegisterParams, LocalEmpty>(LocalMethod.ProvidersRegister, parameters).ConfigureAwait(false); }
            catch (Exception) { }
        }
    }

    // MARK: Incoming frames

    internal void Handle(string line)
    {
        JsonDocument document;
        try { document = JsonDocument.Parse(line, Wire.DocumentOptions); }
        catch (JsonException) { return; }
        LocalFrame frame;
        try { frame = LocalFrame.Classify(document.RootElement); }
        catch (Exception) { document.Dispose(); return; }
        switch (frame.Kind)
        {
            case LocalFrameKind.Response:
                TaskCompletionSource<JsonDocument>? slot;
                lock (_lock)
                {
                    if (_pending.Remove(frame.Id, out slot)) { }
                }
                if (slot is null) { document.Dispose(); return; }
                if (frame.Error is { } error)
                {
                    document.Dispose();
                    slot.TrySetException(LocalClientException.FromRpc(error));
                }
                else if (!slot.TrySetResult(document)) document.Dispose();
                return;
            case LocalFrameKind.Notification:
                var notification = DecodeNotification(frame.Method!, document.RootElement);
                document.Dispose();
                if (notification is null) return;
                if (notification is LocalNotification.Event e) NoteSeen(e.Value);
                _notifications.Writer.TryWrite(notification);
                return;
            default:
                // A provider call can take a while (a browser action); keep reading meanwhile.
                var id = frame.Id;
                var method = frame.Method!;
                _ = Task.Run(() => AnswerAsync(id, method, document));
                return;
        }
    }

    /// <summary>The notification a line carries, or null for anything else (a response, a malformed line).</summary>
    public static LocalNotification? DecodeIncoming(string line)
    {
        try
        {
            using var document = JsonDocument.Parse(line, Wire.DocumentOptions);
            var frame = LocalFrame.Classify(document.RootElement);
            return frame.Kind == LocalFrameKind.Notification ? DecodeNotification(frame.Method!, document.RootElement) : null;
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>A notification's params; null when they are malformed. An unknown method stays <see cref="LocalNotification.Unknown"/>.</summary>
    public static LocalNotification? DecodeNotification(string method, JsonElement root)
    {
        try
        {
            JsonElement Params() => root.Member("params");
            return method switch
            {
                LocalNotificationMethod.Event => new LocalNotification.Event(LocalEvent.Read(Params())),
                LocalNotificationMethod.StreamDelta => new LocalNotification.StreamDelta(LocalStreamDelta.Read(Params())),
                LocalNotificationMethod.SessionChanged => new LocalNotification.SessionChanged(LocalSessionInfo.Read(Params())),
                LocalNotificationMethod.TaskChanged => new LocalNotification.TaskChanged(LocalTaskInfo.Read(Params())),
                LocalNotificationMethod.InboxChanged => new LocalNotification.InboxChanged(LocalInboxChanged.Read(Params())),
                LocalNotificationMethod.SchedulesChanged => new LocalNotification.SchedulesChanged(LocalSchedulesList.Read(Params())),
                _ => new LocalNotification.Unknown(method),
            };
        }
        catch (Exception e) when (e is WireFormatException or InvalidOperationException or FormatException)
        {
            return null;
        }
    }

    public static LocalNotification? DecodeNotification(string method, string line)
    {
        try
        {
            using var document = JsonDocument.Parse(line, Wire.DocumentOptions);
            return DecodeNotification(method, document.RootElement);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private void NoteSeen(LocalEvent e)
    {
        lock (_lock)
        {
            if (_subscriptions.TryGetValue(e.SessionId, out var seen) && e.Seq > seen) _subscriptions[e.SessionId] = e.Seq;
        }
    }

    private async Task AnswerAsync(long id, string method, JsonDocument document)
    {
        string reply;
        using (document)
        {
            if (method == LocalProviderMethod.Call)
            {
                LocalProviderHandler? handler;
                lock (_lock) handler = _providerHandler;
                if (handler is null)
                {
                    reply = LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(LocalErrorCode.Unavailable, "no provider registered in this app"));
                }
                else
                {
                    LocalProviderCall? call = null;
                    try { call = LocalProviderCall.Read(document.RootElement.Member("params")); }
                    catch (Exception e) when (e is WireFormatException or InvalidOperationException) { }
                    if (call is null)
                    {
                        reply = LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(LocalErrorCode.InvalidParams, "malformed provider.call params"));
                    }
                    else
                    {
                        try
                        {
                            var result = await handler(call, CancellationToken.None).ConfigureAwait(false);
                            reply = LocalFrameEncoder.Response(id, result);
                        }
                        catch (LocalRpcException e)
                        {
                            reply = LocalFrameEncoder.ErrorResponse(id, e.Error);
                        }
                        catch (Exception e)
                        {
                            reply = LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(LocalErrorCode.Internal, e.Message));
                        }
                    }
                }
            }
            else
            {
                reply = LocalFrameEncoder.ErrorResponse(id, new LocalRpcError(LocalErrorCode.MethodNotFound, method));
            }
        }
        ILocalTransport? transport;
        lock (_lock) transport = _transport;
        if (transport is null) return;
        try { await transport.SendAsync(reply).ConfigureAwait(false); }
        catch (Exception) { }
    }

    // MARK: Calls

    /// <summary>Calls <paramref name="method"/> and decodes its result.</summary>
    public Task<R> CallAsync<P, R>(string method, P? parameters, TimeSpan? timeout = null, CancellationToken cancellationToken = default)
        where P : class, IWire<P> where R : IWire<R> =>
        CallAsync<R>(method, parameters is null ? null : parameters.Write, timeout, cancellationToken);

    public async Task<R> CallAsync<R>(string method, Action<Utf8JsonWriter>? writeParams, TimeSpan? timeout = null,
        CancellationToken cancellationToken = default) where R : IWire<R> =>
        (await CallMeasuredAsync<R>(method, writeParams, false, timeout, cancellationToken).ConfigureAwait(false)).Value;

    /// <summary>A call that also says how large the reply was (in characters), when <paramref name="measure"/> asks.</summary>
    private async Task<(R Value, int Size)> CallMeasuredAsync<R>(string method, Action<Utf8JsonWriter>? writeParams, bool measure,
        TimeSpan? timeout = null, CancellationToken cancellationToken = default) where R : IWire<R>
    {
        ILocalTransport? transport;
        TaskCompletionSource<ILocalTransport>? gate;
        lock (_lock)
        {
            transport = _transport;
            if (transport is null) throw LocalClientException.NotConnected();
            gate = method == LocalMethod.Hello ? null : _helloDone;
        }
        var limit = timeout ?? _requestTimeout;
        var started = System.Diagnostics.Stopwatch.GetTimestamp();
        if (gate is not null && !gate.Task.IsCompletedSuccessfully)
        {
            // Connected, but the handshake is not answered yet: the daemon would refuse the call.
            try { transport = await gate.Task.WaitAsync(limit, cancellationToken).ConfigureAwait(false); }
            catch (TimeoutException) { throw LocalClientException.TimedOut(method); }
            limit -= System.Diagnostics.Stopwatch.GetElapsedTime(started);
            if (limit <= TimeSpan.Zero) throw LocalClientException.TimedOut(method);
        }
        long id;
        var slot = new TaskCompletionSource<JsonDocument>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_lock)
        {
            // The connection may have ended while the call waited.
            if (!ReferenceEquals(_transport, transport)) throw _transport is null ? LocalClientException.NotConnected() : LocalClientException.Disconnected();
            id = _nextId++;
            _pending[id] = slot;
        }
        var line = LocalFrameEncoder.Request(id, method, writeParams);
        using var timer = new CancellationTokenSource(limit);
        using var expire = timer.Token.Register(() => Expire(id, method));
        using var cancel = cancellationToken.Register(() =>
        {
            lock (_lock) _pending.Remove(id);
            slot.TrySetCanceled(cancellationToken);
        });
        try
        {
            await transport.SendAsync(line, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            lock (_lock) _pending.Remove(id);
            throw LocalClientException.Disconnected();
        }
        JsonDocument answered;
        try
        {
            answered = await slot.Task.ConfigureAwait(false);
        }
        catch (LocalClientException e) when (e.IsMethodNotFound)
        {
            // Only for the connection that answered: a newer one may be another daemon.
            lock (_lock)
                if (ReferenceEquals(_transport, transport)) _notFound.Add(method);
            throw;
        }
        using var reply = answered;
        try
        {
            return (LocalFrameReader.Result<R>(reply.RootElement), measure ? reply.RootElement.GetRawText().Length : 0);
        }
        catch (Exception e) when (e is WireFormatException or InvalidOperationException or FormatException or KeyNotFoundException)
        {
            throw LocalClientException.InvalidReply(method);
        }
    }

    private void Expire(long id, string method)
    {
        TaskCompletionSource<JsonDocument>? slot;
        lock (_lock) _pending.Remove(id, out slot);
        slot?.TrySetException(LocalClientException.TimedOut(method));
    }

    private void FailPending(LocalClientException error)
    {
        TaskCompletionSource<JsonDocument>[] slots;
        lock (_lock)
        {
            slots = _pending.Values.ToArray();
            _pending.Clear();
        }
        foreach (var slot in slots) slot.TrySetException(error);
    }

    // MARK: Methods (method.rs)

    public Task<LocalHelloResult> HelloAsync(CancellationToken cancellationToken = default) =>
        CallAsync<LocalHelloParams, LocalHelloResult>(LocalMethod.Hello, new LocalHelloParams(_clientVersion, Client: _clientName),
            TimeSpan.FromSeconds(5), cancellationToken);

    public async Task<ValueList<LocalSessionInfo>> ListSessionsAsync(bool includeArchived = false) =>
        (await CallAsync<LocalSessionsListParams, LocalSessionsListResult>(LocalMethod.SessionsList, new LocalSessionsListParams(includeArchived)).ConfigureAwait(false)).Sessions;

    public async Task<LocalSessionInfo> CreateSessionAsync(LocalSessionsCreateParams parameters) =>
        await ResolveCreatedAsync(await CallAsync<LocalSessionsCreateParams, LocalCreatedSession>(LocalMethod.SessionsCreate, parameters).ConfigureAwait(false)).ConfigureAwait(false);

    private async Task<LocalSessionInfo> ResolveCreatedAsync(LocalCreatedSession created) =>
        created.Session ?? (await GetSessionAsync(created.Reference!).ConfigureAwait(false)).Session;

    public Task<LocalSessionsGetResult> GetSessionAsync(string sessionId) =>
        CallAsync<LocalSessionRef, LocalSessionsGetResult>(LocalMethod.SessionsGet, new LocalSessionRef(sessionId));

    public Task<LocalSessionsSendResult> SendAsync(LocalSessionsSendParams parameters) =>
        CallAsync<LocalSessionsSendParams, LocalSessionsSendResult>(LocalMethod.SessionsSend, parameters);

    public Task InterruptAsync(string sessionId) => CallAsync<LocalSessionRef, LocalEmpty>(LocalMethod.SessionsInterrupt, new LocalSessionRef(sessionId));

    /// <summary>Archives a session and reports whether its worktree was kept.</summary>
    public async Task<LocalArchiveResult> ArchiveSessionAsync(string sessionId)
    {
        try { return await CallAsync<LocalSessionRef, LocalArchiveResult>(LocalMethod.SessionsArchive, new LocalSessionRef(sessionId)).ConfigureAwait(false); }
        catch (LocalClientException e) when (e.Kind == LocalClientErrorKind.InvalidReply) { return new LocalArchiveResult(); }
    }

    public Task UpdateSessionAsync(LocalSessionsUpdateParams parameters) => CallAsync<LocalSessionsUpdateParams, LocalEmpty>(LocalMethod.SessionsUpdate, parameters);

    /// <summary>
    /// Starts or ends planning and gives the session as it is now. Throws when the daemon does not
    /// know planning: the session would go on working with its usual permissions.
    /// </summary>
    public async Task<LocalSessionInfo> SetPlanningAsync(string sessionId, bool plan, LocalPermissionPreset? preset = null)
    {
        var session = await CallAsync<LocalSessionsUpdateParams, LocalSessionInfo>(LocalMethod.SessionsUpdate,
            new LocalSessionsUpdateParams(sessionId, Preset: preset, Plan: plan)).ConfigureAwait(false);
        if (session.Plan != plan) throw new LocalPlanningUnsupportedException();
        return session;
    }

    /// <summary>Subscribes and remembers the cursor, so a reconnect resumes from the last event seen.</summary>
    public Task SubscribeAsync(string? sessionId = null, long afterSeq = 0)
    {
        var key = sessionId ?? "";
        lock (_lock) _subscriptions[key] = Math.Max(_subscriptions.GetValueOrDefault(key), afterSeq);
        return CallAsync<LocalEventsSubscribeParams, LocalEmpty>(LocalMethod.EventsSubscribe, new LocalEventsSubscribeParams(sessionId, afterSeq));
    }

    public Task<LocalEventsListResult> ListEventsAsync(LocalEventsListParams parameters) =>
        CallAsync<LocalEventsListParams, LocalEventsListResult>(LocalMethod.EventsList, parameters);

    /// <summary><see cref="ListEventsAsync"/> with the reply's size, to decide whether a page is worth keeping.</summary>
    public Task<(LocalEventsListResult Value, int Size)> HistoryPageAsync(LocalEventsListParams parameters) =>
        CallMeasuredAsync<LocalEventsListResult>(LocalMethod.EventsList, parameters.Write, true);

    public async Task<LocalApprovalReply> RespondAsync(LocalApprovalsRespondParams parameters) =>
        (await CallAsync<LocalApprovalsRespondParams, LocalApprovalsRespondResult>(LocalMethod.ApprovalsRespond, parameters).ConfigureAwait(false)).Status;

    public async Task<ValueList<LocalTaskInfo>> ListTasksAsync(LocalTasksListParams? parameters = null) =>
        (await CallAsync<LocalTasksListParams, LocalTasksListResult>(LocalMethod.TasksList, parameters ?? new LocalTasksListParams(IncludeFinished: true)).ConfigureAwait(false)).Tasks;

    public async Task<LocalTaskInfo> GetTaskAsync(string taskId) =>
        (await CallAsync<LocalTaskRef, LocalWrappedTask>(LocalMethod.TasksGet, new LocalTaskRef(taskId)).ConfigureAwait(false)).Task;

    public Task StopTaskAsync(string taskId) => CallAsync<LocalTaskRef, LocalEmpty>(LocalMethod.TasksStop, new LocalTaskRef(taskId));
    public Task StopSessionTasksAsync(string sessionId) => CallAsync<LocalSessionRef, LocalEmpty>(LocalMethod.TasksStopSession, new LocalSessionRef(sessionId));
    public Task RestartTaskAsync(string taskId) => CallAsync<LocalTaskRef, LocalEmpty>(LocalMethod.TasksRestart, new LocalTaskRef(taskId));
    public Task<LocalTasksTailResult> TailAsync(LocalTasksTailParams parameters) => CallAsync<LocalTasksTailParams, LocalTasksTailResult>(LocalMethod.TasksTail, parameters);
    public Task PinTaskAsync(string taskId, bool pinned) => CallAsync<LocalTasksPinParams, LocalEmpty>(LocalMethod.TasksPin, new LocalTasksPinParams(taskId, pinned));

    public async Task<ValueList<LocalGrant>> ListGrantsAsync() =>
        (await CallAsync<LocalGrantsListResult>(LocalMethod.GrantsList, null).ConfigureAwait(false)).Grants;

    public Task RevokeGrantAsync(string grantId) => CallAsync<LocalGrantsRevokeParams, LocalEmpty>(LocalMethod.GrantsRevoke, new LocalGrantsRevokeParams(grantId));

    /// <summary>Registers app-side tools; registered again after every reconnect.</summary>
    public Task RegisterProviderAsync(LocalProvidersRegisterParams parameters)
    {
        lock (_lock) _registeredProviders[parameters.Provider] = parameters;
        return CallAsync<LocalProvidersRegisterParams, LocalEmpty>(LocalMethod.ProvidersRegister, parameters);
    }

    // MARK: Composer methods (LocalComposerProtocol.swift)

    /// <summary>Returns the <c>rewound</c> event the daemon appended.</summary>
    public Task<LocalSessionsRewindResult> RewindSessionAsync(LocalSessionsRewindParams parameters) =>
        CallAsync<LocalSessionsRewindParams, LocalSessionsRewindResult>(LocalMethod.SessionsRewind, parameters);

    /// <summary>What a rewind would do to files, without doing it.</summary>
    public Task<LocalSessionsRewindPreview> PreviewRewindAsync(LocalSessionsRewindPreviewParams parameters) =>
        CallAsync<LocalSessionsRewindPreviewParams, LocalSessionsRewindPreview>(LocalMethod.SessionsRewindPreview, parameters, TimeSpan.FromSeconds(60));

    public async Task<ValueList<LocalInboxEntry>> ListInboxAsync(string sessionId) =>
        (await CallAsync<LocalSessionRef, LocalInboxListResult>(LocalMethod.InboxList, new LocalSessionRef(sessionId)).ConfigureAwait(false)).Items;

    public Task<LocalInboxEntry> CancelInboxAsync(LocalInboxItemRef item) => CallAsync<LocalInboxItemRef, LocalInboxEntry>(LocalMethod.InboxCancel, item);
    public Task<LocalInboxEntry> PromoteInboxAsync(LocalInboxItemRef item) => CallAsync<LocalInboxItemRef, LocalInboxEntry>(LocalMethod.InboxPromote, item);

    public Task<LocalFilesSearchResult> SearchFilesAsync(LocalFilesSearchParams parameters) =>
        CallAsync<LocalFilesSearchParams, LocalFilesSearchResult>(LocalMethod.FilesSearch, parameters);

    public async Task<ValueList<LocalCustomCommand>> ListCommandsAsync(string cwd) =>
        (await CallAsync<LocalCommandsListParams, LocalCommandsListResult>(LocalMethod.CommandsList, new LocalCommandsListParams(cwd)).ConfigureAwait(false)).Commands;

    public async Task<string> ExpandCommandAsync(LocalCommandsExpandParams parameters) =>
        (await CallAsync<LocalCommandsExpandParams, LocalCommandsExpandResult>(LocalMethod.CommandsExpand, parameters).ConfigureAwait(false)).Text;

    public async Task<LocalSessionInfo> ForkSessionAsync(LocalSessionsForkParams parameters) =>
        await ResolveCreatedAsync(await CallAsync<LocalSessionsForkParams, LocalCreatedSession>(LocalMethod.SessionsFork, parameters).ConfigureAwait(false)).ConfigureAwait(false);

    public async Task<LocalSessionInfo> SideSessionAsync(LocalSessionsSideParams parameters) =>
        await ResolveCreatedAsync(await CallAsync<LocalSessionsSideParams, LocalCreatedSession>(LocalMethod.SessionsSide, parameters).ConfigureAwait(false)).ConfigureAwait(false);

    /// <summary>Compaction asks the model for a summary: it gets longer than an ordinary call.</summary>
    public Task CompactSessionAsync(string sessionId) =>
        CallAsync<LocalSessionRef, LocalEmpty>(LocalMethod.SessionsCompact, new LocalSessionRef(sessionId), TimeSpan.FromSeconds(180));

    // MARK: Session options, environments, providers, account

    public Task<LocalModelsListResult> ListModelsAsync(string? cwd) =>
        CallAsync<LocalModelsListParams, LocalModelsListResult>(LocalMethod.ModelsList, new LocalModelsListParams(cwd));

    public Task<LocalEnvStatus> EnvStatusAsync(string cwd) => CallAsync<LocalEnvStatusParams, LocalEnvStatus>(LocalMethod.EnvStatus, new LocalEnvStatusParams(cwd));

    /// <summary>Writes cloud variables into a folder's .env. The values go straight to the daemon.</summary>
    public Task<LocalEnvMergeResult> MergeEnvAsync(LocalEnvMergeParams parameters) =>
        CallAsync<LocalEnvMergeParams, LocalEnvMergeResult>(LocalMethod.EnvMerge, parameters, TimeSpan.FromSeconds(30));

    public async Task<string> SaveProviderAsync(LocalProvidersSaveParams parameters) =>
        (await CallAsync<LocalProvidersSaveParams, LocalProvidersSaveResult>(LocalMethod.ProvidersSave, parameters).ConfigureAwait(false)).Id;

    public Task RemoveProviderAsync(string id) => CallAsync<LocalProvidersRemoveParams, LocalEmpty>(LocalMethod.ProvidersRemove, new LocalProvidersRemoveParams(id));

    public Task<LocalProvidersTestResult> TestProviderAsync(LocalProvidersTestParams parameters) =>
        CallAsync<LocalProvidersTestParams, LocalProvidersTestResult>(LocalMethod.ProvidersTest, parameters, TimeSpan.FromSeconds(30));

    public Task<LocalAccountStatus> AccountStatusAsync() =>
        CallAsync<LocalAccountEmptyParams, LocalAccountStatus>(LocalMethod.AccountStatus, LocalAccountEmptyParams.Instance);

    public Task SetDefaultEnvAsync(LocalSetDefaultEnvParams parameters) =>
        CallAsync<LocalSetDefaultEnvParams, LocalEmpty>(LocalMethod.AccountSetDefaultEnv, parameters);

    public Task ClearDefaultEnvAsync() => CallAsync<LocalAccountEmptyParams, LocalEmpty>(LocalMethod.AccountClearDefaultEnv, LocalAccountEmptyParams.Instance);
}

/// <summary>tasks.get answers the task, or <c>{"task": …}</c>.</summary>
internal sealed record LocalWrappedTask(LocalTaskInfo Task) : IWire<LocalWrappedTask>
{
    public static LocalWrappedTask Read(JsonElement e) =>
        new(e.Has("task", out var nested) && nested.ValueKind == JsonValueKind.Object ? LocalTaskInfo.Read(nested) : LocalTaskInfo.Read(e));

    public void Write(Utf8JsonWriter w) => Task.Write(w);
}
