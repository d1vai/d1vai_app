using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Automation;

namespace D1V.E2E;

/// <summary>
/// UI Automation over the app's process: finds elements by name (the views set
/// AutomationProperties.Name on their controls), invokes them, types with SendInput, and captures
/// a window to a PNG cropped to its bounds. Everything waits with a timeout and fails loudly.
/// </summary>
public sealed class Ui(int processId)
{
    public static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(30);

    private readonly PropertyCondition _process = Target(processId);

    /// <summary>
    /// The app under test. Real input is refused unless it would reach this process (or this one, or the
    /// system file picker): other windows on the desktop may hold the user's own work.
    /// </summary>
    private static int _targetPid;

    private static PropertyCondition Target(int processId)
    {
        _targetPid = processId;
        return new PropertyCondition(AutomationElement.ProcessIdProperty, processId);
    }

    /// <summary>The process's top-level windows (main window, Settings, popups), newest first is not guaranteed.</summary>
    public IEnumerable<AutomationElement> Windows() =>
        AutomationElement.RootElement.FindAll(TreeScope.Children, _process).Cast<AutomationElement>();

    public AutomationElement Window(Func<AutomationElement, bool> match, TimeSpan? timeout = null, string what = "window") =>
        Wait(() => Windows().FirstOrDefault(match), timeout, what);

    public AutomationElement MainWindow(TimeSpan? timeout = null) =>
        Window(w => w.Current.ClassName == "WinUIDesktopWin32WindowClass" && !w.Current.Name.Contains("Settings", StringComparison.Ordinal), timeout, "main window");

    /// <summary>Every descendant of <paramref name="root"/> (the control view).</summary>
    public static IEnumerable<AutomationElement> All(AutomationElement root)
    {
        AutomationElementCollection found;
        try { found = root.FindAll(TreeScope.Descendants, Condition.TrueCondition); }
        catch (ElementNotAvailableException) { yield break; }
        foreach (AutomationElement element in found) yield return element;
    }

    public static string NameOf(AutomationElement e)
    {
        try { return e.Current.Name ?? ""; } catch (ElementNotAvailableException) { return ""; }
    }

    public static ControlType? TypeOf(AutomationElement e)
    {
        try { return e.Current.ControlType; } catch (ElementNotAvailableException) { return null; }
    }

    /// <summary>The first element under any of the process's windows whose name contains <paramref name="text"/> (and type, when given).</summary>
    public AutomationElement Find(string text, ControlType? type = null, TimeSpan? timeout = null, bool exact = false) =>
        Wait(() => TryFind(text, type, exact), timeout, $"'{text}'" + (type is null ? "" : $" ({type.ProgrammaticName})"));

    public AutomationElement? TryFind(string text, ControlType? type = null, bool exact = false)
    {
        foreach (var window in Windows())
            foreach (var e in All(window))
            {
                var name = NameOf(e);
                if (!(exact ? name == text : name.Contains(text, StringComparison.Ordinal))) continue;
                if (type is not null && TypeOf(e) != type) continue;
                if (IsOffscreen(e)) continue;
                return e;
            }
        return null;
    }

    public bool Exists(string text, ControlType? type = null) => TryFind(text, type) is not null;

    private static bool IsOffscreen(AutomationElement e)
    {
        try { return e.Current.IsOffscreen; } catch (ElementNotAvailableException) { return true; }
    }

    public static T Wait<T>(Func<T?> probe, TimeSpan? timeout, string what) where T : class
    {
        var watch = Stopwatch.StartNew();
        var limit = timeout ?? DefaultTimeout;
        while (true)
        {
            try
            {
                if (probe() is { } found) return found;
            }
            catch (ElementNotAvailableException) { }
            if (watch.Elapsed > limit) throw new TimeoutException($"Timed out after {limit.TotalSeconds:0} s waiting for {what}");
            Thread.Sleep(200);
        }
    }

    public static void WaitUntil(Func<bool> condition, TimeSpan? timeout, string what) =>
        Wait(() => condition() ? "ok" : null, timeout, what);

    // MARK: - Acting

