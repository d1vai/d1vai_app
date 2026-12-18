namespace D1V.Platform.Native;

/// <summary>The few window helpers the app needs directly.</summary>
public static class Win32Public
{
    /// <summary>Restores a minimised window and brings it to the front (allowed after a user action, hotkey or toast).</summary>
    public static void ForceForeground(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        if (Win32.IsIconic(hwnd)) Win32.ShowWindow(hwnd, Win32.SW_RESTORE);
        Win32.SetForegroundWindow(hwnd);
    }

    public static uint DpiForWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return 96;
        var dpi = Win32.GetDpiForWindow(hwnd);
        return dpi == 0 ? 96 : dpi;
    }
}
