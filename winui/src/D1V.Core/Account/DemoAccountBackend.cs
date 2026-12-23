using System.Collections.Concurrent;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace D1V.Core.Account;

/// <summary>
/// An in-process stand-in for the d1v.ai backend's account routes, written from the real route
/// shapes in <c>backend_admin</c> (user/views.py, oauth_*/views.py, user_project/*): demo mode
/// (<c>--demo --demo-account</c>) and the tests run against it, never against production.
///
/// Routes: <c>POST /api/user/verify-code</c>, <c>POST /api/user/login</c>,
/// <c>POST /api/user/login/password</c>, <c>GET /api/oauth/{p}/start</c> (answers 302 to the
/// <c>d1vai://login</c> redirect with <c>oauth</c> and <c>code</c> added, as the bridge does),
/// <c>POST /api/oauth/{p}/exchange</c>, <c>POST /api/user/token/refresh</c>,
/// <c>GET /api/user/info</c>, <c>GET /api/user/membership</c>, <c>POST /api/user/invitation/accept</c>,
/// <c>GET /api/projects</c>, <c>GET /api/projects/{id}</c>, <c>POST /api/projects/create-with-integrations</c>,
/// <c>GET /api/projects/{id}/env-vars/export</c>. Envelopes are <c>{code, msg, data}</c>; a bad
/// token is HTTP 401 with <c>{"detail": "..."}</c>, like FastAPI.
///
/// Tokens are JWT-shaped (unsigned) with <c>exp</c>/<c>iat</c> and a session id, so the app's
/// refresh logic and the log scanner see realistic values. Nothing here is a real credential.
/// </summary>
public sealed class DemoAccountBackend : IAccountHttp
{
    public const string DemoEmail = "avery@example.com";
    public const string DemoPassword = "demo-password-not-real";
    public const string DemoCode = "246810";

    private readonly object _gate = new();
    private readonly Dictionary<string, Account> _accounts = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, Session> _sessions = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _exchangeCodes = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Project> _projects = new(StringComparer.Ordinal);
    private readonly ConcurrentQueue<string> _calls = new();
    private int _nextUser = 41;
    private int _nextProject = 1;
    private Func<DateTimeOffset> _now;

    public DemoAccountBackend(Func<DateTimeOffset>? now = null)
    {
        _now = now ?? (() => DateTimeOffset.UtcNow);
        AddAccount(DemoEmail, DemoPassword, nickname: "Avery", referral: "D1VLAB");
    }

    /// <summary>How long a login token lives (the backend's <c>auth.expire</c>, 100 hours by default).</summary>
    public TimeSpan TokenLifetime { get; set; } = TimeSpan.FromSeconds(360000);
    /// <summary>Delay before each answer (makes concurrency visible in tests).</summary>
    public TimeSpan Latency { get; set; } = TimeSpan.Zero;
    /// <summary>When set, the next requests whose path starts with the key answer this status (consumed per call).</summary>
    public ConcurrentDictionary<string, Queue<int>> Failures { get; } = new(StringComparer.Ordinal);
    /// <summary>The PAI key handed out for new device projects. Fake.</summary>
    public string PaiKeyPrefix { get; set; } = "sk-demo-pai-";
    /// <summary>The plan reported by the membership route.</summary>
    public string Plan { get; set; } = "build";
    /// <summary>When true every route answers as if unreachable (throws a transport error).</summary>
    public bool Offline { get; set; }

    /// <summary>Every request as "METHOD /path" (no query, no body), in order.</summary>
    public IReadOnlyList<string> Calls => _calls.ToArray();
    public int CallCount(string methodAndPath) => _calls.Count(c => c == methodAndPath);

    public void SetClock(Func<DateTimeOffset> now) => _now = now;

    public void AddAccount(string email, string? password = null, string? nickname = null, string referral = "")
    {
        lock (_gate) _accounts[email] = new Account(_nextUser++, email, password, nickname ?? "", referral);
    }

    /// <summary>Revokes every session of <paramref name="email"/> (as "sign out everywhere" or an admin would).</summary>
    public void RevokeSessions(string email)
    {
        lock (_gate)
            foreach (var session in _sessions.Values.Where(s => s.Email.Equals(email, StringComparison.OrdinalIgnoreCase))) session.Revoked = true;
    }

    /// <summary>Mints a token for an account directly (tests that start signed in).</summary>
    public string MintToken(string email = DemoEmail, TimeSpan? lifetime = null, DateTimeOffset? issuedAt = null)
    {
        lock (_gate) return Issue(email, Guid.NewGuid().ToString("N"), issuedAt ?? _now(), lifetime ?? TokenLifetime);
    }

    /// <summary>Deletes a project (as the web would), so the bootstrap's remembered id goes stale.</summary>
    public void DeleteProject(string id) { lock (_gate) _projects.Remove(id); }

