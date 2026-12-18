namespace D1V.Workbench.Inspector;

/// <summary>
/// What opening a file from the Files pane may do. The agent writes the files there, so a file
/// whose default program runs code (a script, an installer, a shortcut that points anywhere) is
/// never started by a double-click or Enter: those only preview it, and Open asks first with the
/// full path shown.
/// </summary>
public static class FileOpenPolicy
{
    /// <summary>
    /// Types Windows runs, installs, or follows rather than shows (executables, scripts and their
    /// hosts, installers, shortcuts and URL files, registry and settings files, help and HTML apps).
    /// </summary>
    public static readonly IReadOnlySet<string> RiskyExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        // Programs and libraries
        "exe", "com", "scr", "pif", "cpl", "dll", "ocx", "sys", "drv", "msc", "gadget",
        // Scripts and their hosts
        "bat", "cmd", "ps1", "psm1", "psd1", "ps1xml", "psc1", "vbs", "vbe", "js", "jse", "wsf", "wsh", "wsc", "ws",
        "hta", "sct", "py", "pyw", "pl", "rb", "jar", "appref-ms", "application",
        // Installers and packages
        "msi", "msp", "mst", "msix", "msixbundle", "appx", "appxbundle", "appinstaller", "vsix", "xbap",
        // Shortcuts, links and settings
        "lnk", "url", "website", "scf", "library-ms", "search-ms", "searchconnector-ms", "settingcontent-ms",
        "inf", "ins", "isp", "reg", "rdp", "theme", "themepack", "desktopthemepack", "diagcab", "mof",
        // Help, documents that run macros, disk images
        "chm", "hlp", "xll", "xlam", "docm", "dotm", "xlsm", "pptm", "iso", "img", "vhd", "vhdx",
    };

    /// <summary>True when the file's default program would run or follow it, so it must not open on a double-click.</summary>
    public static bool IsRisky(string path)
    {
        var name = Path.GetFileName(path.TrimEnd('.', ' '));
        var extension = Path.GetExtension(name).TrimStart('.');
        // No extension: Windows asks which program to use; nothing runs. ".exe." style names are trimmed above.
        return extension.Length > 0 && RiskyExtensions.Contains(extension);
    }

    /// <summary>What a double-click or Enter on a file does.</summary>
    public static FileOpenAction OnActivate(string path) => IsRisky(path) ? FileOpenAction.Preview : FileOpenAction.Open;

    /// <summary>What the Open command (menu, preview button) does.</summary>
    public static FileOpenAction OnOpenCommand(string path) => IsRisky(path) ? FileOpenAction.Confirm : FileOpenAction.Open;
}

public enum FileOpenAction
{
    Open,
    /// <summary>Select the file so its contents show, without starting anything.</summary>
    Preview,
    /// <summary>Ask first, with the full path shown.</summary>
    Confirm,
}
