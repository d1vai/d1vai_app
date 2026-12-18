using System.Collections.Concurrent;
using D1V.Core.Account;
using D1V.Core.Store;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>
/// Collects every line the account code traces, in every account test. The log scan test checks
/// them all for token-shaped text, and each test also checks its own lines.
/// </summary>
internal sealed class CapturingAccountLog : IAccountLog
{
    /// <summary>Every line written by any account test in this run.</summary>
    public static readonly ConcurrentQueue<string> All = new();

    private readonly ConcurrentQueue<string> _lines = new();

    public IReadOnlyList<string> Lines => _lines.ToArray();

    public void Write(string message)
    {
        _lines.Enqueue(message);
        All.Enqueue(message);
    }

    /// <summary>Fails when a line looks like a token or key, or contains one of <paramref name="secrets"/> verbatim.</summary>
    public void AssertClean(params string?[] secrets)
    {
        foreach (var line in Lines)
        {
            Assert.False(AccountRedactor.LooksSecret(line), $"token-shaped text in the log: {line}");
            foreach (var secret in secrets)
                if (!string.IsNullOrEmpty(secret)) Assert.DoesNotContain(secret, line, StringComparison.Ordinal);
        }
    }
}

/// <summary>An account over the in-process fake backend (built from the real route shapes); nothing leaves the process.</summary>
internal sealed class AccountFixture
{
    public DemoAccountBackend Backend { get; }
    public AccountApiClient Api { get; }
    public MemoryAccountTokenStore Tokens { get; }
    public InMemorySettingsStore Cache { get; } = new();
    public CapturingAccountLog Log { get; } = new();
    public AccountStore Account { get; }

    public AccountFixture(IUiDispatcher ui, string? storedToken = null, DemoAccountBackend? backend = null, TimeProvider? time = null)
    {
        Backend = backend ?? new DemoAccountBackend();
        Api = new AccountApiClient(Backend, new Uri("http://127.0.0.1:9/"), () => "en", Log, time);
        Tokens = new MemoryAccountTokenStore(storedToken);
        Account = new AccountStore(Api, Tokens, Cache, ui, Log, time);
    }

    /// <summary>Signs in with the demo email code, as the email sheet does.</summary>
    public async Task SignInAsync()
    {
        await Account.RestoreAsync();
        await Account.SendVerificationCodeAsync(DemoAccountBackend.DemoEmail);
        await Account.SignInWithCodeAsync(DemoAccountBackend.DemoEmail, DemoAccountBackend.DemoCode);
    }
}

/// <summary>A clock the tests move by hand.</summary>
internal sealed class ManualTime(DateTimeOffset start) : TimeProvider
{
    private DateTimeOffset _now = start;
    public override DateTimeOffset GetUtcNow() => _now;
    public void Advance(TimeSpan by) => _now += by;
}
