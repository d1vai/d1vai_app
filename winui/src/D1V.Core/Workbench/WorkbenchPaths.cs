namespace D1V.Core.Workbench;

/// <summary>
/// Path text helpers shared by the sidebar and the New Session page. They work on the path text
/// the daemon reports, with <c>/</c> or <c>\</c> separators, never on the file system, so the
/// same rules hold for macOS-style paths in tests and Windows paths at run time.
/// </summary>
public static class WorkbenchPaths
{
    public static bool IsSeparator(char c) => c is '/' or '\\';

    /// <summary>True for a root that must keep its separator: <c>/</c>, <c>\</c>, <c>C:\</c>.</summary>
    private static bool IsRoot(string path) =>
        path.Length == 1 && IsSeparator(path[0]) || path.Length == 3 && path[1] == ':' && IsSeparator(path[2]);

    /// <summary>The path without trailing separators, except a root (<c>/</c>, <c>C:\</c>).</summary>
    public static string TrimTrailingSeparators(string path)
    {
        var end = path.Length;
        while (end > 1 && IsSeparator(path[end - 1]) && !IsRoot(path[..end])) end--;
        return end == path.Length ? path : path[..end];
    }

    /// <summary>The last path component; the path itself for a root or a path without one.</summary>
    public static string LastComponent(string path)
    {
        var trimmed = TrimTrailingSeparators(path);
        var index = trimmed.LastIndexOfAny(['/', '\\']);
        var name = index < 0 ? trimmed : trimmed[(index + 1)..];
        return name.Length == 0 ? path : name;
    }

    /// <summary>The parent folder: <c>/a</c> for <c>/a/b</c>, <c>/</c> for <c>/a</c>, <c>C:\</c> for <c>C:\a</c>, "" for a bare name.</summary>
    public static string Parent(string path)
    {
        var trimmed = TrimTrailingSeparators(path);
        if (IsRoot(trimmed)) return trimmed;
        var index = trimmed.LastIndexOfAny(['/', '\\']);
        if (index < 0) return "";
        if (index == 0) return trimmed[..1];
        if (index == 2 && trimmed[1] == ':') return trimmed[..3];
        return trimmed[..index];
    }

    /// <summary><paramref name="component"/> appended with the separator the path already uses.</summary>
    public static string Append(string path, string component)
    {
        if (path.Length == 0) return component;
        if (IsSeparator(path[^1])) return path + component;
        var separator = path.Contains('\\') && !path.Contains('/') ? '\\' : '/';
        return path + separator + component;
    }
}
