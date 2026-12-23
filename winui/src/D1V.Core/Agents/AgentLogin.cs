namespace D1V.Core.Agents;

public enum AgentLogin { Codex, Claude, Copilot, OpenCode, CodeBuddy, Antigravity, Dsh, Mcode, ZCode }

/// <summary>
/// Installing and signing in to the local agents, as PowerShell (ProviderLogin in
/// WorkbenchLocalTerminal.swift). The commands are fixed app values. Provider responses never
/// supply shell input: the folder where the daemon found a command is only ever quoted into PATH.
/// </summary>
public static class AgentLogins
{
    /// <summary>What Copilot and CodeBuddy take to sign in at their own prompt.</summary>
    public const string SlashCommand = "/login";

    public static string Id(this AgentLogin login) => login.ToString().ToLowerInvariant();

    public static AgentLogin? Parse(string? id)
    {
        foreach (var login in Enum.GetValues<AgentLogin>())
            if (login.Id() == id) return login;
        return null;
    }

    private static string Executable(AgentLogin login) => login == AgentLogin.Antigravity ? "agy" : login.Id();

    /// <summary>The vendor's own way to install it, for the current user. ZCode only comes as an app.</summary>
    public static string Installer(this AgentLogin login) => login switch
    {
        AgentLogin.Codex => "irm https://chatgpt.com/codex/install.ps1 | iex",
        AgentLogin.Claude => "irm https://claude.ai/install.ps1 | iex",
        AgentLogin.Copilot => "winget install --id GitHub.Copilot -e",
        AgentLogin.OpenCode => "npm install -g opencode-ai",
        AgentLogin.CodeBuddy => "irm https://www.codebuddy.cn/cli/install.ps1 | iex",
        AgentLogin.Antigravity => "irm https://antigravity.google/cli/install.ps1 | iex",
        AgentLogin.Dsh => "npm install -g @deepseek-ai/dsh",
        AgentLogin.Mcode => "irm https://filecdn.minimax.chat/public/install.ps1 | iex",
        _ => "https://zcode.z.ai",
    };

    /// <summary>Whether D1V may install it again on its own when it cannot start.</summary>
    public static bool Repairs(this AgentLogin login) =>
        login is AgentLogin.Codex or AgentLogin.Claude or AgentLogin.Copilot or AgentLogin.OpenCode;

    public static bool UsesSlashLogin(this AgentLogin login) => login is AgentLogin.CodeBuddy or AgentLogin.Copilot;

    /// <summary>Whether what a failed sign-in printed says the command itself could not start.</summary>
    public static bool CouldNotStart(string output) => new[]
    {
        "ENOENT", "MODULE_NOT_FOUND", "Cannot find module", "command not found", "Missing optional dependency",
        "is not recognized as", "not a valid Win32 application", "not compatible with the version of Windows",
        "cannot find the path specified",
    }.Any(sign => output.Contains(sign, StringComparison.OrdinalIgnoreCase));

    /// <summary>PowerShell single-quoted literal; typographic quotes end such a string too, so they are doubled as well.</summary>
    public static string Quote(string value)
    {
        var text = new System.Text.StringBuilder("'");
        foreach (var c in value)
        {
            text.Append(c);
            if (c is '\'' or '‘' or '’' or '‚' or '‛') text.Append(c);
        }
        return text.Append('\'').ToString();
    }

    // The registry's PATH picks up what was installed after D1V started; the folders are where the installers put commands.
    private const string Paths = """
        function Update-D1VPath {
            $dirs = @("$HOME\.local\bin", "$HOME\.opencode\bin", "$HOME\.gemini\bin", "$HOME\.minimax-code", "$HOME\.minimax-code\bin",
                "$env:APPDATA\npm", "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:LOCALAPPDATA\agy\bin", "$env:LOCALAPPDATA\Programs\OpenAI\Codex\bin")
            $env:Path = (@($env:Path, [Environment]::GetEnvironmentVariable('Path', 'User'), [Environment]::GetEnvironmentVariable('Path', 'Machine')) + $dirs) -join ';'
        }
        function Find-D1VCommand($name) { Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 }
        Update-D1VPath
        """;

