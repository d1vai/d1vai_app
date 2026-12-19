using System.Runtime.InteropServices;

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

    /// <summary>
    /// Shows the window minimised without activating it or taking the foreground (a start at sign-in
    /// with the tray off: the window is on the taskbar, nothing comes up over what the user is doing).
    /// </summary>
    public static void ShowMinimizedWithoutActivating(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return;
        Win32.ShowWindow(hwnd, Win32.SW_SHOWMINNOACTIVE);
    }

    /// <summary>Sets the process's explicit AppUserModelID (taskbar grouping, jump list, toasts).</summary>
    public static void SetExplicitAppUserModelId(string appUserModelId) => Win32.SetCurrentProcessExplicitAppUserModelID(appUserModelId);

    public static uint DpiForWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return 96;
        var dpi = Win32.GetDpiForWindow(hwnd);
        return dpi == 0 ? 96 : dpi;
    }

    /// <summary>True when the window is minimised (also when the presenter has not caught up yet).</summary>
    public static bool IsMinimized(IntPtr hwnd) => hwnd != IntPtr.Zero && Win32.IsIconic(hwnd);

    /// <summary>
    /// Draws the window frame (its border and, where the system draws one, the caption) dark or
    /// light, to match the content's theme. Fails quietly on systems without the attribute.
    /// </summary>
    public static void SetDarkFrame(IntPtr hwnd, bool dark)
    {
        if (hwnd == IntPtr.Zero) return;
        try
        {
            var value = dark ? 1 : 0;
            _ = DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref value, sizeof(int));
        }
        catch (Exception) { }
    }

    private const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
}
