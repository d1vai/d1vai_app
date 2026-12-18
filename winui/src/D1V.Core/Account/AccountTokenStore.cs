namespace D1V.Core.Account;

/// <summary>
/// Where the bearer token lives between launches (KeychainStore.swift: the app keeps only this one
/// secret). The Windows implementation encrypts it for the current Windows user
/// (D1V.Platform.Auth). Implementations are thread-safe and never log the value.
/// </summary>
public interface IAccountTokenStore
{
    /// <summary>The stored token, or null (none, or unreadable — e.g. copied from another user).</summary>
    string? Read();

    void Write(string token);

    /// <summary>Removes the token; no error when there is none.</summary>
    void Delete();
}

/// <summary>A token store in memory: demo mode, screenshots and tests.</summary>
public sealed class MemoryAccountTokenStore(string? token = null) : IAccountTokenStore
{
    private readonly object _gate = new();
    private string? _token = token;

    /// <summary>How many times the token was written (tests).</summary>
    public int Writes { get; private set; }

    public string? Read() { lock (_gate) return _token; }

    public void Write(string token) { lock (_gate) { _token = token; Writes++; } }

    public void Delete() { lock (_gate) _token = null; }

    public override string ToString() => $"MemoryAccountTokenStore({(Read() is null ? "empty" : "set")})";
}
