using System.Diagnostics;
using D1V.Platform.Native;

namespace D1V.Platform.Shell;

/// <summary>Opening things in other apps.</summary>
public interface IShellLauncher
{
    /// <summary>Opens Explorer with the item selected (a folder is opened itself when <paramref name="select"/> is false).</summary>
    void RevealInExplorer(string path, bool select = true);

    /// <summary>Windows Terminal in the folder when installed, else PowerShell.</summary>
    void OpenInTerminal(string folder);

    /// <summary>VS Code when installed; false otherwise.</summary>
    bool OpenInVSCode(string folder);

    bool IsVSCodeInstalled { get; }

    /// <summary>The default handler of a file or http(s) URL.</summary>
    void Open(string target);
}

public sealed class ShellLauncher : IShellLauncher
{
    private readonly Func<string, bool> _fileExists;
    private readonly Func<string, string?> _environment;

    public ShellLauncher(Func<string, bool>? fileExists = null, Func<string, string?>? environment = null)
    {
        _fileExists = fileExists ?? File.Exists;
        _environment = environment ?? Environment.GetEnvironmentVariable;
    }

    public void RevealInExplorer(string path, bool select = true)
    {
        if (!select || !Path.Exists(path))
        {
            Open(Directory.Exists(path) ? path : Path.GetDirectoryName(path) ?? path);
            return;
        }
        if (Win32.SHParseDisplayName(path, IntPtr.Zero, out var pidl, 0, out _) == 0 && pidl != IntPtr.Zero)
        {
            try { Win32.SHOpenFolderAndSelectItems(pidl, 0, null, 0); }
            finally { Win32.CoTaskMemFree(pidl); }
        }
        else
        {
            Start("explorer.exe", $"/select,\"{path}\"");
        }
    }

    public void OpenInTerminal(string folder)
    {
        var shell = new Terminal.DefaultShellLocator(_fileExists, _environment).Locate(null).Executable;
        Process.Start(TerminalStartInfo(FindOnPath("wt.exe"), shell, folder));
    }

    /// <summary>
    /// The folder never goes on the command line: Windows Terminal splits its arguments on <c>;</c>
    /// even inside quotes, so a folder named <c>a;calc</c> would run a second command. It starts in
    /// the folder as its working directory and opens its tab there (<c>-d .</c>).
    /// </summary>
    public static ProcessStartInfo TerminalStartInfo(string? windowsTerminal, string fallbackShell, string folder)
    {
        var info = new ProcessStartInfo(windowsTerminal ?? fallbackShell) { WorkingDirectory = folder, UseShellExecute = false };
        if (windowsTerminal is not null)
        {
            info.ArgumentList.Add("-d");
            info.ArgumentList.Add(".");
        }
        return info;
    }

    public bool IsVSCodeInstalled => VSCodePath() is not null;

    public bool OpenInVSCode(string folder)
    {
        if (VSCodePath() is not { } code) return false;
        if (VSCodeStartInfo(code, folder, _fileExists, _environment("ComSpec")) is not { } info) return false;
        Process.Start(info);
        return true;
    }

    /// <summary>Characters cmd.exe acts on even inside an argument (BatBadBut): a folder with any of them is not passed to <c>code.cmd</c>.</summary>
    public const string CmdMetacharacters = "&|<>^%!\"\r\n";

    /// <summary>
    /// How to open <paramref name="folder"/> in VS Code. <c>Code.exe</c> runs directly with the
    /// folder as one argument. A <c>code.cmd</c> on PATH goes through cmd.exe, which acts on
    /// <c>&amp; | &lt; &gt; ^ % !</c> even inside quotes: first the <c>Code.exe</c> next to it
    /// (<c>bin\code.cmd</c> sits under the install folder) is used instead; failing that, a folder
    /// with a cmd metacharacter is refused (null) and any other is passed quoted, never bare.
    /// </summary>
    public static ProcessStartInfo? VSCodeStartInfo(string code, string folder, Func<string, bool> fileExists, string? comSpec = null)
    {
        if (code.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || code.EndsWith(".bat", StringComparison.OrdinalIgnoreCase))
        {
            // Split by hand so the rule is the same on every OS (tests run off Windows too).
            static string? Parent(string path) => path.TrimEnd('\\', '/') is var p && p.LastIndexOfAny(['\\', '/']) is var at and > 0 ? p[..at] : null;
            var install = Parent(code) is { } bin ? Parent(bin) : null;
            var exe = install is null ? null : install + "\\Code.exe";
            if (exe is not null && fileExists(exe)) code = exe;
            else
            {
                if (folder.IndexOfAny(CmdMetacharacters.ToCharArray()) >= 0 || code.IndexOfAny(CmdMetacharacters.ToCharArray()) >= 0) return null;
                // cmd /d /s /c ""code.cmd" "folder"": /s strips only the outer quotes; nothing inside is special.
                var target = folder.EndsWith('\\') ? folder + "." : folder;
                var cmd = new ProcessStartInfo(comSpec is { Length: > 0 } c ? c : "cmd.exe") { UseShellExecute = false, CreateNoWindow = true };
                cmd.Arguments = $"/d /s /c \"\"{code}\" \"{target}\"\"";
                return cmd;
            }
        }
        var info = new ProcessStartInfo(code) { UseShellExecute = false };
        info.ArgumentList.Add(folder);
        return info;
    }

    public void Open(string target) => Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });

    internal string? VSCodePath()
    {
        var local = _environment("LOCALAPPDATA");
        var programFiles = _environment("ProgramFiles");
        string?[] candidates =
        [
            local is null ? null : Path.Combine(local, "Programs", "Microsoft VS Code", "Code.exe"),
            programFiles is null ? null : Path.Combine(programFiles, "Microsoft VS Code", "Code.exe"),
            FindOnPath("code.cmd"),
        ];
        return candidates.FirstOrDefault(c => c is not null && _fileExists(c));
    }

    internal string? FindOnPath(string name)
    {
        foreach (var dir in (_environment("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            var candidate = Path.Combine(dir.Trim().Trim('"'), name);
            if (_fileExists(candidate)) return candidate;
        }
        var local = _environment("LOCALAPPDATA");
        if (local is not null)
        {
            var alias = Path.Combine(local, "Microsoft", "WindowsApps", name);
            if (_fileExists(alias)) return alias;
        }
        return null;
    }

    private static void Start(string file, string arguments) =>
        Process.Start(new ProcessStartInfo(file, arguments) { UseShellExecute = true });
}
