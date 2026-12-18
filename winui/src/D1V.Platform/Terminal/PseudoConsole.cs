using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using D1V.Platform.Native;
using Microsoft.Win32.SafeHandles;

namespace D1V.Platform.Terminal;

/// <summary>A process attached to a terminal: reads its output, writes its input, resizes, ends.</summary>
public interface IPtyProcess : IDisposable
{
    /// <summary>Output bytes as the program writes them (raised on a background thread).</summary>
    event Action<ReadOnlyMemory<byte>>? Output;

    /// <summary>Raised once when the program has exited (exit code), on a background thread.</summary>
    event Action<int>? Exited;

    int ProcessId { get; }
    bool HasExited { get; }

    void Write(ReadOnlySpan<byte> data);
    void Write(string text) => Write(Encoding.UTF8.GetBytes(text));
    void Resize(int columns, int rows);
}

/// <summary>Starts processes attached to a pseudo console.</summary>
public interface IPtyFactory
{
    IPtyProcess Start(PtyStartInfo info);
}

public sealed record PtyStartInfo(string Executable, IReadOnlyList<string> Arguments, string WorkingDirectory,
    IReadOnlyDictionary<string, string> Environment, int Columns, int Rows);

/// <summary>
/// A ConPTY (CreatePseudoConsole) process. Windows 10 1809+.
/// Lifetime: the wait thread owns the process handle and closes it last; the pseudo console handle
/// is used and closed only under <see cref="_gate"/>, so a resize never races its close; and
/// <see cref="Exited"/> fires after the output thread has drained everything the program wrote.
/// </summary>
public sealed class PseudoConsoleProcess : IPtyProcess
{
    private readonly object _gate = new();
    private IntPtr _console;                  // under _gate; Zero once closed
    private readonly SafeFileHandle _input;   // we write
    private readonly SafeFileHandle _outputPipe;  // we read
    private readonly FileStream _inputStream;
    private IntPtr _process;                  // owned by WaitLoop; Zero once closed (under _gate)
    private readonly object _writeLock = new();
    private readonly Thread _reader;
    private int _disposed;
    private volatile bool _exited;

    private Action<ReadOnlyMemory<byte>>? _output;
    // Set once someone listens: the reader starts on construction, before Start's caller can
    // subscribe, and must not read (and drop) the program's first output before then.
    private readonly ManualResetEventSlim _listening = new(false);

    public event Action<ReadOnlyMemory<byte>>? Output
    {
        add { _output += value; _listening.Set(); }
        remove { _output -= value; }
    }

    public event Action<int>? Exited;

    public int ProcessId { get; }
    public bool HasExited => _exited;

    private PseudoConsoleProcess(IntPtr console, SafeFileHandle input, SafeFileHandle output, IntPtr process, int pid)
    {
        _console = console;
        _input = input;
        _outputPipe = output;
        _process = process;
        ProcessId = pid;
        _inputStream = new FileStream(_input, FileAccess.Write, 1, false);
        _reader = new Thread(ReadLoop) { IsBackground = true, Name = "ConPTY output" };
        _reader.Start();
        new Thread(WaitLoop) { IsBackground = true, Name = "ConPTY wait" }.Start();
    }

