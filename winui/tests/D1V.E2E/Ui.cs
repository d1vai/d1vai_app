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

    private readonly PropertyCondition _process = new(AutomationElement.ProcessIdProperty, processId);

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

    private static void Send(params INPUT[] inputs) => SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());

    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern void SwitchToThisWindow(IntPtr hwnd, bool altTab);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT value, int size);
}
