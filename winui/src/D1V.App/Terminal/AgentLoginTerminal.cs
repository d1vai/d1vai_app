using System.Text;
using D1V.Core.Agents;
using D1V.Platform.Terminal;

namespace D1V.App.Terminal;

/// <summary>The pseudo console of one agent sign-in, running a fixed PowerShell script (AgentLogins).</summary>
internal sealed class AgentLoginTerminal : IAgentTerminal
{
    public AgentLoginTerminal(string script, IPtyFactory factory)
    {
        Session = new TerminalSession("agent-login", Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            factory, new ScriptShell(script));
        Session.Exited += code => Exited?.Invoke(code);
    }

    public TerminalSession Session { get; }
    public bool HasExited => Session.ExitCode is not null;
    public int? ExitCode => Session.ExitCode;

    public string Text
    {
        get
        {
            var screen = Session.Screen;
            var text = new StringBuilder();
            lock (screen.SyncRoot)
                for (var i = 0; i < screen.TotalLines; i++) text.AppendLine(screen.GetLine(i).ToText());
            return text.ToString();
        }
    }

    public event Action<int>? Exited;

    public void Send(string text) => Session.Send(text);
    public void Dispose() => Session.Dispose();

    // Encoded, so no quoting of the command line can change the script. No execution policy is
    // changed: the script runs as a command, not as a file.
    private sealed class ScriptShell(string script) : IShellLocator
    {
        public (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred) =>
            (Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
                ["-NoLogo", "-NoProfile", "-EncodedCommand", Convert.ToBase64String(Encoding.Unicode.GetBytes(script))]);
    }
}
