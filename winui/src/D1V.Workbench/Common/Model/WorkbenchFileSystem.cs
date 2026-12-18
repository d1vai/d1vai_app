namespace D1V.Workbench.Common;

/// <summary>An entry of a folder listing.</summary>
public sealed record FileEntry(string Name, bool IsDirectory, long? Size);

/// <summary>
/// The file system as the side panel's Files pane and the New Session page read it. The disk on
/// a real run; an in-memory tree in the demo (whose sessions live in macOS-style folders that do
/// not exist on this PC) and in tests.
/// </summary>
public interface IWorkbenchFileSystem
{
    bool DirectoryExists(string path);
    bool FileExists(string path);

    /// <summary>The entries of a folder. Throws when it cannot be read.</summary>
    IReadOnlyList<FileEntry> List(string folder);

    long Size(string file);

    /// <summary>At most <paramref name="limit"/> bytes from the start of the file.</summary>
    byte[] ReadPrefix(string file, long limit);

    /// <summary>Joins a folder and a relative path ("a/b") with the system's separator style of <paramref name="root"/>.</summary>
    string Combine(string root, string relativePath);
}

public sealed class DiskFileSystem : IWorkbenchFileSystem
{
    public static readonly DiskFileSystem Instance = new();

    public bool DirectoryExists(string path) => Directory.Exists(path);
    public bool FileExists(string path) => File.Exists(path);

    public IReadOnlyList<FileEntry> List(string folder)
    {
        var info = new DirectoryInfo(folder);
        var result = new List<FileEntry>();
        foreach (var entry in info.EnumerateFileSystemInfos())
        {
            var isDirectory = (entry.Attributes & FileAttributes.Directory) != 0;
            result.Add(new FileEntry(entry.Name, isDirectory, isDirectory ? null : (entry as FileInfo)?.Length));
        }
        return result;
    }

    public long Size(string file) => new FileInfo(file).Length;

    public byte[] ReadPrefix(string file, long limit)
    {
        using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var length = (int)Math.Min(limit, stream.Length);
        var buffer = new byte[length];
        var read = 0;
        while (read < length)
        {
            var n = stream.Read(buffer, read, length - read);
            if (n == 0) break;
            read += n;
        }
        return read == length ? buffer : buffer[..read];
    }

    public string Combine(string root, string relativePath) =>
        relativePath.Length == 0 ? root : Path.Combine(root, relativePath.Replace('/', Path.DirectorySeparatorChar));
}

/// <summary>
/// A file tree in memory, keyed by full paths with '/' separators. Counts listings, so tests can
/// tell that folders are read only when opened.
/// </summary>
public sealed class InMemoryFileSystem : IWorkbenchFileSystem
{
    private readonly object _gate = new();
    private readonly Dictionary<string, byte[]> _files = new(StringComparer.Ordinal);
    private readonly HashSet<string> _folders = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> _listings = new(StringComparer.Ordinal);

    /// <summary>Folders that throw when listed (an unreadable folder).</summary>
    public HashSet<string> Unreadable { get; } = new(StringComparer.Ordinal);

    private static string Normalize(string path) => path.Replace('\\', '/').TrimEnd('/');

    public InMemoryFileSystem AddFile(string path, string text) => AddFile(path, System.Text.Encoding.UTF8.GetBytes(text));

    public InMemoryFileSystem AddFile(string path, byte[] bytes)
    {
        path = Normalize(path);
        lock (_gate)
        {
            _files[path] = bytes;
            AddFolderLocked(Parent(path));
        }
        return this;
    }

    public InMemoryFileSystem AddFolder(string path)
    {
        lock (_gate) AddFolderLocked(Normalize(path));
        return this;
    }

    private void AddFolderLocked(string path)
    {
        while (path.Length > 0 && _folders.Add(path)) path = Parent(path);
    }

    private static string Parent(string path)
    {
        var slash = path.LastIndexOf('/');
        return slash <= 0 ? "" : path[..slash];
    }

    /// <summary>How many times <paramref name="folder"/> was listed.</summary>
    public int ListingCount(string folder)
    {
        lock (_gate) return _listings.GetValueOrDefault(Normalize(folder));
    }

    public bool DirectoryExists(string path)
    {
        lock (_gate) return _folders.Contains(Normalize(path));
    }

    public bool FileExists(string path)
    {
        lock (_gate) return _files.ContainsKey(Normalize(path));
    }

    public IReadOnlyList<FileEntry> List(string folder)
    {
        folder = Normalize(folder);
        lock (_gate)
        {
            _listings[folder] = _listings.GetValueOrDefault(folder) + 1;
            if (Unreadable.Contains(folder) || !_folders.Contains(folder)) throw new IOException($"Cannot read {folder}");
            var prefix = folder + "/";
            var result = new List<FileEntry>();
            foreach (var sub in _folders)
                if (sub.StartsWith(prefix, StringComparison.Ordinal) && sub.IndexOf('/', prefix.Length) < 0)
                    result.Add(new FileEntry(sub[prefix.Length..], true, null));
            foreach (var (path, bytes) in _files)
                if (path.StartsWith(prefix, StringComparison.Ordinal) && path.IndexOf('/', prefix.Length) < 0)
                    result.Add(new FileEntry(path[prefix.Length..], false, bytes.Length));
            return result;
        }
    }

    public long Size(string file)
    {
        lock (_gate) return _files.TryGetValue(Normalize(file), out var bytes) ? bytes.Length : throw new FileNotFoundException(file);
    }

    public byte[] ReadPrefix(string file, long limit)
    {
        lock (_gate)
        {
            if (!_files.TryGetValue(Normalize(file), out var bytes)) throw new FileNotFoundException(file);
            return bytes.Length <= limit ? bytes : bytes[..(int)limit];
        }
    }

    public string Combine(string root, string relativePath) => relativePath.Length == 0 ? root : Normalize(root) + "/" + relativePath;
}
