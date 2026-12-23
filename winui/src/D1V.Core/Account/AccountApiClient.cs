using System.Globalization;
using System.Text;
using System.Text.Json;

namespace D1V.Core.Account;

/// <summary>
/// JSON client for the d1v.ai backend's account endpoints (APIClient.swift, AuthService.swift,
/// UserService.swift and the project calls of DefaultEnvironmentBootstrap).
///
/// The session is one bearer JWT, as on the Mac and the web: no refresh token exists. Two
/// additions follow the web client (<c>auth-token-refresh.ts</c>, <c>request.ts</c>) and the
/// backend's <c>POST /api/user/token/refresh</c> (sliding renewal of a still-valid login token,
/// same session id):
/// <list type="bullet">
/// <item>A 401 on an authenticated call first tries one quiet refresh. Concurrent 401s share that
/// one refresh (single flight); a request that carried an older token simply retries with the
/// current one. If the server confirms the token is invalid (the refresh answers 401) the session
/// is reported invalid once (<see cref="SessionInvalid"/>); if the refresh cannot reach a verdict
/// (offline, 5xx) the session is kept and only the request fails.</item>
/// <item><see cref="RefreshIfDueAsync"/> exchanges a token that has used a quarter of its lifetime
/// (or 12 hours) for a fresh one. Its failures are silent and never sign out.</item>
/// </list>
/// Thread-safe. Tokens never reach a log line, an exception message or <see cref="object.ToString"/>.
/// </summary>
public sealed class AccountApiClient
{
    public static readonly Uri DefaultBaseUrl = new("https://api.d1v.ai");
    /// <summary>Overrides the API base URL (tests and the local fake backend). https, or http to a loopback host only.</summary>
    public const string BaseUrlVariable = "D1V_API_BASE_URL";
    public const string ClientName = "d1vai_app";
    public const string UserAgent = "d1vai_app (Windows)";
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(30);
    /// <summary>The least time between two proactive refresh attempts.</summary>
    public static readonly TimeSpan MinimumRefreshInterval = TimeSpan.FromMinutes(5);

    private readonly IAccountHttp _http;
    private readonly Func<string> _locale;
    private readonly IAccountLog? _log;
    private readonly TimeProvider _time;
    private readonly object _gate = new();
    private string? _token;
    private Task<RefreshOutcome>? _refresh;
    private string? _refreshFor;
    private DateTimeOffset _lastProactiveAttempt = DateTimeOffset.MinValue;
    /// <summary>The last token the server refused to refresh (a hash would do; it never leaves memory).</summary>
    private string? _refusedToken;
    private string? _invalidReportedFor;

    public AccountApiClient(IAccountHttp http, Uri? baseUrl = null, Func<string>? locale = null, IAccountLog? log = null, TimeProvider? time = null)
    {
        _http = http;
        BaseUrl = baseUrl ?? DefaultBaseUrl;
        _locale = locale ?? (() => "en");
        _log = log;
        _time = time ?? TimeProvider.System;
    }

    public Uri BaseUrl { get; }

    /// <summary>The bearer token in use (normalized), or null. Never logged.</summary>
    public string? Token
    {
        get { lock (_gate) return _token; }
        set { lock (_gate) { _token = NormalizedToken(value); if (_token is not null) _invalidReportedFor = null; } }
    }

    /// <summary>A refresh produced a new token (any thread). The owner stores it.</summary>
    public event Action<string>? TokenRefreshed;

    /// <summary>The server confirmed the session is no longer valid (any thread). Raised once per token.</summary>
    public event Action? SessionInvalid;

    /// <summary>After each request: true when the server answered, false when it could not be reached (any thread).</summary>
    public event Action<bool>? Reachability;

    // MARK: Base URL

    /// <summary>
    /// <c>%D1V_API_BASE_URL%</c> when it is a usable https URL (or http to 127.0.0.1, ::1 or
    /// localhost, for the local fake backend), else production.
    /// </summary>
    public static Uri ResolveBaseUrl(Func<string, string?>? environment = null)
    {
        environment ??= Environment.GetEnvironmentVariable;
        return ParseBaseUrl(environment(BaseUrlVariable)) ?? DefaultBaseUrl;
    }

