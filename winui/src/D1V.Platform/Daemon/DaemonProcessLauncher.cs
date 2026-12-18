using System.ComponentModel;
using System.Runtime.InteropServices;
using D1V.Platform.Native;
using D1V.Platform.Terminal;

namespace D1V.Platform.Daemon;

/// <summary>A started daemon process. Disposing it closes our handle only: the daemon keeps running.</summary>
public interface IDaemonProcess : IDisposable
{
    int Id { get; }
    bool HasExited { get; }
    int? ExitCode { get; }
}

public interface IDaemonProcessLauncher
{
    IDaemonProcess Start(DaemonCommand command, IReadOnlyDictionary<string, string> environment, string workingDirectory, string logPath);
}

/// <summary>
/// Starts the daemon detached, as the Mac does (posix_spawn with setsid): no console window
/// (CREATE_NO_WINDOW), its own process group, broken away from any job the app runs in (a
/// terminal or debugger job would otherwise kill it with the app), stdin from NUL and
/// stdout+stderr appended to the log. Not put in a kill-on-close job: on the Mac the daemon
/// outlives the app, and running sessions and background tasks keep going after the app quits.
/// </summary>
public sealed class Win32DaemonProcessLauncher : IDaemonProcessLauncher
{
    public IDaemonProcess Start(DaemonCommand command, IReadOnlyDictionary<string, string> environment, string workingDirectory, string logPath)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(logPath)!);
        Directory.CreateDirectory(workingDirectory);
        var inheritable = new Win32.SECURITY_ATTRIBUTES { nLength = Marshal.SizeOf<Win32.SECURITY_ATTRIBUTES>(), bInheritHandle = 1 };
        var log = Win32.CreateFileW(logPath, Win32.FILE_APPEND_DATA, Win32.FILE_SHARE_READ | Win32.FILE_SHARE_WRITE | Win32.FILE_SHARE_DELETE,
            ref inheritable, Win32.OPEN_ALWAYS, 0, IntPtr.Zero);
        var nul = Win32.CreateFileW("NUL", Win32.GENERIC_READ, Win32.FILE_SHARE_READ | Win32.FILE_SHARE_WRITE, ref inheritable, Win32.OPEN_EXISTING, 0, IntPtr.Zero);
        if (log == Win32.INVALID_HANDLE_VALUE || nul == Win32.INVALID_HANDLE_VALUE)
        {
            var error = Marshal.GetLastWin32Error();
            if (log != Win32.INVALID_HANDLE_VALUE) Win32.CloseHandle(log);
            if (nul != Win32.INVALID_HANDLE_VALUE) Win32.CloseHandle(nul);
            throw new DaemonLaunchException(DaemonLaunchError.SpawnFailed, $"Cannot open the daemon log {logPath}", new Win32Exception(error));
        }

        var handles = Marshal.AllocHGlobal(IntPtr.Size * 2);
        var attributeSize = IntPtr.Zero;
        Win32.InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attributeSize);
        var attributes = Marshal.AllocHGlobal(attributeSize);
        var environmentBlock = IntPtr.Zero;
        try
        {
            Marshal.WriteIntPtr(handles, 0, log);
            Marshal.WriteIntPtr(handles, IntPtr.Size, nul);
            if (!Win32.InitializeProcThreadAttributeList(attributes, 1, 0, ref attributeSize)) throw new Win32Exception();
            // Only these two handles are inherited, never anything else the app has open.
            if (!Win32.UpdateProcThreadAttribute(attributes, 0, Win32.PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles, IntPtr.Size * 2, IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception();
            var startup = new Win32.STARTUPINFOEX { lpAttributeList = attributes };
            startup.StartupInfo.cb = Marshal.SizeOf<Win32.STARTUPINFOEX>();
            startup.StartupInfo.dwFlags = Win32.STARTF_USESTDHANDLES;
            startup.StartupInfo.hStdInput = nul;
            startup.StartupInfo.hStdOutput = log;
            startup.StartupInfo.hStdError = log;

            var merged = Terminal.TerminalSession.ShellEnvironment();
            foreach (var (key, value) in environment) merged[key] = value;
            environmentBlock = EnvironmentBlock.Build(merged);
            var flags = Win32.CREATE_NO_WINDOW | Win32.CREATE_NEW_PROCESS_GROUP | Win32.CREATE_UNICODE_ENVIRONMENT | Win32.EXTENDED_STARTUPINFO_PRESENT;
            var commandLine = CommandLine.Build(command.Executable, command.Arguments);
            if (!Win32.CreateProcessW(null, commandLine, IntPtr.Zero, IntPtr.Zero, true, flags | Win32.CREATE_BREAKAWAY_FROM_JOB,
                    environmentBlock, workingDirectory, ref startup, out var pi))
            {
                // A job that does not allow breakaway refuses the flag: start inside it then.
                if (!Win32.CreateProcessW(null, commandLine, IntPtr.Zero, IntPtr.Zero, true, flags, environmentBlock, workingDirectory, ref startup, out pi))
                    throw new DaemonLaunchException(DaemonLaunchError.SpawnFailed, $"Cannot start {command.Executable}", new Win32Exception());
            }
            Win32.CloseHandle(pi.hThread);
            return new DaemonProcess(pi.hProcess, pi.dwProcessId);
        }
        finally
        {
            if (environmentBlock != IntPtr.Zero) Marshal.FreeHGlobal(environmentBlock);
            Win32.DeleteProcThreadAttributeList(attributes);
            Marshal.FreeHGlobal(attributes);
            Marshal.FreeHGlobal(handles);
            Win32.CloseHandle(log);
            Win32.CloseHandle(nul);
        }
    }

    private sealed class DaemonProcess(IntPtr handle, int id) : IDaemonProcess
    {
        private IntPtr _handle = handle;
        public int Id { get; } = id;

        public bool HasExited => _handle != IntPtr.Zero && Win32.WaitForSingleObject(_handle, 0) == Win32.WAIT_OBJECT_0;

        public int? ExitCode => HasExited && Win32.GetExitCodeProcess(_handle, out var code) ? unchecked((int)code) : null;

        public void Dispose()
        {
            if (_handle != IntPtr.Zero) Win32.CloseHandle(_handle);
            _handle = IntPtr.Zero;
        }
    }
}
