using System.Runtime.InteropServices;

namespace D1V.Platform.Terminal;

/// <summary>
/// Whether a process has children. A shell with a child process is running a program, so its prompt is not
/// idle and a command typed into it would reach that program (Toolhelp32 snapshot of the process table).
/// </summary>
public static class ChildProcesses
{
    private const uint TH32CS_SNAPPROCESS = 0x2;
    private static readonly IntPtr InvalidHandle = new(-1);

    /// <summary>
    /// True when <paramref name="parentId"/> runs something. A child with <paramref name="wrapped"/>'s file name is
    /// the shell itself (Git's bin\bash.exe only starts usr\bin\bash.exe), so its children count instead.
    /// False when the process table cannot be read.
    /// </summary>
    public static bool HasAny(int parentId, string? wrapped = null)
    {
        if (!OperatingSystem.IsWindows()) return false;
        var snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snapshot == InvalidHandle) return false;
        var processes = new List<(int Id, int Parent, string Name)>();
        try
        {
            var entry = new PROCESSENTRY32W { dwSize = (uint)Marshal.SizeOf<PROCESSENTRY32W>() };
            if (!Process32FirstW(snapshot, ref entry)) return false;
            do processes.Add(((int)entry.th32ProcessID, (int)entry.th32ParentProcessID, entry.szExeFile));
            while (Process32NextW(snapshot, ref entry));
        }
        finally
        {
            CloseHandle(snapshot);
        }
        var shell = Path.GetFileName(wrapped);
        var children = processes.Where(p => p.Parent == parentId && p.Id != parentId).ToList();
        if (children.Count == 1 && !string.IsNullOrEmpty(shell) && string.Equals(children[0].Name, shell, StringComparison.OrdinalIgnoreCase))
            return processes.Any(p => p.Parent == children[0].Id && p.Id != children[0].Id);
        return children.Count > 0;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32W
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool Process32FirstW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool Process32NextW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);
}
