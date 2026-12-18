using System.Runtime.InteropServices;
using D1V.Platform.Native;

namespace D1V.Platform.Tray;

/// <summary>A key combination such as "Ctrl+Alt+D". Pure parsing, so it is unit-tested.</summary>
public sealed record HotkeyGesture(bool Control, bool Alt, bool Shift, bool Win, uint VirtualKey, string KeyName)
{
    public uint Modifiers => (Control ? Win32.MOD_CONTROL : 0) | (Alt ? Win32.MOD_ALT : 0) | (Shift ? Win32.MOD_SHIFT : 0) | (Win ? Win32.MOD_WIN : 0);

    public override string ToString() =>
        string.Join('+', new[] { Control ? "Ctrl" : null, Alt ? "Alt" : null, Shift ? "Shift" : null, Win ? "Win" : null, KeyName }.Where(p => p is not null));

    /// <summary>
    /// Parses "Ctrl+Alt+D", "Win+Shift+Space", "Alt+F12". Needs at least one of Ctrl/Alt/Win (Shift
    /// alone would steal typing). Returns null for anything else.
    /// </summary>
    public static HotkeyGesture? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        bool ctrl = false, alt = false, shift = false, win = false;
        string? key = null;
        foreach (var raw in text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            switch (raw.ToLowerInvariant())
            {
                case "ctrl": case "control": ctrl = true; break;
                case "alt": alt = true; break;
                case "shift": shift = true; break;
                case "win": case "windows": case "meta": win = true; break;
                default:
                    if (key is not null) return null;
                    key = raw;
                    break;
            }
        }
        if (key is null || !(ctrl || alt || win)) return null;
        var vk = VirtualKeyOf(key, out var name);
        return vk == 0 ? null : new HotkeyGesture(ctrl, alt, shift, win, vk, name);
    }

    private static uint VirtualKeyOf(string key, out string name)
    {
        name = key.Length == 1 ? key.ToUpperInvariant() : char.ToUpperInvariant(key[0]) + key[1..].ToLowerInvariant();
        if (key.Length == 1)
        {
            var c = char.ToUpperInvariant(key[0]);
            if (c is >= 'A' and <= 'Z' or >= '0' and <= '9') return c;
            return c switch { '.' => 0xBE, ',' => 0xBC, '/' => 0xBF, ';' => 0xBA, '\'' => 0xDE, '[' => 0xDB, ']' => 0xDD, '`' => 0xC0, '-' => 0xBD, '=' => 0xBB, _ => 0u };
        }
        var lower = key.ToLowerInvariant();
        if (lower.Length is 2 or 3 && lower[0] == 'f' && int.TryParse(lower[1..], out var f) && f is >= 1 and <= 24) { name = "F" + f; return (uint)(0x70 + f - 1); }
        return lower switch
        {
            "space" => 0x20,
            "enter" or "return" => 0x0D,
            "tab" => 0x09,
            "home" => 0x24,
            "end" => 0x23,
            "insert" => 0x2D,
            "pageup" => 0x21,
            "pagedown" => 0x22,
            _ => 0u,
        };
    }
}

public interface IGlobalHotkeyService
{
    /// <summary>Registers the gesture system-wide; false when it is taken by another app or invalid.</summary>
    bool Register(HotkeyGesture gesture);
    void Unregister();
    event Action? Pressed;
}

public sealed record TrayMenuItem(int Id, string Title, bool IsSeparator = false, bool Checked = false, bool Enabled = true)
{
    public static TrayMenuItem Separator { get; } = new(0, "", IsSeparator: true);
}

public interface ITrayIconService
{
    bool IsVisible { get; }
    void Show(string tooltip, Func<IReadOnlyList<TrayMenuItem>> menu);
    void Hide();
    void SetTooltip(string tooltip);
    /// <summary>Left click (or Enter on the icon).</summary>
    event Action? Activated;
    event Action<int>? MenuItemInvoked;
}

/// <summary>
/// A hidden top-level window (not message-only, so it hears "TaskbarCreated" after Explorer restarts)
/// that hosts the notification-area icon and the global hotkey. Must be created on a thread with a
/// message loop — the UI thread.
/// </summary>
public sealed class ShellMessageWindow : ITrayIconService, IGlobalHotkeyService, IDisposable
{
    private const uint CallbackMessage = Win32.WM_APP + 1;
    private const int HotkeyId = 0xD1;

    private readonly Win32.WndProc _proc; // kept alive for the native callback
    private readonly uint _taskbarCreated;
    private readonly string _iconPath;
    private IntPtr _hwnd;
    private IntPtr _icon;
    private string _tooltip = "D1V";
    private Func<IReadOnlyList<TrayMenuItem>>? _menu;
    private bool _hotkeyRegistered;

    public event Action? Activated;
    public event Action<int>? MenuItemInvoked;
    public event Action? Pressed;

    public bool IsVisible { get; private set; }

    public ShellMessageWindow(string iconPath)
    {
        _iconPath = iconPath;
        _proc = WndProc;
        _taskbarCreated = Win32.RegisterWindowMessageW("TaskbarCreated");
    }

    private IntPtr Handle
    {
        get
        {
            if (_hwnd != IntPtr.Zero) return _hwnd;
            var instance = Win32.GetModuleHandleW(null);
            var className = "D1V.ShellMessageWindow";
            var wc = new Win32.WNDCLASSEX
            {
                cbSize = Marshal.SizeOf<Win32.WNDCLASSEX>(),
                lpfnWndProc = Marshal.GetFunctionPointerForDelegate(_proc),
                hInstance = instance,
                lpszClassName = className,
            };
            Win32.RegisterClassExW(ref wc); // fails harmlessly when already registered
            _hwnd = Win32.CreateWindowExW(0x80 /* WS_EX_TOOLWINDOW */, className, "D1V", 0x80000000 /* WS_POPUP */, 0, 0, 0, 0,
                IntPtr.Zero, IntPtr.Zero, instance, IntPtr.Zero);
            return _hwnd;
        }
    }

