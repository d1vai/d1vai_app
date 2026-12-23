using System.Runtime.CompilerServices;
using D1V.Core.Protocol;
using D1V.Core.Store;

namespace D1V.Core.Agents;

/// <summary>The terminal of one sign-in. The app supplies it (a pseudo console on Windows).</summary>
public interface IAgentTerminal : IDisposable
{
    bool HasExited { get; }
    int? ExitCode { get; }
    /// <summary>What the terminal shows, scrollback included.</summary>
    string Text { get; }
    void Send(string text);
    /// <summary>Raised once when the program ends, on any thread.</summary>
    event Action<int>? Exited;
}

/// <summary>
/// The agents' usage and the sign-in in progress, shared by the sidebar, the settings page and the
/// model pickers (AgentUsageCenter in AgentUsage.swift). The sign-in lives here, not in a view, so
/// leaving the page or the app does not end it. Used on the UI thread.
/// </summary>
public sealed class AgentUsageCenter
{
    private static readonly ConditionalWeakTable<LocalAgentStore, AgentUsageCenter> Centers = new();

    public static AgentUsageCenter For(LocalAgentStore store) => Centers.GetValue(store, s =>
    {
        var center = new AgentUsageCenter(() => s.Connection.IsConnected,
            async () => (await s.UsageAsync()).Providers.ToArray(),
            (id, account) => s.SwitchAgentAccountAsync(id, account));
        // A sign-in changes which models there are.
        center.SignInEnded += () => _ = s.LoadCatalogAsync(null, force: true);
        return center;
    });

    private readonly Func<bool> _connected;
    private readonly Func<Task<LocalAgentUsage.Provider[]>> _read;
    private readonly Func<string, string, Task> _switch;
    private bool _refreshAgain;
    /// <summary>Whether usage showing up means the sign-in worked: not when it was there before.</summary>
    private bool _endsWithUsage;
    private Task _loadingTask = Task.CompletedTask;
    private DateTimeOffset _readAt;

    public AgentUsageCenter(Func<bool> connected, Func<Task<LocalAgentUsage.Provider[]>> read, Func<string, string, Task> switchAccount)
    {
        _connected = connected;
        _read = read;
        _switch = switchAccount;
    }

    public IReadOnlyList<LocalAgentUsage.Provider> Providers { get; private set; } = [];
    public bool IsLoading { get; private set; }
    public bool Failed { get; private set; }
    public AgentLogin? Login { get; private set; }
    public IAgentTerminal? Terminal { get; private set; }
    /// <summary>The sign-in could not start its command, so it runs again with a new installation. Once.</summary>
    public bool Repairing { get; private set; }

    /// <summary>Starts a terminal running a PowerShell script.</summary>
    public Func<string, IAgentTerminal>? StartTerminal { get; set; }
    /// <summary>Opens the Model Providers page, where the sign-in terminal shows.</summary>
    public Action? ShowSettings { get; set; }

    public event Action? Changed;
    public event Action? SignInEnded;

    /// <summary>Reads again unless that happened in the last <paramref name="age"/> (the providers limit how often).</summary>
    public Task RefreshIfOlderAsync(TimeSpan age) => DateTimeOffset.UtcNow - _readAt < age ? Task.CompletedTask : RefreshAsync();

    /// <summary>Reads usage again, after switching an agent's account when one is given. Keeps the last numbers when it fails.</summary>
    public Task RefreshAsync(string? switching = null, string? account = null)
    {
        if (!_connected()) return Task.CompletedTask;
        if (IsLoading)
        {
            if (switching is null) _refreshAgain = true;
            return _loadingTask;
        }
        return _loadingTask = LoadAsync(switching, account);
    }

    private async Task LoadAsync(string? switching, string? account)
    {
        IsLoading = true;
        Changed?.Invoke();
        try
        {
            do
            {
                _refreshAgain = false;
                try
                {
                    if (switching is not null && account is not null) await _switch(switching, account);
                    switching = null;
                    Providers = await _read();
                    _readAt = DateTimeOffset.UtcNow;
                    Failed = false;
                }
                catch (Exception) { Failed = true; }
            } while (_refreshAgain && _connected());
        }
        finally { IsLoading = false; }
        FinishIfSignedIn();
        Changed?.Invoke();
    }

    /// <summary>Signed in: the usage takes the place of the sign-in.</summary>
    private void FinishIfSignedIn()
    {
        if (Login is not { } login || Providers.FirstOrDefault(p => p.Id == login.Id()) is not { } agent) return;
        var finished = Terminal is { HasExited: true, ExitCode: 0 } && agent.IsSignedIn;
        if (finished || (_endsWithUsage && agent.Windows.Length > 0)) EndSignIn();
    }

    /// <summary>
    /// Starts a sign-in, or keeps the one already running for that agent. With
    /// <paramref name="installing"/>, the agent's installer runs first when its command is missing.
    /// </summary>
    public void SignIn(AgentLogin login, bool installing = false)
    {
        if (Login == login && Terminal is { HasExited: false }) return;
        Login = login;
        Repairing = false;
        _endsWithUsage = !Providers.Any(p => p.Id == login.Id() && p.Windows.Length > 0);
        Run(login.Script(installing, CommandDir(login)), login);
    }

    /// <summary>Signs in from somewhere else than the settings page, which then opens.</summary>
    public void SignInFromElsewhere(AgentLogin login, bool installing)
    {
        SignIn(login, installing);
        ShowSettings?.Invoke();
    }

    private string? CommandDir(AgentLogin login) => Providers.FirstOrDefault(p => p.Id == login.Id())?.CommandDir;

    private void Run(string script, AgentLogin login)
    {
        Terminal?.Dispose();
        Terminal = null;
        if (StartTerminal is null) return;
        var ui = SynchronizationContext.Current;
        IAgentTerminal terminal;
        try { terminal = StartTerminal(script); }
        catch (Exception)
        {
            Login = null;
            Failed = true;
            Changed?.Invoke();
            return;
        }
        Terminal = terminal;
        terminal.Exited += code =>
        {
            if (ui is null) OnExited(terminal, login, code);
            else ui.Post(_ => OnExited(terminal, login, code), null);
        };
        Changed?.Invoke();
    }

    private void OnExited(IAgentTerminal terminal, AgentLogin login, int code)
    {
        if (!ReferenceEquals(Terminal, terminal)) return;
        if (code != 0 && !Repairing && login.Repairs() && AgentLogins.CouldNotStart(terminal.Text))
        {
            Repairing = true;
            Run(login.Script(reinstalling: true), login);
            return;
        }
        Changed?.Invoke();
        _ = RefreshAsync();
    }

    public void EndSignIn()
    {
        if (Login is null && Terminal is null) return;
        Repairing = false;
        var terminal = Terminal;
        Terminal = null;
        Login = null;
        terminal?.Dispose();
        Changed?.Invoke();
        SignInEnded?.Invoke();
    }
}