    public IReadOnlyList<(string Id, string Name, string? DeviceTag, string OwnerEmail)> Projects
    {
        get { lock (_gate) return _projects.Values.Select(p => (p.Id, p.Name, p.DeviceTag, p.Owner)).ToList(); }
    }

    public async Task<AccountHttpResponse> SendAsync(AccountHttpRequest request, CancellationToken cancellationToken = default)
    {
        if (Latency > TimeSpan.Zero) await Task.Delay(Latency, cancellationToken).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();
        if (Offline) throw new AccountTransportException("The demo backend is offline.");
        var path = request.Url.AbsolutePath;
        var method = request.Method.ToString().ToUpperInvariant();
        _calls.Enqueue($"{method} {path}");
        foreach (var (prefix, queue) in Failures)
        {
            if (!path.StartsWith(prefix, StringComparison.Ordinal)) continue;
            lock (queue)
                if (queue.Count > 0) return Error(queue.Dequeue(), "injected failure");
        }
        var query = OAuthCallback.Query(request.Url);
        JsonElement body = default;
        if (request.Body is { Length: > 0 } bytes)
        {
            using var document = JsonDocument.Parse(bytes);
            body = document.RootElement.Clone();
        }
        request.Headers.TryGetValue("Authorization", out var authorization);
        var bearer = authorization?.StartsWith("Bearer ", StringComparison.Ordinal) == true ? authorization["Bearer ".Length..] : null;
        lock (_gate) return Route(request.Method, path, query, body, bearer);
    }