    public static Uri? ParseBaseUrl(string? raw)
    {
        var text = (raw ?? "").Trim().TrimEnd('/');
        if (text.Length == 0 || !Uri.TryCreate(text, UriKind.Absolute, out var url) || string.IsNullOrEmpty(url.Host)) return null;
        if (!string.IsNullOrEmpty(url.UserInfo)) return null;
        if (url.Scheme == Uri.UriSchemeHttps) return url;
        if (url.Scheme == Uri.UriSchemeHttp && url.IsLoopback) return url;
        return null;
    }

    public bool IsProduction => BaseUrl.Host.Equals(DefaultBaseUrl.Host, StringComparison.OrdinalIgnoreCase);

    // MARK: Sign-in (AuthService.swift). Every login call returns the bearer token.

    /// <summary>Emails a one-time code. Parameters go in the query string with no body, like the web client.</summary>
    public Task SendVerificationCodeAsync(string email, CancellationToken ct = default) =>
        SendAsync(AccountHttpMethod.Post, "/api/user/verify-code", [("email", email), ("locale", _locale())], null, null, ct);

    public Task<string> LoginWithCodeAsync(string email, string code, CancellationToken ct = default) =>
        PostForTokenAsync("/api/user/login", w => { w.WriteString("email", email); w.WriteString("verify_code", code); Locales(w); }, ct);

    public Task<string> LoginWithPasswordAsync(string email, string password, CancellationToken ct = default) =>
        PostForTokenAsync("/api/user/login/password", w => { w.WriteString("email", email); w.WriteString("password", password); Locales(w); }, ct);

    /// <summary>The page to open in the browser for a web OAuth provider.</summary>
    public Uri OAuthStartUrl(OAuthProvider provider, string redirect) =>
        Url($"/api/oauth/{provider.Id()}/start", [("redirectTo", redirect), ("locale", _locale()), ("client_language", _locale())]);

    public Task<string> OAuthExchangeAsync(OAuthProvider provider, string code, CancellationToken ct = default) =>
        PostForTokenAsync($"/api/oauth/{provider.Id()}/exchange", w => { w.WriteString("code", code); Locales(w); }, ct);

    /// <summary>Trades the code d1v.ai handed back after "Continue with D1V" for a token (PKCE).</summary>
    public Task<string> AppExchangeAsync(string code, string verifier, CancellationToken ct = default) =>
        PostForTokenAsync("/api/auth/app/exchange", w => { w.WriteString("code", code); w.WriteString("code_verifier", verifier); Locales(w); }, ct);

    // MARK: Account (UserService.swift)

    public async Task<AccountUser> UserInfoAsync(CancellationToken ct = default) =>
        AccountUser.Read(await RequireAsync(AccountHttpMethod.Get, "/api/user/info", null, null, null, ct).ConfigureAwait(false));

    public async Task<AccountMembership> MembershipAsync(CancellationToken ct = default) =>
        AccountMembership.Read(await RequireAsync(AccountHttpMethod.Get, "/api/user/membership", null, null, null, ct).ConfigureAwait(false));

    public Task AcceptInvitationAsync(string code, CancellationToken ct = default) =>
        SendAsync(AccountHttpMethod.Post, "/api/user/invitation/accept", null, Json(w => w.WriteString("invite_code", code)), null, ct);

    // MARK: Projects (ProjectService.swift, DevEnvironmentClient, ProjectDetailService.exportEnvVars)

    public async Task<AccountProject> ProjectAsync(string id, CancellationToken ct = default) =>
        AccountProject.Read(await RequireAsync(AccountHttpMethod.Get, "/api/projects/" + Uri.EscapeDataString(id), null, null, null, ct).ConfigureAwait(false));

    public async Task<IReadOnlyList<AccountProject>> ProjectsAsync(CancellationToken ct = default)
    {
        var payload = await RequestAsync(AccountHttpMethod.Get, "/api/projects", null, null, null, ct).ConfigureAwait(false);
        if (payload is not { ValueKind: JsonValueKind.Array } list) return [];
        return list.EnumerateArray().Select(AccountProject.Read).ToList();
    }

