using System.Text.Json;

namespace D1V.Core.Account;

/// <summary>What went wrong with an account request (APIError.swift). The view layer turns it into text.</summary>
public enum AccountErrorKind
{
    /// <summary>HTTP 401 or envelope code 401: the session is invalid (or, on a sign-in call, the credentials).</summary>
    Unauthorized,
    /// <summary>Business code 40301: the plan's project limit is reached.</summary>
    ProjectLimitReached,
    /// <summary>Business code 40302: this month's cloud workspace hours are used up.</summary>
    WorkspaceHoursExhausted,
    /// <summary>Any other non-zero envelope code (often with HTTP 200).</summary>
    Business,
    /// <summary>A non-2xx response without a business code.</summary>
    Http,
    /// <summary>No response (offline, timeout, TLS…).</summary>
    Transport,
    /// <summary>The response did not have the expected shape.</summary>
    Decoding,
    InvalidUrl,
    Cancelled,
    /// <summary>The OAuth callback reported an error, or had no code.</summary>
    OAuth,
}

/// <summary>
/// Every failure of <see cref="AccountApiClient"/>. <see cref="Exception.Message"/> is the
/// server's message (already in the user's language, the request says which) or empty; it never
/// contains a token, a code or a password.
/// </summary>
public sealed class AccountApiException : Exception
{
    public const int ProjectLimitCode = 40301;
    public const int WorkspaceHoursCode = 40302;

    public AccountApiException(AccountErrorKind kind, string? message = null, int? code = null, int? status = null, Exception? inner = null)
        : base(message ?? "", inner)
    {
        Kind = kind;
        Code = code;
        Status = status;
    }

    public AccountErrorKind Kind { get; }
    /// <summary>The business code, when the server sent one.</summary>
    public int? Code { get; }
    /// <summary>The HTTP status, when there was a response.</summary>
    public int? Status { get; }

    /// <summary>The server's message, or null when it sent none.</summary>
    public string? ServerMessage => string.IsNullOrWhiteSpace(Message) ? null : Message;

    public bool IsUnauthorized => Kind == AccountErrorKind.Unauthorized;
    public bool IsCancelled => Kind == AccountErrorKind.Cancelled;

    /// <summary>The numeric business code (401 for Unauthorized, as the Mac reports it).</summary>
    public int? BusinessCode => Kind switch
    {
        AccountErrorKind.Unauthorized => 401,
        AccountErrorKind.ProjectLimitReached => ProjectLimitCode,
        AccountErrorKind.WorkspaceHoursExhausted => WorkspaceHoursCode,
        AccountErrorKind.Business => Code,
        _ => null,
    };

    public static AccountApiException FromBusiness(int code, string message) => code switch
    {
        401 => new(AccountErrorKind.Unauthorized, message, 401),
        ProjectLimitCode => new(AccountErrorKind.ProjectLimitReached, message, code),
        WorkspaceHoursCode => new(AccountErrorKind.WorkspaceHoursExhausted, message, code),
        _ => new(AccountErrorKind.Business, message, code),
    };

    public static AccountApiException FromStatus(int status, string message) =>
        status == 401 ? new(AccountErrorKind.Unauthorized, message, status: 401) : new(AccountErrorKind.Http, message, status: status);

    /// <summary>Any exception as an account error (cancellation and transport failures mapped).</summary>
    public static AccountApiException From(Exception e) => e switch
    {
        AccountApiException api => api,
        OperationCanceledException => new(AccountErrorKind.Cancelled, inner: e),
        AccountTransportException t => new(AccountErrorKind.Transport, t.Message, inner: t),
        HttpRequestException h => new(AccountErrorKind.Transport, h.Message, inner: h),
        _ => new(AccountErrorKind.Transport, AccountRedactor.Redact(e.Message), inner: e),
    };

    public override string ToString() => $"AccountApiException({Kind}, code: {Code?.ToString() ?? "-"}, status: {Status?.ToString() ?? "-"}): {AccountRedactor.Redact(Message)}";
}

/// <summary>
/// The backend's response envelopes (Envelope.swift): <c>{code, msg, data}</c> (success only when
/// <c>code == 0</c>, business errors often with HTTP 200), raw JSON without an envelope, and
/// FastAPI error bodies (<c>{"detail": "..."}</c> or <c>{"detail": {"code", "msg"}}</c>).
/// </summary>
public static class AccountEnvelope
{
    /// <summary>
    /// The payload of a response as a JSON element (cloned, so it outlives the document), or null
    /// for an empty or <c>null</c> payload. Throws <see cref="AccountApiException"/> for errors.
    /// </summary>
    public static JsonElement? Payload(byte[] body, int status)
    {
        var ok = status is >= 200 and < 300;
        JsonDocument? document = null;
        try
        {
            if (body.Length > 0)
            {
                try { document = JsonDocument.Parse(body); }
                catch (JsonException) { document = null; }
            }
            var root = document?.RootElement;

            if (root is { ValueKind: JsonValueKind.Object } r && r.TryGetProperty("code", out var codeElement) && r.TryGetProperty("msg", out var msgElement))
            {
                var code = ReadInt(codeElement) ?? -1;
                var msg = msgElement.ValueKind == JsonValueKind.String ? msgElement.GetString() ?? "" : "";
                if (code != 0) throw AccountApiException.FromBusiness(code, msg);
                if (!ok) throw AccountApiException.FromStatus(status, msg);
                if (r.TryGetProperty("data", out var data) && data.ValueKind != JsonValueKind.Null) return data.Clone();
                return null;
            }

            if (!ok)
            {
                if (root is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty("detail", out var detail))
                {
                    if (detail.ValueKind == JsonValueKind.String) throw AccountApiException.FromStatus(status, detail.GetString() ?? "");
                    if (detail.ValueKind == JsonValueKind.Object)
                    {
                        var code = detail.TryGetProperty("code", out var c) ? ReadInt(c) : null;
                        var message = Text(detail, "msg") ?? Text(detail, "message");
                        if (code is { } nonZero && nonZero != 0) throw AccountApiException.FromBusiness(nonZero, message ?? "");
                        if (message is not null) throw AccountApiException.FromStatus(status, message);
                    }
                }
                var fallback = root is { ValueKind: JsonValueKind.Object } f ? Text(f, "message") ?? Text(f, "msg") ?? "" : "";
                throw AccountApiException.FromStatus(status, fallback);
            }

            if (root is null || root.Value.ValueKind == JsonValueKind.Null)
            {
                if (body.Length == 0) return null;
                if (document is null) throw new AccountApiException(AccountErrorKind.Decoding, "The response is not JSON.");
                return null;
            }
            return root.Value.Clone();
        }
        finally
        {
            document?.Dispose();
        }
    }

    /// <summary>The payload read by <paramref name="read"/>; a missing payload is a decoding error.</summary>
    public static T Decode<T>(byte[] body, int status, Func<JsonElement, T> read)
    {
        var payload = Payload(body, status) ?? throw new AccountApiException(AccountErrorKind.Decoding, "Response has no data");
        try { return read(payload); }
        catch (AccountApiException) { throw; }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException or KeyNotFoundException or Json.WireFormatException)
        {
            throw new AccountApiException(AccountErrorKind.Decoding, e.GetType().Name, inner: e);
        }
    }

    private static string? Text(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static int? ReadInt(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Number when e.TryGetInt32(out var i) => i,
        JsonValueKind.String when int.TryParse(e.GetString(), out var s) => s,
        _ => null,
    };
}
