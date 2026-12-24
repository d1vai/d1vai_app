using System.Runtime.InteropServices;
using D1V.App.Services;

namespace D1V.App.Shell;

/// <summary>
/// The window menu (Alt+Space, a right click on the title bar) is drawn by Windows in its own display
/// language. When the app was given a language of its own, its items are renamed to match.
/// </summary>
internal static class SystemMenu
{
    private static readonly (uint Command, string Key, string Accelerator)[] Items =
    [
        (0xF120, "SystemMenu_Restore", ""), (0xF010, "SystemMenu_Move", ""), (0xF000, "SystemMenu_Size", ""),
        (0xF020, "SystemMenu_Minimize", ""), (0xF030, "SystemMenu_Maximize", ""), (0xF060, "SystemMenu_Close", "\tAlt+F4"),
    ];

    public static void Localize(IntPtr window)
    {
        if (!Loc.IsOverridden) return;
        var menu = GetSystemMenu(window, false);
        if (menu == IntPtr.Zero) return;
        foreach (var (command, key, accelerator) in Items)
        {
            var info = new MENUITEMINFOW { cbSize = (uint)Marshal.SizeOf<MENUITEMINFOW>(), fMask = 0x40 /* MIIM_STRING */, dwTypeData = Loc.Get(key) + accelerator };
            SetMenuItemInfoW(menu, command, false, ref info);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct MENUITEMINFOW
    {
        public uint cbSize, fMask, fType, fState, wID;
        public IntPtr hSubMenu, hbmpChecked, hbmpUnchecked, dwItemData;
        public string dwTypeData;
        public uint cch;
        public IntPtr hbmpItem;
    }

    [DllImport("user32.dll")] private static extern IntPtr GetSystemMenu(IntPtr window, bool revert);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool SetMenuItemInfoW(IntPtr menu, uint item, bool byPosition, ref MENUITEMINFOW info);
}
