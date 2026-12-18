using System.IO.Pipes;
using System.Runtime.CompilerServices;
using System.Text;
using System.Threading.Channels;

namespace D1V.Core.Transport;

// Port of LocalTransport.swift. The daemon speaks NDJSON: one JSON-RPC frame per line.
// Production uses a per-user named pipe on Windows; tests and demo mode use ScriptedLocalTransport.

/// <summary>A line-oriented duplex connection to the daemon.</summary>
public interface ILocalTransport
{
    /// <summary>Sends one frame; a newline is appended. Throws <see cref="LocalTransportException"/> once closed.</summary>
    Task SendAsync(string line, CancellationToken cancellationToken = default);

    /// <summary>The incoming lines. Ends when the connection closes; throws when it fails.</summary>
    IAsyncEnumerable<string> ReadLinesAsync(CancellationToken cancellationToken = default);

    void Close();
}

public enum LocalTransportError { Closed, FrameTooLarge, ConnectFailed, Io }

public sealed class LocalTransportException(LocalTransportError error, string message, Exception? inner = null) : Exception(message, inner)
{
    public LocalTransportError Error { get; } = error;
}

/// <summary>
/// Splits a byte stream into lines. Keeps a partial frame (including a split UTF-8 sequence)
/// across reads, drops a trailing <c>\r</c>, skips empty lines, and refuses a frame over 32 MB.
/// </summary>
public sealed class LineFramer(int maxLineBytes = LineFramer.MaxLineBytes)
{
    public const int MaxLineBytes = 32 * 1024 * 1024;
    private byte[] _buffer = new byte[4096];
    private int _count;

    public int PendingByteCount => _count;

    public List<string> Append(ReadOnlySpan<byte> data)
    {
        EnsureCapacity(_count + data.Length);
        data.CopyTo(_buffer.AsSpan(_count));
        _count += data.Length;
        var lines = new List<string>();
        var start = 0;
        while (true)
        {
            var newline = Array.IndexOf(_buffer, (byte)'\n', start, _count - start);
            if (newline < 0) break;
            var end = newline;
            if (end > start && _buffer[end - 1] == (byte)'\r') end--;
            if (end > start) lines.Add(Encoding.UTF8.GetString(_buffer, start, end - start));
            start = newline + 1;
        }
        if (start > 0)
        {
            Buffer.BlockCopy(_buffer, start, _buffer, 0, _count - start);
            _count -= start;
        }
        if (_count > maxLineBytes)
        {
            _count = 0;
            _buffer = new byte[4096];
            throw new LocalTransportException(LocalTransportError.FrameTooLarge, "a frame is larger than the limit");
        }
        return lines;
    }

    private void EnsureCapacity(int needed)
    {
        if (needed <= _buffer.Length) return;
        var size = _buffer.Length;
        while (size < needed) size *= 2;
        Array.Resize(ref _buffer, size);
    }
}

/// <summary>NDJSON over any duplex <see cref="Stream"/> (a named pipe in production).</summary>
public sealed class StreamTransport : ILocalTransport, IDisposable
{
    private readonly Stream _stream;
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly CancellationTokenSource _closed = new();
    private int _isClosed;

    public StreamTransport(Stream stream) => _stream = stream;

    public bool IsClosed => Volatile.Read(ref _isClosed) != 0;