    /// <summary>Creates the project and waits for its services, which can take minutes.</summary>
    public async Task<DevEnvironmentResult> CreateDevEnvironmentAsync(DevEnvironmentRequest request, CancellationToken ct = default) =>
        DevEnvironmentResult.Read(await RequireAsync(AccountHttpMethod.Post, "/api/projects/create-with-integrations", null, request.ToJson(),
            TimeSpan.FromSeconds(480), ct).ConfigureAwait(false));

    /// <summary>The development variables of a project as <c>.env</c> text. Secret: never logged.</summary>
    public async Task<string> ExportEnvAsync(string projectId, CancellationToken ct = default)
    {
        var payload = await RequireAsync(AccountHttpMethod.Get, $"/api/projects/{Uri.EscapeDataString(projectId)}/env-vars/export", [("environment", "dev")],
            null, null, ct).ConfigureAwait(false);
        return Lenient.Str(payload, "content") ?? "";
    }

    // MARK: Refresh

    /// <summary>
    /// The proactive sliding refresh: when the token has used a quarter of its lifetime (or 12
    /// hours), and no attempt was made in the last five minutes, ask for a fresh one. True when the
    /// token changed. Never throws and never reports the session invalid.
    /// </summary>
    public async Task<bool> RefreshIfDueAsync(bool force = false, CancellationToken ct = default)
    {
        string? token;
        lock (_gate)
        {
            token = _token;
            var now = _time.GetUtcNow();
            if (token is null) return false;
            if (!force && !LoginTokenClaims.ShouldRefresh(token, now)) return false;
            if (!force && now - _lastProactiveAttempt < MinimumRefreshInterval) return false;
            _lastProactiveAttempt = now;
        }
        var outcome = await SharedRefreshAsync(token, ct).ConfigureAwait(false);
        return outcome == RefreshOutcome.Refreshed;
    }

    private enum RefreshOutcome { Refreshed, Invalid, Unknown }

