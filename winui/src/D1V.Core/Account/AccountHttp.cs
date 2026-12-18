using System.Net.Http.Headers;

namespace D1V.Core.Account;

// The HTTP seam of the account client (APIClient.swift's HTTPTransport). Production sends with
// HttpClient; tests and demo mode answer in process (FakeD1VBackend, DemoAccountBackend).

public enum AccountHttpMethod { Get, Post, Put, Patch, Delete }

/// <summary>
/// One prepared request. <see cref="ToString"/> never shows the Authorization header or the body
/// (a sign-in body carries a password or a code), so a request can be traced safely.
/// </summary>
public sealed record AccountHttpRequest(AccountHttpMethod Method, Uri Url, IReadOnlyDictionary<string, string> Headers, byte[]? Body, TimeSpan Timeout)
{
    public bool HasAuthorization => Headers.ContainsKey("Authorization");

    public override string ToString() =>
        $"{Method.ToString().ToUpperInvariant()} {Url.GetLeftPart(UriPartial.Path)}{(HasAuthorization ? " (authorized)" : "")}";
}

/// <summary>A response: status and body. Headers are not needed by any account call.</summary>
public sealed record AccountHttpResponse(int Status, byte[] Body)
{
    public override string ToString() => $"HTTP {Status} ({Body.Length} bytes)";
}

/// <summary>Sends a prepared request. Throws <see cref="AccountTransportException"/> when no response came back.</summary>
public interface IAccountHttp
{
    Task<AccountHttpResponse> SendAsync(AccountHttpRequest request, CancellationToken cancellationToken = default);
}

/// <summary>The request never produced a response (offline, timeout, TLS…). The message never carries a token.</summary>
public sealed class AccountTransportException(string message, bool timedOut = false, Exception? inner = null) : Exception(message, inner)
{
    public bool TimedOut { get; } = timedOut;
}

/// <summary><see cref="IAccountHttp"/> over <see cref="HttpClient"/>. Redirects are followed for GET only (HttpClient's rule).</summary>
public sealed class HttpClientAccountHttp : IAccountHttp, IDisposable
{
    private readonly HttpClient _client;
    private readonly bool _owns;

    public HttpClientAccountHttp(HttpClient? client = null)
    {
        _owns = client is null;
        _client = client ?? new HttpClient(new SocketsHttpHandler
        {
            // Cookies are never kept: the bearer token is the only credential.
            UseCookies = false,
            PooledConnectionLifetime = TimeSpan.FromMinutes(5),
        }) { Timeout = Timeout.InfiniteTimeSpan };
    }

    public async Task<AccountHttpResponse> SendAsync(AccountHttpRequest request, CancellationToken cancellationToken = default)
    {
        using var message = new HttpRequestMessage(Method(request.Method), request.Url);
        string? contentType = null;
        foreach (var (name, value) in request.Headers)
        {
            if (name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase)) { contentType = value; continue; }
            message.Headers.TryAddWithoutValidation(name, value);
        }
        if (request.Body is { } body)
        {
            message.Content = new ByteArrayContent(body);
            message.Content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType ?? "application/json");
        }
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(request.Timeout);
        try
        {
            using var response = await _client.SendAsync(message, HttpCompletionOption.ResponseContentRead, timeout.Token).ConfigureAwait(false);
            var bytes = await response.Content.ReadAsByteArrayAsync(timeout.Token).ConfigureAwait(false);
            return new AccountHttpResponse((int)response.StatusCode, bytes);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new AccountTransportException("The request timed out.", timedOut: true);
        }
        catch (HttpRequestException e)
        {
            // HttpRequestException messages name the host and the socket error, never headers.
            throw new AccountTransportException(e.Message, inner: e);
        }
    }

    private static HttpMethod Method(AccountHttpMethod method) => method switch
    {
        AccountHttpMethod.Get => HttpMethod.Get,
        AccountHttpMethod.Post => HttpMethod.Post,
        AccountHttpMethod.Put => HttpMethod.Put,
        AccountHttpMethod.Patch => HttpMethod.Patch,
        _ => HttpMethod.Delete,
    };

    public void Dispose()
    {
        if (_owns) _client.Dispose();
    }
}
