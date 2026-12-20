using System.Diagnostics;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Win32;
using Windows.Storage;
using Windows.Storage.FileProperties;

namespace D1V.App.Shell;

internal static class ProjectEditors
{
    internal static IEnumerable<(string, string)> Installed()
    {
        string[] roots = [Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs"),
                          Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                          Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)];
        (string title, string directory, string binary)[] known = [
            ("Visual Studio Code", "Microsoft VS Code", "Code.exe"), ("Cursor", "Cursor", "Cursor.exe"),
            ("Antigravity", "Antigravity", "Antigravity.exe"), ("Antigravity IDE", "Antigravity IDE", "Antigravity IDE.exe"),
            ("Windsurf", "Windsurf", "Windsurf.exe"), ("Zed", "Zed", "Zed.exe"),
            ("Sublime Text", "Sublime Text", "sublime_text.exe"), ("Android Studio", @"Android\Android Studio\bin", "studio64.exe"),
            ("IntelliJ IDEA", @"JetBrains\IntelliJ IDEA\bin", "idea64.exe"), ("PyCharm", @"JetBrains\PyCharm\bin", "pycharm64.exe"),
            ("WebStorm", @"JetBrains\WebStorm\bin", "webstorm64.exe")];
        foreach (var (name, dir, binary) in known)
        {
            var path = roots.Where(Path.IsPathFullyQualified).Select(root => Path.Combine(root, dir, binary)).FirstOrDefault(File.Exists);
            if (path is null)
            {
                foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
                {
                    try
                    {
                        using var key = hive.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\App Paths\" + binary);
                        if (key?.GetValue(null) is string raw && raw.Trim('"') is { } file &&
                            Path.IsPathFullyQualified(file) && Path.GetFileName(file).Equals(binary, StringComparison.OrdinalIgnoreCase)
                            && File.Exists(file)) { path = file; break; }
                    }
                    catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException) { }
                }
            }
            if (path is not null) yield return (name, path);
        }
    }

    internal static void Open(string exe, string folder)
    {
        if (Path.IsPathFullyQualified(folder) && Directory.Exists(folder))
            Process.Start(new ProcessStartInfo(exe) { UseShellExecute = false, ArgumentList = { folder } })?.Dispose();
    }

    internal static async Task LoadIconAsync(MenuFlyoutItem item, string exe)
    {
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(exe);
            using var thumb = await file.GetThumbnailAsync(ThumbnailMode.SingleItem, 32);
            if (thumb is null) return;
            var image = new BitmapImage();
            await image.SetSourceAsync(thumb);
            item.Icon = new ImageIcon { Source = image };
        }
        catch (Exception) { /* Keep the fallback glyph when a thumbnail is unavailable. */ }
    }
}
