using System.Text;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// A size-capped log: <c>app.log</c> rolls to <c>app.1.log</c> … <c>app.N.log</c> when it passes
/// <see cref="MaxBytes"/>, the oldest is deleted, so the folder never holds more than
/// <c>MaxBytes × (Keep + 1)</c>. Every line goes through <see cref="Redactor"/>. Thread-safe within
/// the process; another process writing the same file only risks an interleaved line. Never throws.
/// </summary>
public sealed class RollingFileLog
{
    private readonly object _lock = new();
    private readonly Func<DateTimeOffset> _clock;

    public RollingFileLog(string path, long maxBytes = 1_000_000, int keep = 4, Func<DateTimeOffset>? clock = null)
    {
        Path = path;
        MaxBytes = maxBytes;
        Keep = Math.Max(1, keep);
        _clock = clock ?? (() => DateTimeOffset.Now);
    }

    public string Path { get; }
    public long MaxBytes { get; }
    public int Keep { get; }

    public void Write(string message)
    {
        try
        {
            var line = $"{_clock():yyyy-MM-dd HH:mm:ss.fff zzz} [{Environment.CurrentManagedThreadId}] {Redactor.Redact(message)}{Environment.NewLine}";
            var bytes = Encoding.UTF8.GetBytes(line);
            lock (_lock)
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
                var info = new FileInfo(Path);
                if (info.Exists && info.Length + bytes.Length > MaxBytes) Roll(Path, Keep);
                using var stream = new FileStream(Path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
                stream.Write(bytes);
            }
        }
        catch (Exception) { }
    }

    /// <summary>The files of this log, newest first (for "Copy diagnostics").</summary>
    public IReadOnlyList<string> Files()
    {
        var list = new List<string>();
        if (File.Exists(Path)) list.Add(Path);
        for (var i = 1; i <= Keep; i++) if (File.Exists(RolledName(Path, i))) list.Add(RolledName(Path, i));
        return list;
    }

    /// <summary>The last <paramref name="lines"/> lines across the current and rolled files.</summary>
    public IReadOnlyList<string> Tail(int lines) => TailOf(Files(), lines);

    public static IReadOnlyList<string> TailOf(IEnumerable<string> newestFirst, int lines)
    {
        var collected = new List<string>();
        foreach (var file in newestFirst)
        {
            string[] content;
            try
            {
                using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                // Read at most the last 512 KB of each file.
                if (stream.Length > 512 * 1024) stream.Seek(-512 * 1024, SeekOrigin.End);
                using var reader = new StreamReader(stream, Encoding.UTF8);
                content = reader.ReadToEnd().Split('\n');
            }
            catch (Exception) { continue; }
            var chunk = content.Select(l => l.TrimEnd('\r')).Where(l => l.Length > 0).ToList();
            collected.InsertRange(0, chunk.Skip(Math.Max(0, chunk.Count - (lines - collected.Count))));
            if (collected.Count >= lines) break;
        }
        return collected;
    }

    /// <summary>
    /// Rolls <paramref name="path"/> if it is larger than <paramref name="maxBytes"/>. Used for the
    /// daemon's log, which the daemon appends to through an inherited handle: the file is renamed
    /// (the handle was opened with FILE_SHARE_DELETE), the running daemon keeps writing to the renamed
    /// file and the next daemon starts a new one.
    /// </summary>
    public static bool RollIfLarger(string path, long maxBytes, int keep)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.Length <= maxBytes) return false;
            Roll(path, keep);
            return true;
        }
        catch (Exception) { return false; }
    }

    public static string RolledName(string path, int index) =>
        System.IO.Path.Combine(System.IO.Path.GetDirectoryName(path)!, $"{System.IO.Path.GetFileNameWithoutExtension(path)}.{index}{System.IO.Path.GetExtension(path)}");

    private static void Roll(string path, int keep)
    {
        var oldest = RolledName(path, keep);
        if (File.Exists(oldest)) File.Delete(oldest);
        for (var i = keep - 1; i >= 1; i--)
        {
            var from = RolledName(path, i);
            if (File.Exists(from)) File.Move(from, RolledName(path, i + 1), overwrite: true);
        }
        File.Move(path, RolledName(path, 1), overwrite: true);
    }
}

/// <summary>The app's own log under <c>%LOCALAPPDATA%\D1V\logs</c> (or <c>%D1V_APP_DATA%\logs</c>).</summary>
public static class AppLog
{
    private static RollingFileLog? _log;

    public static string Directory => System.IO.Path.Combine(Settings.AppPaths.AppDataRoot(), "logs");

    public static RollingFileLog Current => _log ??= new RollingFileLog(System.IO.Path.Combine(Directory, "app.log"), maxBytes: 1_000_000, keep: 4);

    public static void Write(string message) => Current.Write(message);
}
