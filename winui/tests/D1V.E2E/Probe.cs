using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

namespace D1V.E2E;

/// <summary>
/// Hand-driven checks of a running D1V: <c>D1V.E2E.exe probe [--pid N] [--script file] [command …]</c>.
/// Commands (one per argument, or one per line of the script; <c>#</c> starts a comment):
/// <list type="bullet">
/// <item><c>tree [file]</c>, <c>unnamed</c>, <c>focused</c>, <c>find text</c>, <c>value text</c>: what the UIA tree holds.</item>
/// <item><c>click text</c>, <c>mclick text</c>, <c>rclick text</c>, <c>dclick text</c>, <c>hover text</c>, <c>at x y</c>,
/// <c>move x y</c>, <c>wheel n</c>, <c>setfocus text</c>, <c>set text=value</c>: acting on elements (the first match whose name contains the text;
/// <c>=text</c> matches exactly; <c>text@Type</c> narrows by control type).</item>
/// <item><c>type text</c> (Unicode events), <c>scan text</c> (scan codes: what an input method sees), <c>keys ctrl+enter …</c>.</item>
/// <item><c>wait text [s]</c>, <c>gone text [s]</c>, <c>sleep ms</c>, <c>shot file</c> (window), <c>screen file</c> (the window's
/// screen area, popups and the input method's candidate window included).</item>
/// <item><c>clip-text text</c>, <c>clip-image file</c>, <c>clip-files path;path</c>, <c>clip-get</c>, <c>drop path;path target</c>
/// (a real OLE drag from this process onto the element), <c>procs</c> (D1V's process tree with private bytes and handles),
/// <c>window max|restore|min|size w h|pos x y</c>, <c>front</c>, <c>ime</c> (the foreground thread's keyboard layout and
/// conversion mode).</item>
/// </list>
/// Every command prints one line; a failed command prints <c>FAIL</c> and the run goes on.
/// </summary>
public static class Probe
{
    private static Ui _ui = null!;
    private static int _pid;
    private static int _failures;