    /// <summary>
    /// The script of one sign-in. An agent that is missing, or that is there and cannot start, is
    /// installed first. With <paramref name="reinstalling"/> that happens without looking: the
    /// sign-in just failed to start. The folder the daemon found the command in goes first.
    /// </summary>
    public static string Script(this AgentLogin login, bool installing = false, string? foundIn = null, bool reinstalling = false)
    {
        var lines = new List<string> { Paths };
        if (!string.IsNullOrEmpty(foundIn)) lines.Add($"$env:Path = {Quote(foundIn)} + ';' + $env:Path");
        // WorkBuddy has a CodeBuddy of its own, so another is only installed when asked for.
        if (login != AgentLogin.ZCode && (installing || login != AgentLogin.CodeBuddy)) lines.Add(Install(login, reinstalling));
        lines.Add(SignIn(login));
        return string.Join("\n", lines);
    }

    private static string Install(AgentLogin login, bool reinstalling)
    {
        var name = Executable(login);
        var command = login.Installer();
        var missing = reinstalling ? "$true"
            : login.Repairs() ? $"-not (Find-D1VCommand {name}) -or -not $(try {{ & (Find-D1VCommand {name}).Source --version *> $null; $LASTEXITCODE -eq 0 }} catch {{ $false }})"
            : $"-not (Find-D1VCommand {name})";
        var body = new List<string>();
        if (command.StartsWith("npm ", StringComparison.Ordinal))
            body.Add("if (-not (Find-D1VCommand npm)) { Write-Host 'This agent needs Node.js (https://nodejs.org).'; exit 1 }");
        if (login == AgentLogin.Mcode)
            body.Add("Write-Host 'The MiniMax Code desktop app does not include this command, so it is installed beside it.'");
        if (login.Repairs())
            body.Add($"if (Find-D1VCommand {name}) {{ Write-Host 'The installed {name} cannot start. Installing it again, then signing in.' }}");
        body.Add($"Write-Host {Quote("> " + command)}");
        // The installer's own "exit" must not end this script. Codex's would otherwise ask to start Codex.
        body.Add("$env:CODEX_NON_INTERACTIVE = '1'");
        body.Add($"powershell.exe -NoLogo -NoProfile -Command {Quote("$ProgressPreference='SilentlyContinue'; " + command + (command.StartsWith("irm", StringComparison.Ordinal) ? "" : "; exit $LASTEXITCODE"))}");
        body.Add("if ($LASTEXITCODE -ne 0) { exit 1 }");
        body.Add("Update-D1VPath");
        return $"if ({missing}) {{\n    {string.Join("\n    ", body)}\n}}";
    }

    private static string Run(string name, string arguments) => $$"""
        $agent = Find-D1VCommand {{name}}
        if (-not $agent) { Write-Host '{{name}} is not recognized as a command.'; exit 1 }
        & $agent.Source {{arguments}}
        exit $LASTEXITCODE
        """;

    private static string SignIn(AgentLogin login) => login switch
    {
        AgentLogin.Codex => Run("codex", "login"),
        AgentLogin.Claude => Run("claude", "auth login"),
        AgentLogin.Copilot => Run("copilot", ""),
        AgentLogin.OpenCode => Run("opencode", "auth login"),
        AgentLogin.Antigravity => Run("agy", "login"),
        // It has no sign-in command: its own page in the browser has one, and takes API keys.
        AgentLogin.Dsh => "Write-Host 'Sign in or add an API key under Settings > Models in the page that opens. Then close this terminal.'\n" + Run("dsh", "web"),
        // Accounts of the two sites are separate.
        AgentLogin.Mcode => """
            Write-Host '1) minimaxi.com (China)'
            Write-Host '2) minimax.io (Global)'
            $site = Read-Host 'Account [1/2]'
            $region = if ($site -eq '2') { @('--region', 'global') } else { @() }
            $agent = Find-D1VCommand mcode
            if (-not $agent) { Write-Host 'mcode is not recognized as a command.'; exit 1 }
            & $agent.Source login @region
            exit $LASTEXITCODE
            """,
        // D1V can use the models it has an API key for, which are set up in the app.
        AgentLogin.ZCode => """
            $app = @("$env:LOCALAPPDATA\Programs\ZCode\ZCode.exe", "$env:ProgramFiles\ZCode\ZCode.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
            if ($app) {
                Write-Host 'In the settings of ZCode, add a model provider with an API key. D1V uses its models.'
                Write-Host 'The plans of a Z.ai or BigModel account only work in ZCode itself.'
                Start-Process $app
                exit 0
            }
            Write-Host 'Install ZCode from the page that opens (https://zcode.z.ai).'
            Start-Process 'https://zcode.z.ai'
            exit 0
            """,
        _ => """
            $agent = Find-D1VCommand codebuddy
            if (-not $agent) { Write-Host 'Install the standalone CodeBuddy CLI to sign in here.'; exit 1 }
            & $agent.Source
            exit $LASTEXITCODE
            """,
    };
}
