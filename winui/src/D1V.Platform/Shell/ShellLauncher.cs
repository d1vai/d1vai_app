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
        if (FindOnPath("wt.exe") is { } wt) Start(wt, $"-d \"{folder.TrimEnd('\\')}\\.\"");
        else
        {
            var shell = new Terminal.DefaultShellLocator(_fileExists, _environment).Locate(null).Executable;
            Process.Start(new ProcessStartInfo(shell) { WorkingDirectory = folder, UseShellExecute = true });
        }
    }

    public bool IsVSCodeInstalled => VSCodePath() is not null;

    public bool OpenInVSCode(string folder)
    {
        if (VSCodePath() is not { } code) return false;
        if (code.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase))
            Process.Start(new ProcessStartInfo(code, Terminal.CommandLine.Quote(folder)) { UseShellExecute = false, CreateNoWindow = true });
        else Start(code, Terminal.CommandLine.Quote(folder));
        return true;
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