    public static PseudoConsoleProcess Start(PtyStartInfo info)
    {
        if (!Win32.CreatePipe(out var ptyInputRead, out var inputWrite, IntPtr.Zero, 0)) throw new Win32Exception();
        if (!Win32.CreatePipe(out var outputRead, out var ptyOutputWrite, IntPtr.Zero, 0)) throw new Win32Exception();
        var size = new Win32.COORD { X = (short)Math.Clamp(info.Columns, 2, 1000), Y = (short)Math.Clamp(info.Rows, 1, 1000) };
        var hr = Win32.CreatePseudoConsole(size, ptyInputRead, ptyOutputWrite, 0, out var console);
        // The console holds its own references now.
        ptyInputRead.Dispose();
        ptyOutputWrite.Dispose();
        if (hr != 0) throw new Win32Exception(hr, "CreatePseudoConsole failed");

        var attributeSize = IntPtr.Zero;
        Win32.InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeSize);
        var attributes = Marshal.AllocHGlobal(attributeSize);
        try
        {
            if (!Win32.InitializeProcThreadAttributeList(attributes, 1, 0, ref attributeSize)) throw new Win32Exception();
            if (!Win32.UpdateProcThreadAttribute(attributes, 0, Win32.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception();
            var startup = new Win32.STARTUPINFOEX { lpAttributeList = attributes };
            startup.StartupInfo.cb = Marshal.SizeOf<Win32.STARTUPINFOEX>();
            // Not inheriting our std handles: the child talks only to the pseudo console.
            startup.StartupInfo.dwFlags = Win32.STARTF_USESTDHANDLES;
            var commandLine = CommandLine.Build(info.Executable, info.Arguments);
            var environment = EnvironmentBlock.Build(info.Environment);
            try
            {
                var cwd = Directory.Exists(info.WorkingDirectory) ? info.WorkingDirectory : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                if (!Win32.CreateProcessW(null, commandLine, IntPtr.Zero, IntPtr.Zero, false,
                        Win32.EXTENDED_STARTUPINFO_PRESENT | Win32.CREATE_UNICODE_ENVIRONMENT, environment, cwd, ref startup, out var pi))
                {
                    var error = Marshal.GetLastWin32Error();
                    Win32.ClosePseudoConsole(console);
                    throw new Win32Exception(error, $"Could not start {info.Executable}");
                }
                Win32.CloseHandle(pi.hThread);
                return new PseudoConsoleProcess(console, inputWrite, outputRead, pi.hProcess, pi.dwProcessId);
            }
            finally
            {
                Marshal.FreeHGlobal(environment);
            }
        }
        finally
        {
            Win32.DeleteProcThreadAttributeList(attributes);
            Marshal.FreeHGlobal(attributes);
        }
    }

    public void Write(ReadOnlySpan<byte> data)
    {
        if (_disposed != 0 || _exited) return;
        lock (_writeLock)
        {
            try
            {
                _inputStream.Write(data);
                _inputStream.Flush();
            }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
        }
    }

    public void Resize(int columns, int rows)
    {
        lock (_gate)
        {
            if (_console == IntPtr.Zero) return;
            Win32.ResizePseudoConsole(_console, new Win32.COORD { X = (short)Math.Clamp(columns, 2, 1000), Y = (short)Math.Clamp(rows, 1, 1000) });
        }
    }

    private void ReadLoop()
    {
        var buffer = new byte[16 * 1024];
        using var stream = new FileStream(_outputPipe, FileAccess.Read, 1, false);
        // The pipe holds what the program writes until then (a listener that never comes: read anyway).
        _listening.Wait(TimeSpan.FromSeconds(5));
        try
        {
            while (true)
            {
                var read = stream.Read(buffer, 0, buffer.Length);
                if (read <= 0) break;
                _output?.Invoke(buffer.AsMemory(0, read).ToArray());
            }
        }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
    }

    /// <summary>Closes the pseudo console once (it flushes the output pipe, which ends the read loop).</summary>
    private void CloseConsole()
    {
        IntPtr console;
        lock (_gate)
        {
            console = _console;
            _console = IntPtr.Zero;
        }
        // Outside the lock: ClosePseudoConsole can block until the reader drains the pipe.
        if (console != IntPtr.Zero) Win32.ClosePseudoConsole(console);
    }

    private void WaitLoop()
    {
        Win32.WaitForSingleObject(_process, Win32.INFINITE);
        Win32.GetExitCodeProcess(_process, out var code);
        _exited = true;
        // The last output first: closing the console ends the pipe, the reader finishes.
        CloseConsole();
        _reader.Join(TimeSpan.FromSeconds(5));
        lock (_gate)
        {
            Win32.CloseHandle(_process);
            _process = IntPtr.Zero;
        }
        Exited?.Invoke(unchecked((int)code));
        Dispose();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        try { _inputStream.Dispose(); } catch (IOException) { }
        if (_exited) return;
        // Closing the console ends the shell (it gets CTRL_CLOSE). Off the caller's thread: it can
        // block. A shell that does not go within two seconds is ended; WaitLoop still owns the handle.
        Task.Run(() =>
        {
            CloseConsole();
            lock (_gate)
            {
                if (_process == IntPtr.Zero) return;
            }
            Thread.Sleep(2000);
            lock (_gate)
            {
                if (_process != IntPtr.Zero && !_exited) Win32.TerminateProcess(_process, 1);
            }
        });
    }
}

public sealed class PseudoConsoleFactory : IPtyFactory
{
    public IPtyProcess Start(PtyStartInfo info) => PseudoConsoleProcess.Start(info);
}

/// <summary>Builds a Windows command line with the quoting rules of CommandLineToArgvW / the C runtime.</summary>
public static class CommandLine
{
    public static char[] Build(string executable, IEnumerable<string> arguments)
    {
        var sb = new StringBuilder();
        Append(sb, executable);
        foreach (var argument in arguments) { sb.Append(' '); Append(sb, argument); }
        sb.Append('\0');
        return sb.ToString().ToCharArray();
    }

    public static string Quote(string argument)
    {
        var sb = new StringBuilder();
        Append(sb, argument);
        return sb.ToString();
    }

    private static void Append(StringBuilder sb, string argument)
    {
        if (argument.Length > 0 && argument.IndexOfAny([' ', '\t', '\n', '\v', '"']) < 0)
        {
            sb.Append(argument);
            return;
        }
        sb.Append('"');
        var backslashes = 0;
        foreach (var c in argument)
        {
            if (c == '\\') { backslashes++; continue; }
            if (c == '"') { sb.Append('\\', backslashes * 2 + 1); sb.Append('"'); }
            else { sb.Append('\\', backslashes); sb.Append(c); }
            backslashes = 0;
        }
        sb.Append('\\', backslashes * 2);
        sb.Append('"');
    }
}

/// <summary>A CREATE_UNICODE_ENVIRONMENT block: sorted NAME=value pairs, each NUL-terminated, then a NUL.</summary>
internal static class EnvironmentBlock
{
    public static IntPtr Build(IReadOnlyDictionary<string, string> environment)
    {
        var sb = new StringBuilder();
        foreach (var (key, value) in environment.OrderBy(p => p.Key, StringComparer.OrdinalIgnoreCase))
        {
            if (key.Length == 0 || key.Contains('=') && !key.StartsWith('=')) continue;
            sb.Append(key).Append('=').Append(value).Append('\0');
        }
        sb.Append('\0');
        return Marshal.StringToHGlobalUni(sb.ToString());
    }
}