    public async Task SendAsync(string line, CancellationToken cancellationToken = default)
    {
        if (IsClosed) throw new LocalTransportException(LocalTransportError.Closed, "the connection is closed");
        var bytes = Encoding.UTF8.GetBytes(line + "\n");
        await _writeLock.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            if (IsClosed) throw new LocalTransportException(LocalTransportError.Closed, "the connection is closed");
            await _stream.WriteAsync(bytes, cancellationToken).ConfigureAwait(false);
            await _stream.FlushAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (IOException e)
        {
            Close();
            throw new LocalTransportException(LocalTransportError.Io, e.Message, e);
        }
        catch (ObjectDisposedException e)
        {
            throw new LocalTransportException(LocalTransportError.Closed, "the connection is closed", e);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    public async IAsyncEnumerable<string> ReadLinesAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var framer = new LineFramer();
        var chunk = new byte[64 * 1024];
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _closed.Token);
        while (true)
        {
            int count;
            try
            {
                count = await _stream.ReadAsync(chunk, linked.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (_closed.IsCancellationRequested)
            {
                yield break;
            }
            catch (Exception e) when (e is IOException or ObjectDisposedException)
            {
                if (IsClosed) yield break;
                Close();
                throw new LocalTransportException(LocalTransportError.Io, e.Message, e);
            }
            if (count == 0)
            {
                Close();
                yield break;
            }
            List<string> lines;
            try
            {
                lines = framer.Append(chunk.AsSpan(0, count));
            }
            catch (LocalTransportException)
            {
                Close();
                throw;
            }
            foreach (var line in lines) yield return line;
        }
    }

    public void Close()
    {
        if (Interlocked.Exchange(ref _isClosed, 1) != 0) return;
        try { _closed.Cancel(); } catch (ObjectDisposedException) { }
        try { _stream.Dispose(); } catch { /* closing anyway */ }
    }

    public void Dispose() => Close();
}

/// <summary>
/// Connects to the daemon's named pipe. <see cref="PipeOptions.CurrentUserOnly"/> makes Windows
/// refuse a pipe served by another user's process (a squatted pipe name).
/// </summary>
public static class NamedPipeTransport
{
    public static async Task<ILocalTransport> ConnectAsync(DaemonEndpoint endpoint, TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        var pipe = new NamedPipeClientStream(endpoint.ServerName, endpoint.PipeName, PipeDirection.InOut,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try
        {
            await pipe.ConnectAsync((int)timeout.TotalMilliseconds, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception e) when (e is TimeoutException or IOException or UnauthorizedAccessException)
        {
            await pipe.DisposeAsync().ConfigureAwait(false);
            throw new LocalTransportException(LocalTransportError.ConnectFailed, $"cannot connect to {endpoint}: {e.Message}", e);
        }
        return new StreamTransport(pipe);
    }
}

/// <summary>
/// An in-memory transport. <c>responder</c> answers each sent line with reply lines; <c>Push</c>
/// delivers server-initiated lines; <c>Disconnect</c> ends the connection like a daemon restart.
/// </summary>
public sealed class ScriptedLocalTransport : ILocalTransport
{
    public delegate IEnumerable<string> Responder(string line, ScriptedLocalTransport transport);

    private readonly object _lock = new();
    private readonly List<string> _sent = [];
    private readonly Responder? _responder;
    private readonly Channel<string> _incoming = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });
    private bool _isClosed;

    public ScriptedLocalTransport(Responder? responder = null) => _responder = responder;

    /// <summary>Runs once when the connection closes, from either side.</summary>
    public Action? OnClose { get; set; }

    public IReadOnlyList<string> SentLines
    {
        get { lock (_lock) return _sent.ToArray(); }
    }

    public bool Closed
    {
        get { lock (_lock) return _isClosed; }
    }

    public void Push(string line)
    {
        lock (_lock)
        {
            if (_isClosed) return;
            _incoming.Writer.TryWrite(line);
        }
    }

    public void Disconnect(Exception? error = null)
    {
        Action? onClose;
        lock (_lock)
        {
            if (_isClosed) return;
            _isClosed = true;
            onClose = OnClose;
            _incoming.Writer.TryComplete(error);
        }
        onClose?.Invoke();
    }

    public Task SendAsync(string line, CancellationToken cancellationToken = default)
    {
        lock (_lock)
        {
            if (_isClosed) return Task.FromException(new LocalTransportException(LocalTransportError.Closed, "the connection is closed"));
            _sent.Add(line);
        }
        if (_responder is not null)
            foreach (var reply in _responder(line, this)) Push(reply);
        return Task.CompletedTask;
    }

    public async IAsyncEnumerable<string> ReadLinesAsync([EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        while (await _incoming.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false))
            while (_incoming.Reader.TryRead(out var line)) yield return line;
    }

    public void Close() => Disconnect();
}