    private AccountHttpResponse Route(AccountHttpMethod method, string path, Dictionary<string, string> query, JsonElement body, string? bearer)
    {
        var segments = path.Trim('/').Split('/');
        switch (method, path)
        {
            case (AccountHttpMethod.Get, "/"):
                return Raw(200, "{\"status\":\"ok\"}");
            case (AccountHttpMethod.Post, "/api/user/verify-code"):
                return query.TryGetValue("email", out var e) && e.Contains('@') ? Ok((string?)null) : Business(400, "invalid email");
            case (AccountHttpMethod.Post, "/api/user/login"):
            {
                var email = Str(body, "email");
                if (Str(body, "verify_code") != DemoCode) return Business(400, "Invalid verification code");
                if (!_accounts.ContainsKey(email)) AddAccount(email);
                return Ok(Issue(email, Guid.NewGuid().ToString("N"), _now(), TokenLifetime));
            }
            case (AccountHttpMethod.Post, "/api/user/login/password"):
            {
                var email = Str(body, "email");
                if (!_accounts.TryGetValue(email, out var account) || account.Password is null || account.Password != Str(body, "password"))
                    return Business(400, "Incorrect email or password");
                return Ok(Issue(email, Guid.NewGuid().ToString("N"), _now(), TokenLifetime));
            }
            case (AccountHttpMethod.Get, _) when segments is ["api", "oauth", var provider, "start"]:
            {
                var redirect = query.GetValueOrDefault("redirectTo") ?? "";
                if (!Uri.TryCreate(redirect, UriKind.Absolute, out var target) || !OAuthCallback.IsLoginCallback(target))
                    redirect = "https://d1v.ai/login";
                var code = Jwt(new() { ["purpose"] = "oauth_exchange_" + provider, ["sub"] = DemoEmail, ["exp"] = Seconds(_now().AddMinutes(5)) });
                _exchangeCodes[code] = provider;
                var separator = redirect.Contains('?') ? "&" : "?";
                var location = $"{redirect}{separator}oauth={Uri.EscapeDataString(provider)}&code={Uri.EscapeDataString(code)}";
                return Raw(302, JsonSerializer.Serialize(location, DemoJson.Default.String));
            }
            // d1v.ai's confirm page of "Continue with D1V", approving at once.
            case (AccountHttpMethod.Get, "/login") when query.GetValueOrDefault("app_login") == "1":
            {
                var code = Guid.NewGuid().ToString("N");
                _exchangeCodes[code] = query.GetValueOrDefault("code_challenge") ?? "";
                var location = $"{OAuthCallback.Redirect}?provider=d1v&code={code}&state={Uri.EscapeDataString(query.GetValueOrDefault("state") ?? "")}";
                return Raw(302, JsonSerializer.Serialize(location, DemoJson.Default.String));
            }
            case (AccountHttpMethod.Post, "/api/auth/app/exchange"):
            {
                var challenge = Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(Str(body, "code_verifier"))))
                    .Replace('+', '-').Replace('/', '_').TrimEnd('=');
                if (!_exchangeCodes.Remove(Str(body, "code"), out var expected) || expected != challenge) return Business(400, "Invalid or expired sign-in code");
                return Ok(Issue(DemoEmail, Guid.NewGuid().ToString("N"), _now(), TokenLifetime));
            }
            case (AccountHttpMethod.Post, _) when segments is ["api", "oauth", var provider, "exchange"]:
            {
                var code = Str(body, "code");
                if (!_exchangeCodes.Remove(code, out var issuedFor) || issuedFor != provider) return Business(400, "invalid exchange code");
                return Ok(Issue(DemoEmail, Guid.NewGuid().ToString("N"), _now(), TokenLifetime));
            }
            case (AccountHttpMethod.Post, "/api/user/token/refresh"):
            {
                if (Authenticate(bearer) is not { } session) return Unauthorized();
                return Ok(Issue(session.Email, session.Id, _now(), TokenLifetime));
            }
        }

        if (Authenticate(bearer) is not { } current) return Unauthorized();
        var me = _accounts[current.Email];
        switch (method, path)
        {
            case (AccountHttpMethod.Get, "/api/user/info"):
                return Ok(w =>
                {
                    w.WriteStartObject();
                    w.WriteNumber("id", me.Id);
                    w.WriteString("slug", me.Email.Split('@')[0]);
                    w.WriteString("email", me.Email);
                    w.WriteString("picture", "");
                    w.WriteBoolean("is_onboarded", true);
                    w.WriteBoolean("is_admin", false);
                    w.WriteString("referral_code", me.Referral);
                    w.WriteString("nickname", me.Nickname);
                    w.WriteString("last_login_type", "email");
                    w.WriteEndObject();
                });
            case (AccountHttpMethod.Get, "/api/user/membership"):
                return Ok(w =>
                {
                    w.WriteStartObject();
                    w.WriteBoolean("is_member", Plan != "free");
                    w.WriteString("plan", Plan);
                    w.WriteString("source", Plan == "free" ? "free" : "subscription");
                    w.WriteBoolean("enforced", true);
                    w.WriteStartObject("limits");
                    w.WriteNumber("max_projects", 10);
                    w.WriteNumber("workspace_seconds_per_month", 40 * 3600);
                    w.WriteString("workspace_profile", "standard");
                    w.WriteNumber("workspace_storage_gib", 10);
                    w.WriteEndObject();
                    w.WriteStartObject("usage");
                    w.WriteNumber("projects", _projects.Values.Count(p => p.Owner == me.Email && p.DeviceTag is null));
                    w.WriteNumber("workspace_seconds", 12 * 3600 + 1800);
                    w.WriteString("period_start", "2026-12-01T00:00:00");
                    w.WriteString("period_end", "2027-01-01T00:00:00");
                    w.WriteEndObject();
                    w.WriteBoolean("can_create_project", true);
                    w.WriteBoolean("can_use_cloud_workspace", true);
                    w.WriteEndObject();
                });
            case (AccountHttpMethod.Post, "/api/user/invitation/accept"):
                _accounts[me.Email] = me with { Referral = Str(body, "invite_code") };
                return Ok((string?)null);
            case (AccountHttpMethod.Get, "/api/projects" or "/api/projects/"):
                return Ok(w =>
                {
                    w.WriteStartArray();
                    foreach (var p in _projects.Values.Where(p => p.Owner == me.Email)) WriteProject(w, p);
                    w.WriteEndArray();
                });
            case (AccountHttpMethod.Post, "/api/projects/create-with-integrations"):
            {
                var tag = body.TryGetProperty("device_tag", out var t) ? t.GetString() : null;
                if (tag is not null && _projects.Values.FirstOrDefault(p => p.Owner == me.Email && p.DeviceTag == tag) is { } existing)
                    return Ok(w => { w.WriteStartObject(); w.WritePropertyName("project"); WriteProject(w, existing); w.WriteStartArray("environment_variables"); w.WriteEndArray(); w.WriteEndObject(); });
                var project = new Project($"prj_demo_{_nextProject++}", Str(body, "project_name"), me.Email, tag,
                    PaiKeyPrefix + Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant());
                _projects[project.Id] = project;
                return Ok(w =>
                {
                    w.WriteStartObject();
                    w.WritePropertyName("project");
                    WriteProject(w, project);
                    w.WriteStartArray("environment_variables");
                    w.WriteStartObject(); w.WriteString("key", "D1V_PROJECT_ID"); w.WriteString("value", project.Id); w.WriteEndObject();
                    w.WriteStartObject(); w.WriteString("key", "D1V_PAI_API_KEY"); w.WriteString("value", project.Key); w.WriteEndObject();
                    w.WriteStartObject(); w.WriteString("key", "D1V_PAI_BASE_URL"); w.WriteString("value", "https://pai.example.invalid/v1"); w.WriteEndObject();
                    w.WriteEndArray();
                    w.WriteEndObject();
                });
            }
            case (AccountHttpMethod.Get, _) when segments is ["api", "projects", var id, "env-vars", "export"]:
                if (!_projects.TryGetValue(id, out var exported) || exported.Owner != me.Email) return Error(404, "Project not found");
                return Ok(w =>
                {
                    w.WriteStartObject();
                    w.WriteString("content", $"# Generated by D1V - Environment Variables\n\nD1V_PROJECT_ID={exported.Id}\n\nD1V_PAI_API_KEY={exported.Key}\n");
                    w.WriteString("filename", ".env");
                    w.WriteEndObject();
                });
            case (AccountHttpMethod.Get, _) when segments is ["api", "projects", var id]:
                if (!_projects.TryGetValue(id, out var found) || found.Owner != me.Email) return Error(404, "Project not found");
                return Ok(w => WriteProject(w, found));
        }
        return Error(404, "Not Found");
    }

    // MARK: Sessions

    private string Issue(string email, string sessionId, DateTimeOffset issuedAt, TimeSpan lifetime)
    {
        _sessions.TryAdd(sessionId, new Session(sessionId, email));
        return Jwt(new() { ["sub"] = email, ["type"] = "email", ["sid"] = sessionId, ["iat"] = Seconds(issuedAt), ["exp"] = Seconds(issuedAt + lifetime) });
    }

    private Session? Authenticate(string? token)
    {
        if (token is null || LoginTokenClaims.Decode(token) is not { ExpiresAt: { } exp } || exp <= _now()) return null;
        var sid = Claim(token, "sid");
        return sid is not null && _sessions.TryGetValue(sid, out var session) && !session.Revoked ? session : null;
    }

    private static string? Claim(string token, string name)
    {
        var part = token.Split('.')[1].Replace('-', '+').Replace('_', '/');
        part += new string('=', (4 - part.Length % 4) % 4);
        using var document = JsonDocument.Parse(Convert.FromBase64String(part));
        return document.RootElement.TryGetProperty(name, out var v) ? v.ToString() : null;
    }

    private static string Jwt(Dictionary<string, object> claims)
    {
        static string B64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            foreach (var (key, value) in claims)
            {
                if (value is long l) w.WriteNumber(key, l);
                else w.WriteString(key, value.ToString());
            }
            w.WriteEndObject();
        }
        return B64("{\"alg\":\"HS256\",\"typ\":\"JWT\"}"u8.ToArray()) + "." + B64(stream.ToArray()) + "." + B64(RandomNumberGenerator.GetBytes(32));
    }

    private static long Seconds(DateTimeOffset time) => time.ToUnixTimeSeconds();

    // MARK: Responses

    private static void WriteProject(Utf8JsonWriter w, Project p)
    {
        w.WriteStartObject();
        w.WriteString("id", p.Id);
        w.WriteString("project_name", p.Name);
        w.WriteString("project_kind", "dev_environment");
        if (p.DeviceTag is null) w.WriteNull("device_tag"); else w.WriteString("device_tag", p.DeviceTag);
        w.WriteEndObject();
    }

    private static AccountHttpResponse Ok(string? data) => Ok(w =>
    {
        if (data is null) w.WriteNullValue(); else w.WriteStringValue(data);
    });

    private static AccountHttpResponse Ok(Action<Utf8JsonWriter> data)
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteNumber("code", 0);
            w.WriteString("msg", "success");
            w.WritePropertyName("data");
            data(w);
            w.WriteEndObject();
        }
        return new AccountHttpResponse(200, stream.ToArray());
    }

    private static AccountHttpResponse Business(int code, string message) =>
        Raw(200, $"{{\"code\":{code.ToString(CultureInfo.InvariantCulture)},\"msg\":{JsonSerializer.Serialize(message, DemoJson.Default.String)},\"data\":null}}");

    private static AccountHttpResponse Unauthorized() => Raw(401, "{\"detail\":\"Could not validate credentials\"}");

    private static AccountHttpResponse Error(int status, string detail) =>
        status == 401 ? Unauthorized() : Raw(status, $"{{\"detail\":{JsonSerializer.Serialize(detail, DemoJson.Default.String)}}}");

    private static AccountHttpResponse Raw(int status, string json) => new(status, Encoding.UTF8.GetBytes(json));

    private static string Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    private sealed record Account(long Id, string Email, string? Password, string Nickname, string Referral);

    private sealed class Session(string id, string email)
    {
        public string Id { get; } = id;
        public string Email { get; } = email;
        public bool Revoked { get; set; }
    }

    private sealed record Project(string Id, string Name, string Owner, string? DeviceTag, string Key)
    {
        public override string ToString() => $"Project({Id})";
    }
}

[System.Text.Json.Serialization.JsonSerializable(typeof(string))]
internal sealed partial class DemoJson : System.Text.Json.Serialization.JsonSerializerContext;
