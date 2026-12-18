using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// Writes a crash report when the app dies of an unhandled managed exception: a redacted text file
/// (versions, OS, exception chain and stack, the last log lines) and a small minidump, both under
/// <c>%LOCALAPPDATA%\D1V\crashes</c>. Nothing is ever uploaded; the user can attach the files to a
/// bug report ("Copy diagnostics" lists them).
///
/// Privacy: the text goes through <see cref="Redactor"/>. The minidump is written with
/// MiniDumpFilterMemory and without heap memory, so it holds thread stacks reduced to the pointers
/// needed for a stack trace, module list and registers: no strings from the heap, where prompts,
/// file contents and keys live. Only the newest <see cref="KeepReports"/> reports are kept.
///
/// Native crashes that end the process before .NET sees them (a XAML stowed exception, 0xc000027b)
/// are not caught here; Windows Error Reporting can be told to keep local dumps (see docs/RELEASE.md).
/// </summary>
public sealed class CrashReporter
{
    public const int KeepReports = 10;

    private readonly string _directory;
    private readonly Func<IReadOnlyList<string>> _context;
    private int _written;

    /// <param name="context">Extra lines for the report (daemon state …). Must not throw or block.</param>
    public CrashReporter(string? directory = null, Func<IReadOnlyList<string>>? context = null)
    {
        _directory = directory ?? DefaultDirectory;
        _context = context ?? (() => []);
    }

    public static string DefaultDirectory => Path.Combine(Settings.AppPaths.AppDataRoot(), "crashes");

    public string Directory => _directory;

    /// <summary>Hooks AppDomain and TaskScheduler; XAML's own UnhandledException is handed in by the app.</summary>
    public void Install()
    {
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            if (e.ExceptionObject is Exception ex) Write(ex, "AppDomain.UnhandledException", fatal: e.IsTerminating);
        };
        TaskScheduler.UnobservedTaskException += (_, e) => AppLog.Write($"unobserved task exception: {e.Exception.GetBaseException().GetType().Name}: {e.Exception.GetBaseException().Message}");
    }

    /// <summary>Writes a report. Returns the text file's path, or null when nothing could be written.</summary>
    public string? Write(Exception exception, string source, bool fatal, bool dump = true)
    {
        // A crash loop (a handler that throws) must not fill the disk.
        if (Interlocked.Increment(ref _written) > 3) return null;
        try
        {
            System.IO.Directory.CreateDirectory(_directory);
            var stamp = $"{DateTime.UtcNow:yyyyMMdd-HHmmss}-{Environment.ProcessId}";
            var textPath = Path.Combine(_directory, $"crash-{stamp}.txt");
            File.WriteAllText(textPath, BuildReport(exception, source, fatal, _context()), Encoding.UTF8);
            if (dump && OperatingSystem.IsWindows()) TryWriteMinidump(Path.Combine(_directory, $"crash-{stamp}.dmp"));
            Prune(_directory, KeepReports);
            AppLog.Write($"crash report written: {Path.GetFileName(textPath)} ({source})");
            return textPath;
        }
        catch (Exception) { return null; }
    }

    /// <summary>The report text, redacted. Public for the redaction test.</summary>
    public static string BuildReport(Exception exception, string source, bool fatal, IReadOnlyList<string> context, IReadOnlyList<string>? logTail = null)
    {
        var build = BuildInfo.Current;
        var text = new StringBuilder();
        text.AppendLine("D1V crash report (stays on this PC; attach it to a bug report if you like)");
        text.AppendLine($"Time (UTC): {DateTime.UtcNow:O}");
        text.AppendLine($"App: {build.InformationalVersion} ({build.Channel}, {build.Architecture})");
        text.AppendLine($"OS: {RuntimeInformation.OSDescription} ({RuntimeInformation.OSArchitecture})");
        text.AppendLine($".NET: {RuntimeInformation.FrameworkDescription}");
        text.AppendLine($"Source: {source}{(fatal ? " (fatal)" : "")}");
        foreach (var line in context) text.AppendLine(line);
        text.AppendLine();
        var depth = 0;
        for (var e = exception; e is not null && depth < 8; e = e.InnerException, depth++)
        {
            text.AppendLine(depth == 0 ? "Exception:" : "Caused by:");
            text.AppendLine($"  {e.GetType().FullName}: {e.Message} (HRESULT 0x{e.HResult:X8})");
            if (e.StackTrace is { } stack) text.AppendLine(stack);
        }
        if (exception is AggregateException aggregate)
            foreach (var inner in aggregate.InnerExceptions.Skip(1).Take(4))
                text.AppendLine($"Also: {inner.GetType().FullName}: {inner.Message}");
        text.AppendLine();
        text.AppendLine("Last log lines:");
        foreach (var line in logTail ?? AppLog.Current.Tail(40)) text.AppendLine("  " + line);
        return Redactor.Redact(text.ToString());
    }

    public static IReadOnlyList<FileInfo> Reports(string? directory = null)
    {
        var dir = new DirectoryInfo(directory ?? DefaultDirectory);
        return dir.Exists ? dir.GetFiles("crash-*.txt").OrderByDescending(f => f.LastWriteTimeUtc).ToList() : [];
    }

    private static void Prune(string directory, int keep)
    {
        foreach (var old in new DirectoryInfo(directory).GetFiles("crash-*.*").GroupBy(f => Path.GetFileNameWithoutExtension(f.Name))
                     .OrderByDescending(g => g.Max(f => f.LastWriteTimeUtc)).Skip(keep).SelectMany(g => g))
        {
            try { old.Delete(); } catch (Exception) { }
        }
    }

    // MiniDumpNormal | MiniDumpFilterMemory | MiniDumpWithoutAuxiliaryState
    private const uint DumpType = 0x00000000 | 0x00000008 | 0x00004000;

    private static void TryWriteMinidump(string path)
    {
        try
        {
            using var process = Process.GetCurrentProcess();
            using var file = new FileStream(path, FileMode.Create, FileAccess.ReadWrite, FileShare.None);
            if (!MiniDumpWriteDump(process.Handle, (uint)process.Id, file.SafeFileHandle, DumpType, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero))
            {
                file.Close();
                File.Delete(path);
            }
        }
        catch (Exception) { }
    }

    [DllImport("dbghelp.dll", SetLastError = true)]
    private static extern bool MiniDumpWriteDump(IntPtr process, uint processId, SafeFileHandle file, uint dumpType,
        IntPtr exceptionParam, IntPtr userStreamParam, IntPtr callbackParam);
}