    /// <summary>Invokes a button (Invoke, Toggle or SelectionItem pattern), else clicks its centre.</summary>
    public static void Click(AutomationElement e)
    {
        if (e.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke)) { ((InvokePattern)invoke).Invoke(); return; }
        if (e.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var select)) { ((SelectionItemPattern)select).Select(); return; }
        if (e.TryGetCurrentPattern(TogglePattern.Pattern, out var toggle)) { ((TogglePattern)toggle).Toggle(); return; }
        MouseClick(e, right: false);
    }

    public static void MouseClick(AutomationElement e, bool right)
    {
        var r = e.Current.BoundingRectangle;
        MouseClickAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2), right);
    }

    /// <summary>
    /// The first element named <paramref name="text"/>, scrolled into view: by its ScrollItem pattern, else by
    /// turning the mouse wheel over <paramref name="scrollOver"/> (up first, then down) until it is on screen.
    /// </summary>
    public AutomationElement FindScrolled(string text, AutomationElement scrollOver, TimeSpan? timeout = null)
    {
        var element = Wait(() => Windows().SelectMany(All).FirstOrDefault(e => NameOf(e).Contains(text, StringComparison.Ordinal)), timeout, $"'{text}'");
        if (!IsOffscreen(element)) return element;
        if (element.TryGetCurrentPattern(ScrollItemPattern.Pattern, out var scroll))
        {
            try { ((ScrollItemPattern)scroll).ScrollIntoView(); Thread.Sleep(300); } catch (InvalidOperationException) { }
            if (!IsOffscreen(element)) return element;
        }
        var r = scrollOver.Current.BoundingRectangle;
        SetCursorPos((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
        foreach (var delta in new[] { 120, -120 })
            for (var i = 0; i < 40 && IsOffscreen(element); i++)
            {
                Send(new INPUT { type = INPUT_MOUSE, u = new InputUnion { mi = new MOUSEINPUT { dwFlags = MOUSEEVENTF_WHEEL, mouseData = unchecked((uint)(delta * 3)) } } });
                Thread.Sleep(120);
            }
        if (IsOffscreen(element)) throw new TimeoutException($"Could not scroll '{text}' into view");
        Thread.Sleep(300);
        return element;
    }

    public static void MouseClickAt(int x, int y, bool right)
    {
        SetCursorPos(x, y);
        Thread.Sleep(80);
        var (down, up) = right ? (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP) : (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP);
        Send(MouseInput(down), MouseInput(up));
        Thread.Sleep(150);
    }

    /// <summary>Sets a text field's text (Value pattern), falling back to focusing it and typing.</summary>
    public static void SetText(AutomationElement e, string text)
    {
        if (e.TryGetCurrentPattern(ValuePattern.Pattern, out var value))
        {
            ((ValuePattern)value).SetValue(text);
            return;
        }
        e.SetFocus();
        Type(text);
    }

    /// <summary>Focuses the field and types <paramref name="text"/> as Unicode key events (what a user's typing sends).</summary>
    public static void TypeInto(AutomationElement e, string text)
    {
        e.SetFocus();
        Thread.Sleep(150);
        Type(text);
    }

    public static void Type(string text)
    {
        foreach (var ch in text)
        {
            Send(KeyInput(0, ch, KEYEVENTF_UNICODE), KeyInput(0, ch, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
            Thread.Sleep(8);
        }
    }

    /// <summary>A chord such as Ctrl+Enter: <paramref name="keys"/> are virtual-key codes pressed in order and released in reverse.</summary>
    public static void Chord(params ushort[] keys)
    {
        var inputs = keys.Select(k => KeyInput(k, '\0', 0)).Concat(keys.Reverse().Select(k => KeyInput(k, '\0', KEYEVENTF_KEYUP))).ToArray();
        Send(inputs);
        Thread.Sleep(150);
    }

    public static void MoveTo(int x, int y)
    {
        // Real move events: SetCursorPos alone, or a move to where the cursor already is, does not reach the
        // app's pointer events, which leaves the row it was on looking hovered. So arrive from one pixel away.
        var vx = GetSystemMetrics(76); var vy = GetSystemMetrics(77); var vw = Math.Max(1, GetSystemMetrics(78)); var vh = Math.Max(1, GetSystemMetrics(79));
        foreach (var px in new[] { x + 2, x })
        {
            Send(new INPUT { type = INPUT_MOUSE, u = new InputUnion { mi = new MOUSEINPUT {
                dx = (int)Math.Round((px - vx) * 65535.0 / (vw - 1)), dy = (int)Math.Round((y - vy) * 65535.0 / (vh - 1)),
                dwFlags = 0x0001 /* MOVE */ | 0x8000 /* ABSOLUTE */ | 0x4000 /* VIRTUALDESK */ } } });
            Thread.Sleep(30);
        }
        Thread.Sleep(60);
    }

    public static void MouseButton(bool down) => Send(MouseInput(down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP));

    public static void Drag(int x1, int y1, int x2, int y2)
    {
        MoveTo(x1, y1);
        MouseButton(down: true);
        Thread.Sleep(100);
        for (var i = 1; i <= 30; i++) { MoveTo(x1 + (x2 - x1) * i / 30, y1 + (y2 - y1) * i / 30); Thread.Sleep(25); }
        Thread.Sleep(100);
        MouseButton(down: false);
        Thread.Sleep(150);
    }

    public static void Wheel(int notches)
    {
        Send(new INPUT { type = INPUT_MOUSE, u = new InputUnion { mi = new MOUSEINPUT { dwFlags = MOUSEEVENTF_WHEEL, mouseData = unchecked((uint)(notches * 120)) } } });
        Thread.Sleep(120);
    }

    /// <summary>
    /// Types ASCII letters, digits, space and a few marks as scan codes (no Unicode events), so an
    /// active input method sees them as keystrokes and composes, like a person typing pinyin.
    /// </summary>
    public static void TypeScanCodes(string text)
    {
        foreach (var ch in text)
        {
            var vkScan = VkKeyScan(ch);
            if (vkScan == -1) continue;
            var vk = (ushort)(vkScan & 0xff);
            var shift = (vkScan & 0x100) != 0;
            var scan = (ushort)MapVirtualKey(vk, 0);
            var inputs = new List<INPUT>();
            if (shift) inputs.Add(ScanInput(0x10, (ushort)MapVirtualKey(0x10, 0), 0));
            inputs.Add(ScanInput(vk, scan, 0));
            inputs.Add(ScanInput(vk, scan, KEYEVENTF_KEYUP));
            if (shift) inputs.Add(ScanInput(0x10, (ushort)MapVirtualKey(0x10, 0), KEYEVENTF_KEYUP));
            Send(inputs.ToArray());
            Thread.Sleep(40);
        }
    }

    private static INPUT ScanInput(ushort vk, ushort scan, uint flags) =>
        new() { type = INPUT_KEYBOARD, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = flags | 0x0008 /* SCANCODE */ } } };

    private static readonly Dictionary<string, ushort> KeyNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ctrl"] = 0x11, ["shift"] = 0x10, ["alt"] = 0x12, ["lalt"] = 0xA4, ["lshift"] = 0xA0, ["win"] = 0x5B, ["enter"] = 0x0D, ["esc"] = 0x1B, ["tab"] = 0x09,
        ["space"] = 0x20, ["back"] = 0x08, ["backspace"] = 0x08, ["del"] = 0x2E, ["delete"] = 0x2E, ["escape"] = 0x1B, ["return"] = 0x0D, ["up"] = 0x26, ["down"] = 0x28, ["left"] = 0x25, ["right"] = 0x27,
        ["home"] = 0x24, ["end"] = 0x23, ["pgup"] = 0x21, ["pgdn"] = 0x22, ["f2"] = 0x71, ["f4"] = 0x73, ["f6"] = 0x75, ["f10"] = 0x79, ["period"] = 0xBE,
        ["comma"] = 0xBC, ["apps"] = 0x5D, ["prtsc"] = 0x2C, ["slash"] = 0xBF, ["minus"] = 0xBD, ["plus"] = 0xBB,
    };

    /// <summary>A chord written like <c>ctrl+shift+d</c>, <c>enter</c>, <c>f2</c>, <c>ctrl+1</c>, sent as virtual keys with their scan codes.</summary>
    public static void Keys(string chord)
    {
        // A name that is not a known key and longer than one character is a mistake, not its first letter.
        var keys = chord.Split('+').Select(k => KeyNames.TryGetValue(k, out var vk) ? vk
            : k.Length == 1 ? (ushort)char.ToUpperInvariant(k[0])
            : throw new ArgumentException($"unknown key '{k}' in '{chord}'")).ToArray();
        static bool Extended(ushort vk) => vk is 0x21 or 0x22 or 0x23 or 0x24 or 0x25 or 0x26 or 0x27 or 0x28 or 0x2E or 0x5B or 0x5D;
        INPUT Key(ushort vk, bool up) => new()
        {
            type = INPUT_KEYBOARD,
            u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = (ushort)MapVirtualKey(vk, 0), dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (Extended(vk) ? 1u : 0u) } },
        };
        Send(keys.Select(k => Key(k, false)).Concat(keys.Reverse().Select(k => Key(k, true))).ToArray());
        Thread.Sleep(150);
    }

    /// <summary>The screen pixels under the window (popups, tooltips and the candidate window included).</summary>
    public static string CaptureScreenArea(AutomationElement window, string path)
    {
        var hwnd = new IntPtr(window.Current.NativeWindowHandle);
        DwmGetWindowAttribute(hwnd, 9, out var frame, Marshal.SizeOf<RECT>());
        var width = Math.Max(1, frame.Right - frame.Left);
        var height = Math.Max(1, frame.Bottom - frame.Top);
        using var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bitmap)) g.CopyFromScreen(frame.Left, frame.Top, 0, 0, new Size(width, height));
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        bitmap.Save(path, ImageFormat.Png);
        return path;
    }

    /// <summary>The foreground window's keyboard layout, the IME's open state and conversion mode, and the candidate window's position.</summary>
    public static string ImeState()
    {
        var hwnd = GetForegroundWindow();
        var thread = GetWindowThreadProcessId(hwnd, out _);
        var layout = GetKeyboardLayout(thread);
        var ime = ImmGetDefaultIMEWnd(hwnd);
        var open = SendMessage(ime, 0x0283 /* WM_IME_CONTROL */, 0x0005 /* IMC_GETOPENSTATUS */, IntPtr.Zero);
        var mode = SendMessage(ime, 0x0283, 0x0001 /* IMC_GETCONVERSIONMODE */, IntPtr.Zero);
        var candidates = FindWindow("Microsoft.IME.UIManager.CandidateWindow.Host", null);
        var where = "none";
        if (candidates != IntPtr.Zero && IsWindowVisible(candidates) && GetWindowRect(candidates, out var r)) where = $"[{r.Left},{r.Top} {r.Right - r.Left}x{r.Bottom - r.Top}]";
        return $"layout=0x{layout.ToInt64():x8} open={open} conversion=0x{mode.ToInt64():x} (native={(mode.ToInt64() & 1) != 0}) candidates={where}";
    }

    /// <summary>When the foreground window is a Windows Terminal (the console a remote shell opened for this process), minimizes it.</summary>
    public static void MinimizeForegroundTerminal()
    {
        for (var i = 0; i < 3; i++)
        {
            var hwnd = GetForegroundWindow();
            var cls = new System.Text.StringBuilder(256);
            GetClassName(hwnd, cls, cls.Capacity);
            if (cls.ToString() is not ("CASCADIA_HOSTING_WINDOW_CLASS" or "ConsoleWindowClass")) return;
            ShowWindow(hwnd, 6 /* SW_MINIMIZE */);
            Thread.Sleep(300);
        }
    }

    /// <summary>The foreground window: class, title and process id (who gets the keystrokes).</summary>
    public static string ForegroundDescription()
    {
        var hwnd = GetForegroundWindow();
        GetWindowThreadProcessId(hwnd, out var pid);
        var cls = new System.Text.StringBuilder(256);
        GetClassName(hwnd, cls, cls.Capacity);
        var title = new System.Text.StringBuilder(256);
        GetWindowText(hwnd, title, title.Capacity);
        string name;
        try { name = Process.GetProcessById((int)pid).ProcessName; } catch (Exception) { name = "?"; }
        return $"hwnd=0x{hwnd.ToInt64():x} pid={pid} ({name}) class={cls} title=\"{title}\"";
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder name, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, System.Text.StringBuilder text, int max);

    /// <summary>Sets the foreground window's IME open state and conversion mode (0 = alphanumeric, 1 = native: Chinese for Pinyin).</summary>
    public static string SetImeMode(bool open, int conversion)
    {
        var hwnd = GetForegroundWindow();
        var ime = ImmGetDefaultIMEWnd(hwnd);
        SendMessage(ime, 0x0283, 0x0006 /* IMC_SETOPENSTATUS */, new IntPtr(open ? 1 : 0));
        SendMessage(ime, 0x0283, 0x0002 /* IMC_SETCONVERSIONMODE */, new IntPtr(conversion));
        Thread.Sleep(200);
        return ImeState();
    }

    public static void GetWindowRectPublic(IntPtr hwnd, out int l, out int t, out int r, out int b)
    {
        GetWindowRect(hwnd, out var rect);
        (l, t, r, b) = (rect.Left, rect.Top, rect.Right, rect.Bottom);
    }

    public static void GetCursor(out int x, out int y)
    {
        GetCursorPos(out var p);
        (x, y) = (p.X, p.Y);
    }

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PROCESSENTRY32
    {
        public uint dwSize, cntUsage, th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID, cntThreads, th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }

    [DllImport("kernel32.dll")] public static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool Process32First(IntPtr snapshot, ref PROCESSENTRY32 entry);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool Process32Next(IntPtr snapshot, ref PROCESSENTRY32 entry);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern short VkKeyScan(char ch);
    [DllImport("user32.dll")] private static extern uint MapVirtualKey(uint code, uint type);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] private static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("imm32.dll")] private static extern IntPtr ImmGetDefaultIMEWnd(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hwnd, uint msg, int w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr FindWindow(string? cls, string? name);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);

    public const ushort VK_RETURN = 0x0D, VK_CONTROL = 0x11, VK_SHIFT = 0x10, VK_ESCAPE = 0x1B, VK_OEM_PERIOD = 0xBE;

    public static void BringToFront(AutomationElement window)
    {
        var hwnd = new IntPtr(window.Current.NativeWindowHandle);
        // No synthetic Alt here: it would show the app's access-key tips.
        SwitchToThisWindow(hwnd, true);
        SetForegroundWindow(hwnd);
        Thread.Sleep(300);
    }

    /// <summary>
    /// Captures the window into a PNG cropped to its frame. PrintWindow renders the window even when
    /// something covers it; popups (menus, flyouts) are their own windows and do not show.
    /// </summary>
    public static string Capture(AutomationElement window, string path)
    {
        BringToFront(window);
        Thread.Sleep(400);
        var hwnd = new IntPtr(window.Current.NativeWindowHandle);
        GetWindowRect(hwnd, out var outer);
        var frame = outer;
        // The extended frame excludes the invisible resize borders.
        DwmGetWindowAttribute(hwnd, 9 /* DWMWA_EXTENDED_FRAME_BOUNDS */, out frame, Marshal.SizeOf<RECT>());
        var width = Math.Max(1, outer.Right - outer.Left);
        var height = Math.Max(1, outer.Bottom - outer.Top);
        using var full = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(full))
        {
            var dc = g.GetHdc();
            var ok = PrintWindow(hwnd, dc, 2 /* PW_RENDERFULLCONTENT */);
            g.ReleaseHdc(dc);
            if (!ok) g.CopyFromScreen(outer.Left, outer.Top, 0, 0, new Size(width, height));
        }
        var crop = new Rectangle(frame.Left - outer.Left, frame.Top - outer.Top, frame.Right - frame.Left, frame.Bottom - frame.Top);
        if (crop.Width <= 0 || crop.Height <= 0 || crop.Right > width || crop.Bottom > height) crop = new Rectangle(0, 0, width, height);
        using var bitmap = full.Clone(crop, full.PixelFormat);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        bitmap.Save(path, ImageFormat.Png);
        return path;
    }

    // MARK: - Win32

    private const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    private const uint KEYEVENTF_KEYUP = 0x2, KEYEVENTF_UNICODE = 0x4;
    private const uint MOUSEEVENTF_WHEEL = 0x800;
    private const uint MOUSEEVENTF_LEFTDOWN = 0x2, MOUSEEVENTF_LEFTUP = 0x4, MOUSEEVENTF_RIGHTDOWN = 0x8, MOUSEEVENTF_RIGHTUP = 0x10;

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint type; public InputUnion u; }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }

    private static INPUT MouseInput(uint flags) => new() { type = INPUT_MOUSE, u = new InputUnion { mi = new MOUSEINPUT { dwFlags = flags } } };
    private static INPUT KeyInput(ushort vk, char ch, uint flags) => new() { type = INPUT_KEYBOARD, u = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = ch, dwFlags = flags } } };

    private static void Send(params INPUT[] inputs)
    {
        // Key and button releases always go through, so nothing stays held down after a refusal.
        if (inputs.Any(i => i.type == INPUT_KEYBOARD && (i.u.ki.dwFlags & KEYEVENTF_KEYUP) == 0)) Require(GetForegroundWindow(), "the keyboard");
        if (inputs.Any(i => i.type == INPUT_MOUSE && (i.u.mi.dwFlags & (MOUSEEVENTF_LEFTDOWN | MOUSEEVENTF_RIGHTDOWN | MOUSEEVENTF_WHEEL)) != 0))
        {
            GetCursorPos(out var point);
            Require(WindowFromPoint(point), $"the pointer at {point.X},{point.Y}");
        }
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
    }

    private static void Require(IntPtr hwnd, string what)
    {
        GetWindowThreadProcessId(hwnd, out var pid);
        if (pid == _targetPid || pid == Environment.ProcessId) return;
        var name = "?";
        try { name = Process.GetProcessById((int)pid).ProcessName; } catch (Exception) { }
        if (name == "PickerHost") return;
        throw new InvalidOperationException($"input refused: {what} would reach {name}, not the app under test");
    }

    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(POINT point);

    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern void SwitchToThisWindow(IntPtr hwnd, bool altTab);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT value, int size);
}
