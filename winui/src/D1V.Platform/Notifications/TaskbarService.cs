using System.Runtime.InteropServices;
using D1V.Platform.Native;

namespace D1V.Platform.Notifications;

/// <summary>ITaskbarList3 progress and overlay, FlashWindowEx, and the app badge where Windows offers one.</summary>
public sealed class TaskbarService : ITaskbarService, IDisposable
{
    private ITaskbarList3? _taskbar;
    private IntPtr _overlay;
    private int _overlayCount = -1;
    private readonly Func<int, string> _overlayDescription;

    public TaskbarService(Func<int, string>? overlayDescription = null)
    {
        _overlayDescription = overlayDescription ?? (n => $"{n} sessions need you");
    }

    private ITaskbarList3? Taskbar
    {
        get
        {
            if (_taskbar is not null) return _taskbar;
            try
            {
                var taskbar = (ITaskbarList3)new CTaskbarList();
                taskbar.HrInit();
                _taskbar = taskbar;
            }
            catch (COMException) { }
            return _taskbar;
        }
    }

    public void SetProgress(IntPtr window, TaskbarProgress state, double value = 0)
    {
        if (window == IntPtr.Zero || Taskbar is not { } taskbar) return;
        var flag = state switch
        {
            TaskbarProgress.Indeterminate => TBPFLAG.TBPF_INDETERMINATE,
            TaskbarProgress.Normal => TBPFLAG.TBPF_NORMAL,
            TaskbarProgress.Paused => TBPFLAG.TBPF_PAUSED,
            TaskbarProgress.Error => TBPFLAG.TBPF_ERROR,
            _ => TBPFLAG.TBPF_NOPROGRESS,
        };
        try
        {
            taskbar.SetProgressState(window, flag);
            if (state is TaskbarProgress.Normal or TaskbarProgress.Paused or TaskbarProgress.Error)
                taskbar.SetProgressValue(window, (ulong)(Math.Clamp(value, 0, 1) * 1000), 1000);
        }
        catch (COMException) { }
    }

    public void SetAttentionCount(IntPtr window, int count)
    {
        SetBadge(count);
        if (window == IntPtr.Zero || Taskbar is not { } taskbar || count == _overlayCount) return;
        _overlayCount = count;
        var previous = _overlay;
        _overlay = count > 0 ? BadgeIcon.Create(count) : IntPtr.Zero;
        try { taskbar.SetOverlayIcon(window, _overlay, count > 0 ? _overlayDescription(count) : null); }
        catch (COMException) { }
        if (previous != IntPtr.Zero) Win32.DestroyIcon(previous);
    }

    // Set once the badge API has refused (it needs package identity, so an unpackaged app gets an error every time).
    private static bool _badgeUnavailable;

    /// <summary>The Start/taskbar badge (Windows App SDK BadgeNotificationManager). Best effort.</summary>
    private static void SetBadge(int count)
    {
        if (_badgeUnavailable) return;
        try
        {
            if (count > 0) Microsoft.Windows.BadgeNotifications.BadgeNotificationManager.Current.SetBadgeAsCount((uint)count);
            else Microsoft.Windows.BadgeNotifications.BadgeNotificationManager.Current.ClearBadge();
        }
        catch (Exception) { _badgeUnavailable = true; }
    }

    public void Flash(IntPtr window)
    {
        if (window == IntPtr.Zero) return;
        var info = new Win32.FLASHWINFO { cbSize = Marshal.SizeOf<Win32.FLASHWINFO>(), hwnd = window, dwFlags = Win32.FLASHW_TRAY | Win32.FLASHW_TIMERNOFG, uCount = 0 };
        Win32.FlashWindowEx(ref info);
    }

    public void StopFlashing(IntPtr window)
    {
        if (window == IntPtr.Zero) return;
        var info = new Win32.FLASHWINFO { cbSize = Marshal.SizeOf<Win32.FLASHWINFO>(), hwnd = window, dwFlags = Win32.FLASHW_STOP };
        Win32.FlashWindowEx(ref info);
    }

    public void Dispose()
    {
        if (_overlay != IntPtr.Zero) Win32.DestroyIcon(_overlay);
        _overlay = IntPtr.Zero;
    }

    // MARK: - COM

    private enum TBPFLAG { TBPF_NOPROGRESS = 0, TBPF_INDETERMINATE = 1, TBPF_NORMAL = 2, TBPF_ERROR = 4, TBPF_PAUSED = 8 }