    // MARK: - Tray

    public void Show(string tooltip, Func<IReadOnlyList<TrayMenuItem>> menu)
    {
        _tooltip = tooltip;
        _menu = menu;
        if (_icon == IntPtr.Zero)
        {
            Win32.ExtractIconExW(_iconPath, 0, out _, out var small, 1);
            _icon = small;
        }
        var data = Data(Win32.NIF_MESSAGE | Win32.NIF_ICON | Win32.NIF_TIP | Win32.NIF_SHOWTIP);
        if (!IsVisible)
        {
            Win32.Shell_NotifyIconW(Win32.NIM_DELETE, ref data); // a stale icon from a crashed run
            IsVisible = Win32.Shell_NotifyIconW(Win32.NIM_ADD, ref data);
            data.uVersion = Win32.NOTIFYICON_VERSION_4;
            Win32.Shell_NotifyIconW(Win32.NIM_SETVERSION, ref data);
        }
        else Win32.Shell_NotifyIconW(Win32.NIM_MODIFY, ref data);
    }

    public void SetTooltip(string tooltip)
    {
        _tooltip = tooltip;
        if (!IsVisible) return;
        var data = Data(Win32.NIF_TIP | Win32.NIF_SHOWTIP);
        Win32.Shell_NotifyIconW(Win32.NIM_MODIFY, ref data);
    }

    public void Hide()
    {
        if (!IsVisible) return;
        var data = Data(0);
        Win32.Shell_NotifyIconW(Win32.NIM_DELETE, ref data);
        IsVisible = false;
    }

    private Win32.NOTIFYICONDATA Data(uint flags) => new()
    {
        cbSize = Marshal.SizeOf<Win32.NOTIFYICONDATA>(),
        hWnd = Handle,
        uID = 1,
        // No NIF_GUID: a GUID is bound to the exe path, which differs between dev builds.
        uFlags = flags,
        uCallbackMessage = CallbackMessage,
        hIcon = _icon,
        szTip = _tooltip.Length > 127 ? _tooltip[..127] : _tooltip,
        szInfo = "",
        szInfoTitle = "",
    };

    private void ShowMenu(int x, int y)
    {
        if (_menu is null) return;
        var menu = Win32.CreatePopupMenu();
        try
        {
            foreach (var item in _menu())
            {
                if (item.IsSeparator) Win32.AppendMenuW(menu, Win32.MF_SEPARATOR, UIntPtr.Zero, null);
                else Win32.AppendMenuW(menu, Win32.MF_STRING | (item.Checked ? Win32.MF_CHECKED : 0) | (item.Enabled ? 0 : Win32.MF_GRAYED),
                    (UIntPtr)item.Id, item.Title);
            }
            // The menu closes when clicking elsewhere only if our window is foreground.
            Win32.SetForegroundWindow(Handle);
            var rtl = System.Globalization.CultureInfo.CurrentUICulture.TextInfo.IsRightToLeft ? Win32.TPM_LAYOUTRTL : 0;
            var command = Win32.TrackPopupMenuEx(menu, Win32.TPM_RETURNCMD | Win32.TPM_RIGHTBUTTON | Win32.TPM_BOTTOMALIGN | rtl, x, y, Handle, IntPtr.Zero);
            if (command != 0) MenuItemInvoked?.Invoke((int)command);
        }
        finally
        {
            Win32.DestroyMenu(menu);
        }
    }

    // MARK: - Hotkey

    public bool Register(HotkeyGesture gesture)
    {
        Unregister();
        _hotkeyRegistered = Win32.RegisterHotKey(Handle, HotkeyId, gesture.Modifiers | Win32.MOD_NOREPEAT, gesture.VirtualKey);
        return _hotkeyRegistered;
    }

    public void Unregister()
    {
        if (!_hotkeyRegistered) return;
        Win32.UnregisterHotKey(Handle, HotkeyId);
        _hotkeyRegistered = false;
    }

    // MARK: - Window procedure

    private IntPtr WndProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == CallbackMessage)
        {
            // NOTIFYICON_VERSION_4: the event is in LOWORD(lParam), the anchor point in wParam.
            var evt = (uint)(lParam.ToInt64() & 0xFFFF);
            var x = (short)(wParam.ToInt64() & 0xFFFF);
            var y = (short)((wParam.ToInt64() >> 16) & 0xFFFF);
            switch (evt)
            {
                case Win32.NIN_SELECT:
                case Win32.NIN_KEYSELECT:
                case Win32.WM_LBUTTONUP:
                    Activated?.Invoke();
                    break;
                case Win32.WM_CONTEXTMENU:
                case Win32.WM_RBUTTONUP:
                    ShowMenu(x, y);
                    break;
            }
            return IntPtr.Zero;
        }
        if (msg == Win32.WM_HOTKEY && wParam.ToInt32() == HotkeyId)
        {
            Pressed?.Invoke();
            return IntPtr.Zero;
        }
        if (msg == _taskbarCreated && IsVisible && _menu is not null)
        {
            IsVisible = false;
            Show(_tooltip, _menu);
        }
        return Win32.DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    public void Dispose()
    {
        Hide();
        Unregister();
        if (_icon != IntPtr.Zero) Win32.DestroyIcon(_icon);
        if (_hwnd != IntPtr.Zero) Win32.DestroyWindow(_hwnd);
        _icon = _hwnd = IntPtr.Zero;
    }
}