    public static int Run(string[] args)
    {
        var commands = new List<string>();
        for (var i = 0; i < args.Length; i++)
        {
            if (args[i] == "--pid") { _pid = int.Parse(args[++i]); continue; }
            if (args[i] == "--script") { commands.AddRange(File.ReadAllLines(args[++i], Encoding.UTF8)); continue; }
            commands.Add(args[i]);
        }
        Console.OutputEncoding = Encoding.UTF8;
        if (_pid == 0) _pid = Newest("D1V")?.Id ?? 0;
        _ui = new Ui(_pid);
        // Started from a remote shell, the probe's own console (a Windows Terminal window) opens in
        // front of D1V and takes the keyboard: hide it and put D1V back in front before acting.
        var console = GetConsoleWindow();
        if (console != IntPtr.Zero) Ui.ShowWindow(console, 6 /* SW_MINIMIZE: Windows Terminal honours it on its pseudo window */);
        Thread.Sleep(300);
        Ui.MinimizeForegroundTerminal();
        if (_pid != 0 && !commands.Contains("--no-front"))
        {
            try { Ui.BringToFront(_ui.MainWindow(TimeSpan.FromSeconds(5))); } catch (Exception) { }
        }
        foreach (var raw in commands)
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var space = line.IndexOf(' ');
            var verb = space < 0 ? line : line[..space];
            var rest = space < 0 ? "" : line[(space + 1)..];
            try
            {
                var result = Execute(verb, rest);
                Console.WriteLine($"ok   {line}{(result is null ? "" : " => " + result)}");
            }
            catch (Exception e)
            {
                _failures++;
                Console.WriteLine($"FAIL {line} => {e.GetType().Name}: {e.Message}");
            }
        }
        return _failures == 0 ? 0 : 1;
    }

    [DllImport("kernel32.dll")] private static extern IntPtr GetConsoleWindow();

    private static Process? Newest(string name) =>
        Process.GetProcessesByName(name).OrderByDescending(p => { try { return p.StartTime; } catch { return DateTime.MinValue; } }).FirstOrDefault();

    private static AutomationElement Window()
    {
        if (_pid == 0) throw new InvalidOperationException("no D1V process");
        return _ui.MainWindow(TimeSpan.FromSeconds(20));
    }

    /// <summary>"text", "=text" (exact), "text@Button" (type), "text#2" (the second match).</summary>
    private static AutomationElement Element(string spec, TimeSpan? timeout = null)
    {
        var index = 0;
        var hash = spec.LastIndexOf('#');
        if (hash > 0 && int.TryParse(spec[(hash + 1)..], out var n)) { index = n - 1; spec = spec[..hash]; }
        ControlType? type = null;
        var at = spec.LastIndexOf('@');
        if (at > 0)
        {
            var typeName = spec[(at + 1)..];
            type = typeof(ControlType).GetField(typeName)?.GetValue(null) as ControlType;
            if (type is not null) spec = spec[..at];
        }
        var exact = spec.StartsWith('=');
        if (exact) spec = spec[1..];
        return Ui.Wait(() =>
        {
            var matches = new List<AutomationElement>();
            foreach (var window in _ui.Windows())
                foreach (var e in Ui.All(window))
                {
                    var name = Ui.NameOf(e);
                    if (!(exact ? name == spec : name.Contains(spec, StringComparison.Ordinal))) continue;
                    if (type is not null && Ui.TypeOf(e) != type) continue;
                    try { if (e.Current.IsOffscreen) continue; } catch { continue; }
                    matches.Add(e);
                    if (matches.Count > index) return matches[index];
                }
            return null;
        }, timeout ?? TimeSpan.FromSeconds(8), $"'{spec}'");
    }

    private static string Describe(AutomationElement e)
    {
        try
        {
            var c = e.Current;
            var r = c.BoundingRectangle;
            var value = e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) ? " value=" + Quote(((ValuePattern)p).Current.Value) : "";
            if (e.TryGetCurrentPattern(TogglePattern.Pattern, out var t)) value += " toggle=" + ((TogglePattern)t).Current.ToggleState;
            return $"{c.ControlType.ProgrammaticName.Replace("ControlType.", "")} {Quote(c.Name)} id={c.AutomationId} [{r.Left:0},{r.Top:0} {r.Width:0}x{r.Height:0}]" +
                   $"{(c.HasKeyboardFocus ? " FOCUSED" : "")}{(c.IsEnabled ? "" : " disabled")}{(c.IsOffscreen ? " offscreen" : "")}{value}" +
                   (string.IsNullOrEmpty(c.HelpText) ? "" : " help=" + Quote(c.HelpText)) +
                   (string.IsNullOrEmpty(c.ItemStatus) ? "" : " status=" + Quote(c.ItemStatus));
        }
        catch (ElementNotAvailableException) { return "(gone)"; }
    }

    private static string Quote(string? s) => "\"" + (s ?? "").Replace("\r", "\\r").Replace("\n", "\\n") + "\"";

    private static (int X, int Y) Center(AutomationElement e)
    {
        var r = e.Current.BoundingRectangle;
        return ((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
    }

    private static string? Execute(string verb, string rest)
    {
        switch (verb)
        {
            case "tree":
            {
                var lines = new List<string>();
                foreach (var window in _ui.Windows())
                {
                    lines.Add("WINDOW " + Describe(window));
                    Walk(window, 1, lines);
                }
                if (rest.Length > 0) { File.WriteAllLines(rest, lines, Encoding.UTF8); return $"{lines.Count} lines"; }
                foreach (var l in lines) Console.WriteLine(l);
                return null;
            }
            case "unnamed":
            {
                // Actionable or focusable elements without a name: what Narrator would read as "button".
                var actionable = new[] { ControlType.Button, ControlType.SplitButton, ControlType.CheckBox, ControlType.RadioButton, ControlType.ComboBox,
                    ControlType.Edit, ControlType.Hyperlink, ControlType.MenuItem, ControlType.ListItem, ControlType.TabItem, ControlType.TreeItem,
                    ControlType.Slider, ControlType.Thumb, ControlType.Document };
                var count = 0;
                foreach (var window in _ui.Windows())
                    foreach (var e in Ui.All(window))
                    {
                        try
                        {
                            var c = e.Current;
                            if (c.IsOffscreen) continue;
                            if (!actionable.Contains(c.ControlType) && !c.IsKeyboardFocusable) continue;
                            if (!string.IsNullOrWhiteSpace(c.Name)) continue;
                            count++;
                            Console.WriteLine("  UNNAMED " + Describe(e) + " parent=" + Quote(Ui.NameOf(TreeWalker.ControlViewWalker.GetParent(e))));
                        }
                        catch (ElementNotAvailableException) { }
                    }
                return $"{count} unnamed";
            }
            case "focused":
                return Describe(AutomationElement.FocusedElement);
            case "find":
                return Describe(Element(rest));
            case "where":
            {
                // Without waiting: the top edge of each on-screen group or text named like this (scroll positions).
                var seen = _ui.Windows().SelectMany(Ui.All).Where(e => Ui.TypeOf(e) == ControlType.Group && Ui.NameOf(e).Contains(rest, StringComparison.Ordinal) && !e.Current.IsOffscreen)
                    .Select(e => $"{Ui.NameOf(e)} @ {e.Current.BoundingRectangle.Top:F0}");
                return string.Join(" | ", seen.Distinct());
            }
            case "count":
                return _ui.Windows().SelectMany(Ui.All).Count(e => Ui.NameOf(e).Contains(rest, StringComparison.Ordinal)).ToString();
            case "value":
                return Element(rest).TryGetCurrentPattern(ValuePattern.Pattern, out var vp) ? Quote(((ValuePattern)vp).Current.Value) : "(no value pattern)";
            case "click":
                Ui.Click(Element(rest));
                return null;
            case "mclick":
            {
                var (x, y) = Center(Element(rest));
                Ui.MouseClickAt(x, y, right: false);
                return $"{x},{y}";
            }
            case "rclick":
            {
                var (x, y) = Center(Element(rest));
                Ui.MouseClickAt(x, y, right: true);
                return $"{x},{y}";
            }
            case "dclick":
            {
                var (x, y) = Center(Element(rest));
                Ui.MouseClickAt(x, y, right: false);
                Thread.Sleep(60);
                Ui.MouseClickAt(x, y, right: false);
                return $"{x},{y}";
            }
            case "hover":
            {
                var (x, y) = Center(Element(rest));
                Ui.MoveTo(x, y);
                return $"{x},{y}";
            }
            case "at":
            {
                var p = rest.Split(' ');
                Ui.MouseClickAt(int.Parse(p[0]), int.Parse(p[1]), right: p.Length > 2 && p[2] == "right");
                return null;
            }
            case "move":
            {
                var p = rest.Split(' ');
                Ui.MoveTo(int.Parse(p[0]), int.Parse(p[1]));
                return null;
            }
            case "drag":
            {
                // drag x1 y1 x2 y2: a left-button drag (splitters, selection).
                var p = rest.Split(' ').Select(int.Parse).ToArray();
                Ui.Drag(p[0], p[1], p[2], p[3]);
                return null;
            }
            case "wheel":
                Ui.Wheel(int.Parse(rest));
                return null;
            case "setfocus":
                Element(rest).SetFocus();
                return Describe(AutomationElement.FocusedElement);
            case "set":
            {
                var eq = rest.IndexOf('=', 1);
                Ui.SetText(Element(rest[..eq]), rest[(eq + 1)..].Replace("\\n", "\n"));
                return null;
            }
            case "type":
                Ui.Type(rest.Replace("\\n", "\n"));
                return null;
            case "scan":
                Ui.TypeScanCodes(rest);
                return null;
            case "keys":
                foreach (var chord in rest.Split(' ', StringSplitOptions.RemoveEmptyEntries)) Ui.Keys(chord);
                return null;
            case "wait":
            {
                var (text, seconds) = SplitSeconds(rest, 20);
                return Describe(Element(text, TimeSpan.FromSeconds(seconds)));
            }
            case "gone":
            {
                var (text, seconds) = SplitSeconds(rest, 20);
                Ui.WaitUntil(() => { try { Element(text, TimeSpan.Zero); return false; } catch (TimeoutException) { return true; } }, TimeSpan.FromSeconds(seconds), $"'{text}' to go");
                return null;
            }
            case "sleep":
                Thread.Sleep(int.Parse(rest));
                return null;
            case "front":
                Ui.BringToFront(Window());
                return null;
            case "shot":
                return Ui.Capture(Window(), rest);
            case "screen":
                return Ui.CaptureScreenArea(Window(), rest);
            case "clip-text":
                return Sta(() => System.Windows.Forms.Clipboard.SetText(rest.Replace("\\n", "\r\n")));
            case "clip-long":
                // clip-long N: N lines of text (a long paste).
                return Sta(() => System.Windows.Forms.Clipboard.SetText(string.Join("\r\n", Enumerable.Range(1, int.Parse(rest)).Select(i => $"line {i}: the quick brown fox jumps over the lazy dog"))));
            case "clip-image":
                return Sta(() => { using var image = Image.FromFile(rest); System.Windows.Forms.Clipboard.SetImage(image); });
            case "clip-files":
                return Sta(() =>
                {
                    var files = new System.Collections.Specialized.StringCollection();
                    files.AddRange(rest.Split(';'));
                    System.Windows.Forms.Clipboard.SetFileDropList(files);
                });
            case "clip-stat":
            {
                // clip-stat: the clipboard text's length and its last 120 characters (long answers).
                string? text = null;
                Sta(() => text = System.Windows.Forms.Clipboard.ContainsText() ? System.Windows.Forms.Clipboard.GetText() : "");
                text ??= "";
                return $"{text.Length} chars, ends {Quote(text.Length > 120 ? text[^120..] : text)}";
            }
            case "clip-get":
            {
                string? text = null;
                Sta(() => text = System.Windows.Forms.Clipboard.ContainsText() ? System.Windows.Forms.Clipboard.GetText() : "(no text)");
                return Quote(text);
            }
            case "drop":
            {
                // drop path;path target-element: a real OLE drag (like one from File Explorer) released over the element.
                var space = rest.LastIndexOf(' ');
                var paths = rest[..space].Split(';');
                var (x, y) = Center(Element(rest[(space + 1)..]));
                return DragDropFiles.Drag(paths, x, y);
            }
            case "close-window":
            {
                // close-window text: sends WM_CLOSE to the process's top-level window whose title contains the text.
                var w = _ui.Window(x => Ui.NameOf(x).Contains(rest, StringComparison.Ordinal), TimeSpan.FromSeconds(5), rest);
                Ui.PostMessage(new IntPtr(w.Current.NativeWindowHandle), 0x0010, IntPtr.Zero, IntPtr.Zero);
                return null;
            }
            case "any":
            {
                // any text: elements of every top-level window (taskbar, tray, toasts included) whose name contains the text.
                var hits = new List<string>();
                foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
                    foreach (var e in Ui.All(w))
                        if (Ui.NameOf(e).Contains(rest, StringComparison.OrdinalIgnoreCase)) hits.Add($"[{Ui.NameOf(w)}] " + Describe(e));
                return hits.Count == 0 ? "(none)" : string.Join("\n   ", hits.Take(20));
            }
            case "anyclick":
            case "anyrclick":
            {
                // anyclick text: clicks (anyrclick: right-clicks) the first element of any top-level window whose name contains the text.
                foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
                    foreach (var e in Ui.All(w))
                        if (Ui.NameOf(e).Contains(rest, StringComparison.OrdinalIgnoreCase) && !e.Current.IsOffscreen)
                        {
                            var (x, y) = Center(e);
                            Ui.MouseClickAt(x, y, right: verb == "anyrclick");
                            return Describe(e);
                        }
                throw new TimeoutException($"'{rest}' not found in any window");
            }
            case "procs":
                return ProcessReport();
            case "window":
                return WindowCommand(rest);
            case "ime":
                return Ui.ImeState();
            case "imemode":
                // imemode en|zh|off: Pinyin in English (alphanumeric) or Chinese mode, or the IME closed.
                return rest switch
                {
                    "zh" => Ui.SetImeMode(true, 0x401),
                    "off" => Ui.SetImeMode(false, 0),
                    _ => Ui.SetImeMode(true, 0),
                };
            case "fg":
                return Ui.ForegroundDescription();
            case "--no-front":
                return null;
            case "kill":
            {
                var killed = 0;
                foreach (var p in Process.GetProcessesByName(rest)) { try { p.Kill(); killed++; } catch { } }
                return $"{killed} killed";
            }
            case "pid":
                return _pid.ToString();
            case "attach":
                _pid = rest.Length > 0 ? int.Parse(rest) : Newest("D1V")?.Id ?? 0;
                _ui = new Ui(_pid);
                return _pid.ToString();
            case "invoke-menu":
            {
                // invoke-menu row|item: right-clicks the row and picks the item.
                var bar = rest.IndexOf('|');
                var (x, y) = Center(Element(rest[..bar]));
                Ui.MouseClickAt(x, y, right: true);
                Ui.Click(Element(rest[(bar + 1)..] + "@MenuItem", TimeSpan.FromSeconds(5)));
                return null;
            }
            case "menu":
            {
                // menu: lists the open context menu's items.
                var items = _ui.Windows().SelectMany(Ui.All).Where(e => Ui.TypeOf(e) == ControlType.MenuItem).Select(e => Ui.NameOf(e) + (e.Current.IsEnabled ? "" : " (disabled)"));
                return string.Join(" | ", items);
            }
            case "tooltip":
            {
                var tip = _ui.Windows().SelectMany(Ui.All).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.ToolTip);
                return tip is null ? "(none)" : Describe(tip);
            }
            default:
                throw new ArgumentException("unknown command " + verb);
        }
    }

    private static (string Text, int Seconds) SplitSeconds(string rest, int fallback)
    {
        var space = rest.LastIndexOf(' ');
        if (space > 0 && int.TryParse(rest[(space + 1)..], out var s)) return (rest[..space], s);
        return (rest, fallback);
    }

    private static void Walk(AutomationElement element, int depth, List<string> lines)
    {
        if (depth > 60) return;
        AutomationElement? child;
        try { child = TreeWalker.ControlViewWalker.GetFirstChild(element); } catch (ElementNotAvailableException) { return; }
        while (child is not null)
        {
            lines.Add(new string(' ', depth * 2) + Describe(child));
            Walk(child, depth + 1, lines);
            try { child = TreeWalker.ControlViewWalker.GetNextSibling(child); } catch (ElementNotAvailableException) { return; }
        }
    }

    private static string? Sta(Action action)
    {
        Exception? error = null;
        var thread = new Thread(() => { try { action(); } catch (Exception e) { error = e; } });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error is not null) throw error;
        return null;
    }

    private static string WindowCommand(string rest)
    {
        var hwnd = new IntPtr(Window().Current.NativeWindowHandle);
        var p = rest.Split(' ');
        switch (p[0])
        {
            case "max": Ui.ShowWindow(hwnd, 3); break;
            case "restore": Ui.ShowWindow(hwnd, 9); break;
            case "min": Ui.ShowWindow(hwnd, 6); break;
            case "size": Ui.SetWindowPos(hwnd, IntPtr.Zero, 0, 0, int.Parse(p[1]), int.Parse(p[2]), 0x0002 | 0x0004 | 0x0010); break;
            case "pos": Ui.SetWindowPos(hwnd, IntPtr.Zero, int.Parse(p[1]), int.Parse(p[2]), 0, 0, 0x0001 | 0x0004 | 0x0010); break;
            case "close": Ui.PostMessage(hwnd, 0x0010, IntPtr.Zero, IntPtr.Zero); break;
        }
        Thread.Sleep(400);
        Ui.GetWindowRectPublic(hwnd, out var l, out var t, out var r, out var b);
        return $"[{l},{t} {r - l}x{b - t}] dpi={Ui.GetDpiForWindow(hwnd)}";
    }

    /// <summary>D1V, d1vd and every descendant: pid, parent, private bytes, handles, threads.</summary>
    public static string ProcessReport()
    {
        var parents = ParentMap();
        var roots = Process.GetProcesses().Where(p => p.ProcessName is "D1V" or "d1vd").Select(p => p.Id).ToHashSet();
        var all = new HashSet<int>(roots);
        bool added;
        do
        {
            added = false;
            foreach (var (pid, parent) in parents)
                if (all.Contains(parent) && all.Add(pid)) added = true;
        } while (added);
        var sb = new StringBuilder();
        foreach (var pid in all.OrderBy(x => x))
        {
            try
            {
                using var p = Process.GetProcessById(pid);
                sb.Append($"\n   {p.ProcessName} pid={pid} parent={parents.GetValueOrDefault(pid)} private={p.PrivateMemorySize64 / 1024 / 1024}MB handles={p.HandleCount} threads={p.Threads.Count}");
            }
            catch (Exception) { }
        }
        return sb.Length == 0 ? "(none)" : sb.ToString();
    }

    private static Dictionary<int, int> ParentMap()
    {
        var map = new Dictionary<int, int>();
        var snapshot = Ui.CreateToolhelp32Snapshot(2, 0);
        var entry = new Ui.PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf<Ui.PROCESSENTRY32>() };
        if (Ui.Process32First(snapshot, ref entry))
            do map[(int)entry.th32ProcessID] = (int)entry.th32ParentProcessID;
            while (Ui.Process32Next(snapshot, ref entry));
        Ui.CloseHandle(snapshot);
        return map;
    }
}

