using System.Collections;
using D1V.Platform.Terminal.Vt;

namespace D1V.Platform.Terminal;

/// <summary>Which shell a session terminal runs.</summary>
public interface IShellLocator
{
    /// <summary>The shell and its arguments. <paramref name="preferred"/> is the user's setting (path or empty).</summary>
    (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred);
}

/// <summary>PowerShell 7 if installed, else Windows PowerShell; a user-chosen shell wins.</summary>
public sealed class DefaultShellLocator : IShellLocator
{
    private readonly Func<string, bool> _fileExists;
    private readonly Func<string, string?> _environment;

    public DefaultShellLocator(Func<string, bool>? fileExists = null, Func<string, string?>? environment = null)
    {
        _fileExists = fileExists ?? File.Exists;
        _environment = environment ?? Environment.GetEnvironmentVariable;
    }

    public (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred)
    {
        if (!string.IsNullOrWhiteSpace(preferred) && _fileExists(preferred)) return (preferred, Args(preferred));
        foreach (var candidate in Candidates())
            if (_fileExists(candidate)) return (candidate, Args(candidate));
        var system = _environment("SystemRoot") ?? @"C:\Windows";
        return (Path.Combine(system, "System32", "cmd.exe"), []);
    }

    private IEnumerable<string> Candidates()
    {
        var programFiles = _environment("ProgramFiles") ?? @"C:\Program Files";
        yield return Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe");
        yield return Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe");
        var local = _environment("LOCALAPPDATA");
        if (local is not null) yield return Path.Combine(local, "Microsoft", "WindowsApps", "pwsh.exe");
        foreach (var dir in (_environment("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
            yield return Path.Combine(dir.Trim(), "pwsh.exe");
        var system = _environment("SystemRoot") ?? @"C:\Windows";
        yield return Path.Combine(system, "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
    }

    private static IReadOnlyList<string> Args(string executable)
    {
        var name = Path.GetFileNameWithoutExtension(executable).ToLowerInvariant();
        return name is "pwsh" or "powershell" ? ["-NoLogo"] : [];
    }
}

/// <summary>
/// One shell in a session's folder: the VT screen plus the ConPTY process behind it. Lives in
/// <see cref="TerminalPool"/> so closing the Terminal tab (or switching sessions) leaves it running,
/// as on the Mac.
/// </summary>
public sealed class TerminalSession : IDisposable
{
    private readonly IPtyFactory _factory;
    private readonly IShellLocator _shells;
    private readonly Func<string?> _preferredShell;
    private VtParser _parser;
    private IPtyProcess? _process;

    public TerminalSession(string sessionId, string workingDirectory, IPtyFactory factory, IShellLocator shells,
        Func<string?>? preferredShell = null, int columns = 100, int rows = 30)
    {
        SessionId = sessionId;
        WorkingDirectory = workingDirectory;
        _factory = factory;
        _shells = shells;
        _preferredShell = preferredShell ?? (() => null);
        Screen = new TerminalScreen(columns, rows);
        _parser = new VtParser(Screen);
        Screen.Reply += reply => _process?.Write(reply);
    }

    public string SessionId { get; }
    public string WorkingDirectory { get; }
    public TerminalScreen Screen { get; }
    public bool IsRunning => _process is { HasExited: false };
    /// <summary>The program the session started (its shell), once started.</summary>
    public string? ShellExecutable { get; private set; }
    /// <summary>The shell's process id while it runs (null when not running); its children are the programs it runs.</summary>
    public int? ProcessId => _process is { HasExited: false } process ? process.ProcessId : null;
    public int? ExitCode { get; private set; }

    /// <summary>The screen changed (raised on the output thread; marshal to the UI thread).</summary>
    public event Action? Updated;
    public event Action<int>? Exited;

    public void Start()
    {
        if (IsRunning) return;
        ExitCode = null;
        var (shell, args) = _shells.Locate(_preferredShell());
        var process = _factory.Start(new PtyStartInfo(shell, args, WorkingDirectory, ShellEnvironment(), Screen.Columns, Screen.Rows));
        // Exited first: the first Output subscriber lets the reader start, and its end leads to Exited.
        process.Exited += OnExited;
        process.Output += OnOutput;
        _process = process;
        ShellExecutable = shell;
    }

    private void OnOutput(ReadOnlyMemory<byte> data)
    {
        lock (Screen.SyncRoot) _parser.Feed(data.Span);
        Updated?.Invoke();
    }

    private void OnExited(int code)
    {
        ExitCode = code;
        Exited?.Invoke(code);
        Updated?.Invoke();
    }

    /// <summary>Lets go of a process: its late output and exit no longer reach this session.</summary>
    private void Release(IPtyProcess? process)
    {
        if (process is null) return;
        process.Output -= OnOutput;
        process.Exited -= OnExited;
        process.Dispose();
    }

    /// <summary>Starts a new shell after the previous one exited, on a fresh screen.</summary>
    public void Restart()
    {
        Release(_process);
        _process = null;
        lock (Screen.SyncRoot)
        {
            _parser = new VtParser(Screen);
            _parser.Feed("\u001bc");
        }
        Start();
    }

    public void Send(string text)
    {
        if (text.Length > 0) _process?.Write(text);
    }

    public void Resize(int columns, int rows)
    {
        lock (Screen.SyncRoot)
        {
            if (columns == Screen.Columns && rows == Screen.Rows) return;
            Screen.Resize(columns, rows);
        }
        _process?.Resize(columns, rows);
        Updated?.Invoke();
    }

    /// <summary>What a terminal sets on top of the app's environment (the Mac's LocalTerminal.environment()).</summary>
    public static Dictionary<string, string> ShellEnvironment(IDictionary? current = null)
    {
        var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (DictionaryEntry entry in current ?? Environment.GetEnvironmentVariables())
            env[(string)entry.Key] = (string?)entry.Value ?? "";
        env["TERM_PROGRAM"] = "D1V";
        env["COLORTERM"] = "truecolor";
        // Not meant for the user's shell.
        env.Remove("D1V_LOCAL_HOME");
        env.Remove("D1V_DAEMON_ENDPOINT");
        return env;
    }

    public void Dispose()
    {
        Release(_process);
        _process = null;
    }
}

/// <summary>The open terminals, one per session (LocalTerminalPool on the Mac).</summary>
public sealed class TerminalPool : IDisposable
{
    private readonly Dictionary<string, TerminalSession> _terminals = new();
    private readonly Func<string, string, TerminalSession> _create;

    public TerminalPool(Func<string, string, TerminalSession> create) => _create = create;

    /// <summary>The session's terminal, started on first use; a new one when the folder changed.</summary>
    public TerminalSession Get(string sessionId, string workingDirectory)
    {
        lock (_terminals)
        {
            if (_terminals.TryGetValue(sessionId, out var existing))
            {
                if (string.Equals(existing.WorkingDirectory, workingDirectory, StringComparison.OrdinalIgnoreCase)) return existing;
                existing.Dispose();
            }
            var terminal = _create(sessionId, workingDirectory);
            _terminals[sessionId] = terminal;
            terminal.Start();
            return terminal;
        }
    }

    public bool Contains(string sessionId)
    {
        lock (_terminals) return _terminals.ContainsKey(sessionId);
    }

    /// <summary>Closes the shells of sessions that no longer exist.</summary>
    public void KeepOnly(IReadOnlySet<string> sessionIds)
    {
        lock (_terminals)
        {
            foreach (var id in _terminals.Keys.Where(id => !sessionIds.Contains(id)).ToList())
            {
                _terminals[id].Dispose();
                _terminals.Remove(id);
            }
        }
    }

    public void Dispose()
    {
        lock (_terminals)
        {
            foreach (var terminal in _terminals.Values) terminal.Dispose();
            _terminals.Clear();
        }
    }
}