    [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
    private class CTaskbarList { }

    [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ITaskbarList3
    {
        // ITaskbarList
        void HrInit();
        void AddTab(IntPtr hwnd);
        void DeleteTab(IntPtr hwnd);
        void ActivateTab(IntPtr hwnd);
        void SetActiveAlt(IntPtr hwnd);
        // ITaskbarList2
        void MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool fFullscreen);
        // ITaskbarList3
        void SetProgressValue(IntPtr hwnd, ulong ullCompleted, ulong ullTotal);
        void SetProgressState(IntPtr hwnd, TBPFLAG tbpFlags);
        void RegisterTab(IntPtr hwndTab, IntPtr hwndMDI);
        void UnregisterTab(IntPtr hwndTab);
        void SetTabOrder(IntPtr hwndTab, IntPtr hwndInsertBefore);
        void SetTabActive(IntPtr hwndTab, IntPtr hwndMDI, uint dwReserved);
        void ThumbBarAddButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarUpdateButtons(IntPtr hwnd, uint cButtons, IntPtr pButton);
        void ThumbBarSetImageList(IntPtr hwnd, IntPtr himl);
        void SetOverlayIcon(IntPtr hwnd, IntPtr hIcon, [MarshalAs(UnmanagedType.LPWStr)] string? pszDescription);
        void SetThumbnailTooltip(IntPtr hwnd, [MarshalAs(UnmanagedType.LPWStr)] string pszTip);
        void SetThumbnailClip(IntPtr hwnd, IntPtr prcClip);
    }
}

/// <summary>Draws the overlay badge: a filled circle with the count (9+ above nine), as a 32×32 icon.</summary>
internal static class BadgeIcon
{
    // 3×5 digit glyphs, one row per nibble (bit 2 = left column).
    private static readonly byte[][] Digits =
    [
        [7, 5, 5, 5, 7], [2, 6, 2, 2, 7], [7, 1, 7, 4, 7], [7, 1, 7, 1, 7], [5, 5, 7, 1, 1],
        [7, 4, 7, 1, 7], [7, 4, 7, 5, 7], [7, 1, 1, 1, 1], [7, 5, 7, 5, 7], [7, 5, 7, 1, 7],
    ];
    private static readonly byte[] Plus = [0, 2, 7, 2, 0];

    public static uint[] Render(int count, uint argb = 0xFFD9730D)
    {
        const int size = 32;
        var pixels = new uint[size * size];
        // Anti-aliased circle.
        for (var y = 0; y < size; y++)
            for (var x = 0; x < size; x++)
            {
                var dx = x + 0.5 - size / 2.0;
                var dy = y + 0.5 - size / 2.0;
                var coverage = Math.Clamp(size / 2.0 - Math.Sqrt(dx * dx + dy * dy), 0, 1);
                if (coverage <= 0) continue;
                var a = (uint)(coverage * 255);
                // Premultiplied BGRA.
                var r = ((argb >> 16) & 0xFF) * a / 255;
                var g = ((argb >> 8) & 0xFF) * a / 255;
                var b = (argb & 0xFF) * a / 255;
                pixels[y * size + x] = (a << 24) | (r << 16) | (g << 8) | b;
            }
        var glyphs = count > 9 ? new[] { Digits[9], Plus } : [Digits[Math.Clamp(count, 0, 9)]];
        const int scale = 4;
        var width = glyphs.Length * 3 * scale + (glyphs.Length - 1) * scale;
        var left = (size - width) / 2;
        var top = (size - 5 * scale) / 2;
        for (var gi = 0; gi < glyphs.Length; gi++)
            for (var row = 0; row < 5; row++)
                for (var col = 0; col < 3; col++)
                {
                    if ((glyphs[gi][row] & (4 >> col)) == 0) continue;
                    for (var sy = 0; sy < scale; sy++)
                        for (var sx = 0; sx < scale; sx++)
                        {
                            var px = left + gi * 4 * scale + col * scale + sx;
                            var py = top + row * scale + sy;
                            if (px is >= 0 and < size && py is >= 0 and < size) pixels[py * size + px] = 0xFFFFFFFF;
                        }
                }
        return pixels;
    }

    public static IntPtr Create(int count)
    {
        var pixels = Render(count);
        var handle = GCHandle.Alloc(pixels, GCHandleType.Pinned);
        try
        {
            var color = Win32.CreateBitmap(32, 32, 1, 32, handle.AddrOfPinnedObject());
            var mask = Win32.CreateBitmap(32, 32, 1, 1, IntPtr.Zero);
            var info = new Win32.ICONINFO { fIcon = true, hbmColor = color, hbmMask = mask };
            var icon = Win32.CreateIconIndirect(ref info);
            Win32.DeleteObject(color);
            Win32.DeleteObject(mask);
            return icon;
        }
        finally
        {
            handle.Free();
        }
    }
}