/// <summary>A real OLE drag of files, started in this process and released by SendInput over a point.</summary>
public static class DragDropFiles
{
    public static string Drag(string[] paths, int x, int y)
    {
        string result = "";
        var thread = new Thread(() =>
        {
            using var form = new System.Windows.Forms.Form { ShowInTaskbar = false, FormBorderStyle = System.Windows.Forms.FormBorderStyle.None, Size = new Size(40, 40), TopMost = true };
            Ui.GetCursor(out var startX, out var startY);
            form.StartPosition = System.Windows.Forms.FormStartPosition.Manual;
            form.Location = new Point(Math.Max(0, x - 400), Math.Max(0, y - 200));
            form.Shown += (_, _) =>
            {
                var data = new System.Windows.Forms.DataObject(System.Windows.Forms.DataFormats.FileDrop, paths);
                // The mouse goes down on the form, moves to the target and lets go, while DoDragDrop runs its loop.
                var fx = form.Left + 20;
                var fy = form.Top + 20;
                Ui.MoveTo(fx, fy);
                Ui.MouseButton(down: true);
                var mover = new Thread(() =>
                {
                    Thread.Sleep(300);
                    for (var i = 1; i <= 30; i++)
                    {
                        Ui.MoveTo(fx + (x - fx) * i / 30, fy + (y - fy) * i / 30);
                        Thread.Sleep(30);
                    }
                    Thread.Sleep(600);
                    Ui.MoveTo(x + 1, y + 1);
                    Thread.Sleep(300);
                    Ui.MouseButton(down: false);
                });
                mover.Start();
                var effect = form.DoDragDrop(data, System.Windows.Forms.DragDropEffects.Copy | System.Windows.Forms.DragDropEffects.Link);
                mover.Join();
                result = "effect=" + effect;
                form.Close();
            };
            System.Windows.Forms.Application.Run(form);
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        if (!thread.Join(TimeSpan.FromSeconds(30))) return "timed out";
        return result;
    }
}
