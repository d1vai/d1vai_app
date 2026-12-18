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

    /// <summary>
    /// True for a Windows path: a drive (<c>C:</c>), a UNC or device path (<c>\\server</c>), or any
    /// backslash. Such paths compare without regard to case or separator; other (Unix) paths compare exactly.
    /// </summary>
    public static bool IsWindowsPath(string path) =>
        path.Length >= 2 && path[1] == ':' && char.IsAsciiLetter(path[0]) || path.Contains('\\');

    /// <summary>
    /// The text two spellings of one folder share: for a Windows path, <c>\</c> separators, no trailing
    /// separator (except a root) and upper case, so <c>C:\Proj</c>, <c>c:/proj\</c> and <c>C:/PROJ</c> are one
    /// key; a Unix path only loses its trailing separators. For keys and comparisons, never for display.
    /// </summary>
    public static string FolderKey(string path)
    {
        if (!IsWindowsPath(path)) return TrimTrailingSeparators(path);
        return TrimTrailingSeparators(path.Replace('/', '\\')).ToUpperInvariant();
    }

    /// <summary>Compares folders by <see cref="FolderKey"/>: for dictionaries and sets keyed by a folder.</summary>
    public static readonly StringComparer FolderComparer = new FolderKeyComparer();

    private sealed class FolderKeyComparer : StringComparer
    {
        public override int Compare(string? x, string? y) =>
            x is null || y is null ? string.CompareOrdinal(x, y) : string.CompareOrdinal(FolderKey(x), FolderKey(y));

        public override bool Equals(string? x, string? y) =>
            ReferenceEquals(x, y) || x is not null && y is not null && string.Equals(FolderKey(x), FolderKey(y), StringComparison.Ordinal);

        public override int GetHashCode(string obj) => StringComparer.Ordinal.GetHashCode(FolderKey(obj));
    }
}
