using System.Text;

namespace D1V.Workbench.Sidebar;

// Serialize filesystem work across windows. Only paths are retained, never original image buffers.
internal static class ProjectArtwork
{
    private static readonly SemaphoreSlim Gate = new(1);
    private static readonly Dictionary<string, (long Until, string[] Paths)> Cache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly HashSet<string> Ignored = new(StringComparer.OrdinalIgnoreCase)
    {
        "node_modules", "target", "dist", "out", "DerivedData", "Pods", "vendor", "third_party",
        "artifacts", "examples", "fixtures", "test", "tests", "coverage", "tmp", "research", "tools",
        "file_icons", "bin", "obj", "venv", "__pycache__", "AppData"
    };

    internal static uint Seed(string path)
    {
        uint hash = 2166136261;
        foreach (byte b in Encoding.UTF8.GetBytes(path)) hash = unchecked((hash ^ b) * 16777619);
        return hash;
    }

    internal static async Task<string[]> PathsAsync(string folder)
    {
        await Gate.WaitAsync().ConfigureAwait(false);
        try
        {
            if (Cache.TryGetValue(folder, out var entry) && entry.Until > Environment.TickCount64) return entry.Paths;
            var paths = await Task.Run(() => Find(folder)).ConfigureAwait(false);
            if (Cache.Count >= 128) Cache.Remove(Cache.MinBy(e => e.Value.Until).Key);
            Cache[folder] = (Environment.TickCount64 + (paths.Length == 0 ? 120000 : 600000), paths);
            return paths;
        }
        finally { Gate.Release(); }
    }

    internal static string[] Find(string folder)
    {
        if (!Path.IsPathFullyQualified(folder) || folder.StartsWith(@"\\") ||
            Path.GetPathRoot(folder) == folder || folder == Environment.GetFolderPath(Environment.SpecialFolder.UserProfile))
            return [];
        if (OperatingSystem.IsWindows() && new DriveInfo(Path.GetPathRoot(folder)!).DriveType == DriveType.Network) return [];
        var queue = new Queue<(DirectoryInfo Dir, int Depth)>();
        queue.Enqueue((new DirectoryInfo(folder), 0));
        var options = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden | FileAttributes.System | FileAttributes.Offline };
        var matches = new List<(int Tier, int Depth, int Order, string Path)>();
        int entries = 0, visited = 0;
        while (queue.TryDequeue(out var item) && visited++ < 400 && entries < 8000)
        {
            var (dir, depth) = item;
            string parent = dir.Name.ToLowerInvariant();
            try
            {
                foreach (var file in dir.EnumerateFileSystemInfos("*", options))
                {
                    if (++entries > 8000) break;
                    if (file is DirectoryInfo child)
                    {
                        bool catalog = parent.EndsWith(".xcassets") && child.Name.Equals("AppIcon.appiconset", StringComparison.OrdinalIgnoreCase);
                        if (parent != "build" && (depth < 4 || catalog) && !Ignored.Contains(child.Name) &&
                            !child.Name.StartsWith('.') && (!parent.EndsWith(".xcassets") || catalog) && queue.Count + visited < 400)
                            queue.Enqueue((child, depth + 1));
                        continue;
                    }
                    string name = file.Name.ToLowerInvariant();
                    var order = file.Extension.ToLowerInvariant() switch { ".svg" => 0, ".png" => 1, ".ico" => 2, _ => -1 };
                    if (order < 0) continue;
                    var tier = Path.GetFileNameWithoutExtension(name) switch
                    {
                        "square44x44logo" or "square44x44logo.targetsize-48_altform-unplated" when parent == "assets" => 0,
                        "app-icon" or "appicon" => 0,
                        "icon" when parent is "build" or "resources" or "windows" or "icons" or "packaging" => 0,
                        "128x128@2x" when parent == "icons" => 0,
                        "apple-touch-icon" => 1,
                        "favicon" => order == 0 ? 2 : 3,
                        "icon" when depth == 0 || parent is "public" or "static" or "assets" or "art" or "app" or "site" or "web" or "website" => order == 0 ? 2 : 3,
                        "logo" => 4,
                        _ when parent == "appicon.appiconset" && order == 1 => 0,
                        _ => -1
                    };
                    if (tier >= 0 && file is FileInfo { Length: > 0 and <= 4194304 })
                        matches.Add((tier, depth, name.Contains("64") ? 0 : order + 1, file.FullName));
                }
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        return matches.Order().Take(8).Select(m => m.Path).ToArray();
    }
}