    /// <summary>One refresh per token at a time: concurrent callers with the same token share it.</summary>
    private Task<RefreshOutcome> SharedRefreshAsync(string token, CancellationToken ct)
    {
        lock (_gate)
        {
            if (_refresh is { } running && _refreshFor == token) return running;
            _refreshFor = token;
            // Not tied to the first caller's cancellation: the others share this task.
            var task = RefreshCoreAsync(token, CancellationToken.None);
            _refresh = task;
            _ = task.ContinueWith(_ => { lock (_gate) if (ReferenceEquals(_refresh, task)) { _refresh = null; _refreshFor = null; } },
                CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
            return task;
        }
    }

    private async Task<RefreshOutcome> RefreshCoreAsync(string token, CancellationToken ct)
    {
        await Task.Yield();
        var request = Build(AccountHttpMethod.Post, "/api/user/token/refresh", null, null, null, token);
        AccountHttpResponse response;
        try
        {
            response = await TransportAsync(request, ct).ConfigureAwait(false);
        }
        catch (Exception)
        {
            _log.Trace("account: token refresh could not reach the server");
            return RefreshOutcome.Unknown;
        }
        try
        {
            var payload = AccountEnvelope.Payload(response.Body, response.Status);
            var fresh = payload is { ValueKind: JsonValueKind.String } s ? NormalizedToken(s.GetString()) : null;
            if (fresh is null) return RefreshOutcome.Unknown;
            bool changed;
            lock (_gate)
            {
                changed = _token == token;
                if (changed) _token = fresh;
            }
            if (!changed) return RefreshOutcome.Unknown; // signed out or switched meanwhile
            _log.Trace("account: token refreshed");
            TokenRefreshed?.Invoke(fresh);
            return RefreshOutcome.Refreshed;
        }
        catch (AccountApiException e) when (e.IsUnauthorized)
        {
            lock (_gate) _refusedToken = token;
            _log.Trace("account: token refresh refused (401)");
            return RefreshOutcome.Invalid;
        }
        catch (AccountApiException e)
        {
            // 403 for API keys, 5xx during a deploy: no verdict on the session.
            _log.Trace($"account: token refresh failed ({e.Kind}, {e.Status?.ToString(CultureInfo.InvariantCulture) ?? "-"})");
            return RefreshOutcome.Unknown;
        }
    }

    // MARK: Requests

    /// <summary>Endpoints where a 401 means "wrong credentials", not "session expired" (APIClient.isPublicEndpoint).</summary>
    public static bool IsPublicEndpoint(string path)
    {
        var p = path.Split('?')[0];
        return p.StartsWith("/api/user/login", StringComparison.Ordinal)
            || p == "/api/user/verify-code"
            || p.StartsWith("/api/user/password/", StringComparison.Ordinal)
            || p.StartsWith("/api/user/public/", StringComparison.Ordinal)
            || p.StartsWith("/api/oauth/", StringComparison.Ordinal)
            || p == "/api/auth/app/exchange"
            || p == "/api/user/token/refresh";
    }

    /// <summary>A request whose payload is ignored.</summary>
    public async Task SendAsync(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout, CancellationToken ct) =>
        _ = await RequestAsync(method, path, query, body, timeout, ct).ConfigureAwait(false);

    private async Task<JsonElement> RequireAsync(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout, CancellationToken ct) =>
        await RequestAsync(method, path, query, body, timeout, ct).ConfigureAwait(false)
            ?? throw new AccountApiException(AccountErrorKind.Decoding, "Response has no data");

    /// <summary>Sends a request and returns its payload (envelope unwrapped), recovering from a 401 as described on the class.</summary>
    public async Task<JsonElement?> RequestAsync(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout,
        CancellationToken ct = default)
    {
        var sent = Token;
        try
        {
            return await PerformAsync(method, path, query, body, timeout, sent, ct).ConfigureAwait(false);
        }
        catch (AccountApiException e) when (e.IsUnauthorized && sent is not null && !IsPublicEndpoint(path))
        {
            var current = Token;
            if (current is not null && current != sent)
            {
                // Another request already refreshed (or a new sign-in happened): retry with that token.
                return await RetryAsync(method, path, query, body, timeout, current, ct).ConfigureAwait(false);
            }
            if (current is null) throw;
            // The server already refused to refresh this token: no second attempt.
            bool refused;
            lock (_gate) refused = _refusedToken == sent;
            if (refused)
            {
                ReportInvalid(sent);
                throw;
            }
            var outcome = await SharedRefreshAsync(sent, ct).ConfigureAwait(false);
            switch (outcome)
            {
                case RefreshOutcome.Refreshed when Token is { } fresh:
                    return await RetryAsync(method, path, query, body, timeout, fresh, ct).ConfigureAwait(false);
                case RefreshOutcome.Invalid:
                    ReportInvalid(sent);
                    throw;
                default:
                    if (Token is { } other && other != sent) return await RetryAsync(method, path, query, body, timeout, other, ct).ConfigureAwait(false);
                    throw;
            }
        }
    }

    private async Task<JsonElement?> RetryAsync(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout,
        string token, CancellationToken ct)
    {
        try
        {
            return await PerformAsync(method, path, query, body, timeout, token, ct).ConfigureAwait(false);
        }
        catch (AccountApiException e) when (e.IsUnauthorized)
        {
            // A fresh token rejected as well: the session is gone.
            ReportInvalid(token);
            throw;
        }
    }

    private void ReportInvalid(string token)
    {
        lock (_gate)
        {
            if (_token != token || _invalidReportedFor == token) return;
            _invalidReportedFor = token;
        }
        _log.Trace("account: session rejected by the server");
        SessionInvalid?.Invoke();
    }

    private async Task<JsonElement?> PerformAsync(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout,
        string? token, CancellationToken ct)
    {
        var request = Build(method, path, query, body, timeout, token);
        var response = await TransportAsync(request, ct).ConfigureAwait(false);
        var payload = AccountEnvelope.Payload(response.Body, response.Status);
        return payload;
    }

    private async Task<AccountHttpResponse> TransportAsync(AccountHttpRequest request, CancellationToken ct)
    {
        try
        {
            var response = await _http.SendAsync(request, ct).ConfigureAwait(false);
            Reachability?.Invoke(true);
            return response;
        }
        catch (Exception e)
        {
            var error = AccountApiException.From(e);
            if (error.Kind == AccountErrorKind.Transport) Reachability?.Invoke(false);
            _log.Trace($"account: {request} failed: {error.Kind}");
            throw error;
        }
    }

    private async Task<string> PostForTokenAsync(string path, Action<Utf8JsonWriter> write, CancellationToken ct)
    {
        var payload = await RequestAsync(AccountHttpMethod.Post, path, null, Json(write), null, ct).ConfigureAwait(false);
        var token = payload is { ValueKind: JsonValueKind.String } s ? NormalizedToken(s.GetString()) : null;
        return token ?? throw new AccountApiException(AccountErrorKind.Decoding, "Empty token");
    }

    private void Locales(Utf8JsonWriter w)
    {
        var locale = _locale();
        w.WriteString("locale", locale);
        w.WriteString("client_language", locale);
    }

    private static byte[] Json(Action<Utf8JsonWriter> write)
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            write(w);
            w.WriteEndObject();
        }
        return stream.ToArray();
    }

    // MARK: Building

    private AccountHttpRequest Build(AccountHttpMethod method, string path, IReadOnlyList<(string, string?)>? query, byte[]? body, TimeSpan? timeout, string? token) =>
        new(method, Url(path, query), Headers(token), body, timeout ?? DefaultTimeout);

    /// <summary>The URL for <paramref name="path"/>, without a doubled <c>/api</c> when the base URL ends with it; <c>+</c> is escaped.</summary>
    public Uri Url(string path, IReadOnlyList<(string Name, string? Value)>? query = null)
    {
        var basePath = BaseUrl.AbsolutePath.TrimEnd('/');
        var endpoint = path;
        var inline = "";
        var mark = endpoint.IndexOf('?');
        if (mark >= 0) { inline = endpoint[(mark + 1)..]; endpoint = endpoint[..mark]; }
        if (!endpoint.StartsWith('/')) endpoint = "/" + endpoint;
        if (basePath.EndsWith("/api", StringComparison.Ordinal) && endpoint.StartsWith("/api/", StringComparison.Ordinal)) endpoint = endpoint["/api".Length..];
        var items = new List<string>();
        if (inline.Length > 0) items.Add(inline);
        foreach (var (name, value) in (query ?? []).OrderBy(q => q.Name, StringComparer.Ordinal))
            if (value is not null) items.Add(Uri.EscapeDataString(name) + "=" + Uri.EscapeDataString(value));
        var builder = new UriBuilder(BaseUrl) { Path = basePath + endpoint, Query = string.Join('&', items) };
        return builder.Uri;
    }

    /// <summary>Headers sent with every request; they mirror the Mac and web clients so gateways treat them alike.</summary>
    public Dictionary<string, string> Headers(string? token)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["Accept"] = "application/json",
            ["Content-Type"] = "application/json",
            ["User-Agent"] = UserAgent,
            ["X-D1V-Client"] = ClientName,
        };
        if (NormalizedToken(token) is { } bearer) headers["Authorization"] = "Bearer " + bearer;
        if (BaseUrl.Host.EndsWith("d1v.ai", StringComparison.OrdinalIgnoreCase))
        {
            headers["Origin"] = "https://www.d1v.ai";
            headers["Referer"] = "https://www.d1v.ai/";
        }
        var locale = _locale();
        if (locale.Length > 0)
        {
            headers["X-D1V-Locale"] = locale;
            headers["Accept-Language"] = locale;
        }
        return headers;
    }

    /// <summary>Trims, drops a <c>Bearer </c> prefix; null when empty.</summary>
    public static string? NormalizedToken(string? raw)
    {
        var token = (raw ?? "").Trim();
        if (token.StartsWith("bearer ", StringComparison.OrdinalIgnoreCase)) token = token["bearer ".Length..].Trim();
        return token.Length == 0 ? null : token;
    }

    public override string ToString() => $"AccountApiClient({BaseUrl}, {(Token is null ? "signed out" : "token set")})";

    internal static string Utf8(byte[] bytes) => Encoding.UTF8.GetString(bytes);
}
