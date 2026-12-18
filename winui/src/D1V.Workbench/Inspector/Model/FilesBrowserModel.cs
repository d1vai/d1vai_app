using System.Globalization;
using D1V.Core.Store;
using D1V.Workbench.Common;

namespace D1V.Workbench.Inspector;

/// <summary>A file or folder in the Files pane; <see cref="RelativePath"/> uses '/' and is the identity.</summary>
public sealed record FileNode(string FullPath, string RelativePath, string Name, bool IsDirectory, long? Size)
{
    public bool IsHeavy => IsDirectory && FilesBrowserModel.HeavyDirectories.Contains(Name);
}

/// <summary>A row of the tree: the node and how deep it is.</summary>
public sealed record FileRow(FileNode Node, int Depth, bool IsExpanded, bool IsSelected);

public enum FilePreviewKind { Loading, Text, Image, TooLarge, Binary, Failed }

/// <summary>What the preview under the tree shows for the selected file.</summary>
public sealed record FilePreview(FilePreviewKind Kind, string? Text = null, byte[]? Image = null, long Size = 0, string? Error = null)
{
    public static readonly FilePreview Loading = new(FilePreviewKind.Loading);
}

/// <summary>
/// The Files pane of a session (WorkbenchFilesPane.swift): the session folder as a lazily read
/// tree (a folder is listed the first time it is opened), a filter that searches the whole
/// folder breadth-first without entering heavy folders, and a preview of the selected file read
/// off the UI thread. One model per session, kept while the session exists, so switching
/// sessions keeps each tree as it was.
/// </summary>
public sealed class FilesBrowserModel
{
    /// <summary>Never listed.</summary>
    public static readonly IReadOnlySet<string> HiddenNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".git", ".DS_Store", "Thumbs.db", "desktop.ini" };

    /// <summary>Listed, but not searched into.</summary>
    public static readonly IReadOnlySet<string> HeavyDirectories = new HashSet<string>(StringComparer.Ordinal)
    {
        "node_modules", ".build", "target", "DerivedData", "Pods", ".next", ".nuxt", ".svelte-kit",
        ".venv", "venv", "__pycache__", ".gradle", ".turbo", ".cache", "bin", "obj",
    };

    public const long PreviewLimit = 512 * 1024;
    public const int SearchLimit = 500;
    public static readonly TimeSpan SearchDelay = TimeSpan.FromMilliseconds(120);

    private static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    { ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".ico", ".tif", ".tiff" };

    private readonly IWorkbenchFileSystem _fs;
    private readonly IUiDispatcher _ui;
    private readonly Dictionary<string, IReadOnlyList<FileNode>> _children = new(StringComparer.Ordinal);
    private readonly HashSet<string> _expanded = new(StringComparer.Ordinal);
    private readonly HashSet<string> _failed = new(StringComparer.Ordinal);
    private readonly HashSet<string> _loading = new(StringComparer.Ordinal);
    private CancellationTokenSource? _search;
    private CancellationTokenSource? _previewLoad;
    private string _query = "";

    public FilesBrowserModel(string root, IWorkbenchFileSystem fs, IUiDispatcher ui)
    {
        Root = root;
        _fs = fs;
        _ui = ui;
    }

    public string Root { get; }

    /// <summary>Raised on the UI thread whenever anything shown changed.</summary>
    public event Action? Changed;

    public bool IsRootLoaded => _children.ContainsKey("");
    public bool RootFailed => _failed.Contains("");
    public IReadOnlyCollection<string> Expanded => _expanded;
    public IReadOnlyList<FileNode>? Results { get; private set; }
    public bool IsSearching { get; private set; }
    public FileNode? Selected { get; private set; }
    public FilePreview? Preview { get; private set; }

    /// <summary>The filter; changing it searches again after <see cref="SearchDelay"/>.</summary>
    public string Query
    {
        get => _query;
        set
        {
            if (_query == value) return;
            _query = value;
            RunSearch();
        }
    }

    public IReadOnlyList<FileNode>? ChildrenOf(string folder) => _children.GetValueOrDefault(folder);

    /// <summary>The rows the tree shows: the root's children and those of every expanded folder under them.</summary>
    public IReadOnlyList<FileRow> VisibleRows
    {
        get
        {
            var rows = new List<FileRow>();
            void Walk(string folder, int depth)
            {
                if (!_children.TryGetValue(folder, out var nodes)) return;
                foreach (var node in nodes)
                {
                    var open = node.IsDirectory && _expanded.Contains(node.RelativePath);
                    rows.Add(new FileRow(node, depth, open, Selected?.RelativePath == node.RelativePath));
                    if (open) Walk(node.RelativePath, depth + 1);
                }
            }
            Walk("", 0);
            return rows;
        }
    }

    public void LoadRootIfNeeded()
    {
        if (!_children.ContainsKey("")) Load("");
    }

    public void Toggle(FileNode node)
    {
        if (!node.IsDirectory) return;
        if (!_expanded.Remove(node.RelativePath))
        {
            _expanded.Add(node.RelativePath);
            if (!_children.ContainsKey(node.RelativePath)) Load(node.RelativePath);
        }
        Raise();
    }

    /// <summary>A folder picked in the filter's results: the filter is cleared and the tree opened down to it.</summary>
    public void ShowInTree(FileNode node)
    {
        var path = "";
        foreach (var part in node.RelativePath.Split('/'))
        {
            path = path.Length == 0 ? part : path + "/" + part;
            if (path == node.RelativePath && !node.IsDirectory) break;
            _expanded.Add(path);
            if (!_children.ContainsKey(path)) Load(path);
        }
        if (!node.IsDirectory) Select(node);
        Query = "";
        Raise();
    }

    /// <summary>Lists the root and every expanded folder again, and reloads the filter and the preview.</summary>
    public void Refresh()
    {
        Load("");
        foreach (var folder in _expanded.Order(StringComparer.Ordinal).ToList()) Load(folder);
        RunSearch();
        if (Selected is { } selected) Select(selected);
    }

    private void Load(string folder)
    {
        if (!_loading.Add(folder)) return;
        var root = Root;
        _ = Task.Run(() =>
        {
            IReadOnlyList<FileNode>? listed;
            try { listed = ListDirectory(_fs, root, folder); }
            catch (Exception) { listed = null; }
            _ui.Post(() =>
            {
                _loading.Remove(folder);
                if (listed is not null)
                {
                    _children[folder] = listed;
                    _failed.Remove(folder);
                }
                else
                {
                    _children[folder] = [];
                    _failed.Add(folder);
                }
                Raise();
            });
        });
    }

    /// <summary>The entries of a folder under <paramref name="root"/>: folders first, then by name (numbers in order), without hidden names.</summary>
    public static IReadOnlyList<FileNode> ListDirectory(IWorkbenchFileSystem fs, string root, string relativePath)
    {
        var folder = fs.Combine(root, relativePath);
        var nodes = new List<FileNode>();
        foreach (var entry in fs.List(folder))
        {
            if (HiddenNames.Contains(entry.Name)) continue;
            var relative = relativePath.Length == 0 ? entry.Name : relativePath + "/" + entry.Name;
            nodes.Add(new FileNode(fs.Combine(root, relative), relative, entry.Name, entry.IsDirectory, entry.IsDirectory ? null : entry.Size));
        }
        return Sorted(nodes);
    }

    public static List<FileNode> Sorted(IEnumerable<FileNode> nodes)
    {
        var list = nodes.ToList();
        list.Sort((a, b) =>
        {
            if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
            return NaturalCompare(a.Name, b.Name);
        });
        return list;
    }

    /// <summary>Case-insensitive, with runs of digits compared as numbers ("file2" before "file10"), as Explorer sorts.</summary>
    public static int NaturalCompare(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            if (char.IsDigit(a[i]) && char.IsDigit(b[j]))
            {
                int si = i, sj = j;
                while (i < a.Length && char.IsDigit(a[i])) i++;
                while (j < b.Length && char.IsDigit(b[j])) j++;
                var na = a[si..i].TrimStart('0');
                var nb = b[sj..j].TrimStart('0');
                if (na.Length != nb.Length) return na.Length.CompareTo(nb.Length);
                var c = string.CompareOrdinal(na, nb);
                if (c != 0) return c;
                continue;
            }
            var x = string.Compare(a, i, b, j, 1, CultureInfo.InvariantCulture, CompareOptions.IgnoreCase);
            if (x != 0) return x;
            i++;
            j++;
        }
        return (a.Length - i).CompareTo(b.Length - j);
    }

    // MARK: Filter

    private void RunSearch()
    {
        _search?.Cancel();
        var query = _query.Trim();
        if (query.Length == 0)
        {
            Results = null;
            IsSearching = false;
            Raise();
            return;
        }
        IsSearching = true;
        Raise();
        var cts = _search = new CancellationTokenSource();
        var root = Root;
        _ = Task.Run(async () =>
        {
            try
            {
                // Typing settles first.
                await Task.Delay(SearchDelay, cts.Token);
                var found = Search(_fs, root, query, SearchLimit, cts.Token);
                _ui.Post(() =>
                {
                    if (cts.IsCancellationRequested) return;
                    Results = found;
                    IsSearching = false;
                    Raise();
                });
            }
            catch (OperationCanceledException) { }
        });
    }

    private static readonly CompareInfo Compare = CultureInfo.InvariantCulture.CompareInfo;

    /// <summary>A file matches when its name contains the query (case and accents ignored); a query with '/' is matched against the relative path.</summary>
    public static bool Matches(string relativePath, string query)
    {
        query = query.Trim();
        if (query.Length == 0) return true;
        var subject = query.Contains('/') ? relativePath : relativePath[(relativePath.LastIndexOf('/') + 1)..];
        return Compare.IndexOf(subject, query, CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace) >= 0;
    }

    /// <summary>Breadth first, so files near the top come first; hidden entries skipped, heavy folders not entered; at most <paramref name="limit"/>.</summary>
    public static IReadOnlyList<FileNode> Search(IWorkbenchFileSystem fs, string root, string query, int limit, CancellationToken cancellation = default)
    {
        var found = new List<FileNode>();
        var queue = new Queue<string>();
        queue.Enqueue("");
        while (queue.Count > 0 && found.Count < limit)
        {
            cancellation.ThrowIfCancellationRequested();
            var folder = queue.Dequeue();
            IReadOnlyList<FileNode> nodes;
            try { nodes = ListDirectory(fs, root, folder); }
            catch (Exception) { continue; }
            foreach (var node in nodes)
            {
                if (Matches(node.RelativePath, query))
                {
                    found.Add(node);
                    if (found.Count >= limit) break;
                }
                if (node.IsDirectory && !node.IsHeavy) queue.Enqueue(node.RelativePath);
            }
        }
        return found;
    }

    // MARK: Preview

    public void Select(FileNode node)
    {
        Selected = node;
        _previewLoad?.Cancel();
        if (node.IsDirectory)
        {
            Preview = null;
            Raise();
            return;
        }
        Preview = FilePreview.Loading;
        Raise();
        var cts = _previewLoad = new CancellationTokenSource();
        _ = Task.Run(() =>
        {
            var loaded = LoadPreview(_fs, node.FullPath);
            _ui.Post(() =>
            {
                if (cts.IsCancellationRequested || Selected?.RelativePath != node.RelativePath) return;
                Preview = loaded;
                Raise();
            });
        });
    }

    public void ClearSelection()
    {
        _previewLoad?.Cancel();
        Selected = null;
        Preview = null;
        Raise();
    }

    public static bool IsImage(string path) => ImageExtensions.Contains(Path.GetExtension(path));

    public static FilePreview LoadPreview(IWorkbenchFileSystem fs, string path, long limit = PreviewLimit)
    {
        try
        {
            var size = fs.Size(path);
            if (IsImage(path))
            {
                // Images are shown scaled; a very large one is still too much to decode here.
                if (size > limit * 40) return new FilePreview(FilePreviewKind.TooLarge, Size: size);
                return new FilePreview(FilePreviewKind.Image, Image: fs.ReadPrefix(path, size), Size: size);
            }
            if (size > limit) return new FilePreview(FilePreviewKind.TooLarge, Size: size);
            var bytes = fs.ReadPrefix(path, limit);
            return TextFrom(bytes) is { } text
                ? new FilePreview(FilePreviewKind.Text, Text: text, Size: size)
                : new FilePreview(FilePreviewKind.Binary, Size: size);
        }
        catch (Exception e)
        {
            return new FilePreview(FilePreviewKind.Failed, Error: e.Message);
        }
    }

    /// <summary>The text of <paramref name="bytes"/>, or null when it does not look like text (a NUL byte, or not UTF-8).</summary>
    public static string? TextFrom(byte[] bytes)
    {
        var head = Math.Min(bytes.Length, 8192);
        for (var i = 0; i < head; i++) if (bytes[i] == 0) return null;
        try { return new System.Text.UTF8Encoding(false, true).GetString(bytes); }
        catch (System.Text.DecoderFallbackException) { return null; }
    }

    /// <summary>A size for people: 912 bytes, 14 KB, 3.2 MB.</summary>
    public static string FormatSize(long bytes) => bytes switch
    {
        < 1024 => ViewStrings.TF("Size_Bytes", bytes),
        < 1024 * 1024 => ViewStrings.TF("Size_KB", Math.Round(bytes / 1024.0)),
        _ => ViewStrings.TF("Size_MB", Math.Round(bytes / 1024.0 / 1024.0, 1)),
    };

    private void Raise() => Changed?.Invoke();
}

/// <summary>One Files model per session, so each keeps its tree; dropped with the session.</summary>
public sealed class FilesBrowserCache(IWorkbenchFileSystem fs, IUiDispatcher ui)
{
    private readonly Dictionary<string, FilesBrowserModel> _models = new(StringComparer.Ordinal);

    public FilesBrowserModel ModelFor(string sessionId, string cwd)
    {
        if (_models.TryGetValue(sessionId, out var existing) && existing.Root == cwd) return existing;
        var model = new FilesBrowserModel(cwd, fs, ui);
        _models[sessionId] = model;
        return model;
    }

    public void KeepOnly(IEnumerable<string> sessionIds)
    {
        var keep = new HashSet<string>(sessionIds, StringComparer.Ordinal);
        foreach (var id in _models.Keys.Where(id => !keep.Contains(id)).ToList()) _models.Remove(id);
    }
}
