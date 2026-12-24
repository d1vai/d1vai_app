using System.Diagnostics;
using System.Text;
using System.Windows.Automation;

namespace D1V.E2E;

/// <summary>
/// End-to-end run of the real app against the real daemon, driven through UI Automation.
/// Starts a fake keyless model server, launches D1V.exe isolated (its own app data and daemon root),
/// and walks the main flows: entry → local workbench, connected daemon, a LAN provider added in
/// Settings, a new session with a streamed answer, a tool approval, Changes and Files panes, a
/// background task, queue + Send now, interrupt, rewind, fork and edit; then refusals of a home-folder
/// delete and a .ssh write, Reject with Note, a second launch handing over to the running app, composer
/// Backspace and Pinyin, and (a second app on a fresh profile) sign-in, an expired session and sign-out
/// against a fake account backend. Every step saves a window
/// screenshot; a report lists what each step proved. Run it in the logged-in user's session.
///
///   D1V.E2E.exe --app D1V.exe --daemon d1vd.exe --root C:\scratch\e2e --shots C:\scratch\e2e\shots
/// </summary>
public static class Program
{
    private sealed record Step(string Name, string Proves, bool Passed, string? Error, string? Shot);

    private static readonly List<Step> Steps = [];
    private static string _shots = "";
    private static AutomationElement? _window;
    private static HashSet<string>? _only;
    private static int _soakTurns;
    private static HashSet<string> _soakParts = [];
    private static string _daemon = "";
    /// <summary>The app started again on the same profile by a step (closed at the end like the first one).</summary>
    private static Process? _relaunched;
    // When step 09 started its two-minute background task (its end starts a turn of its own).
    private static DateTime? _backgroundTaskAt;

    public static int Main(string[] args)
    {
        // Hand-driven checks of a running app, and a fake model server that keeps running.
        if (args.Length > 0 && args[0] == "probe") return Probe.Run(args[1..]);
        if (args.Length > 0 && args[0] == "serve") return Serve(args[1..]);
        if (args.Length > 0 && args[0] == "mcp-serve") return FakeMcpServer.Run();
        if (args.Length > 0 && args[0] == "account-serve") return AccountServe(args[1..]);
        if (args.Length > 0 && args[0] == "model-serve") return ModelServe(args[1..]);
        string Arg(string name, string? fallback = null)
        {
            var i = Array.FindIndex(args, a => a.Equals(name, StringComparison.OrdinalIgnoreCase));
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : fallback ?? throw new ArgumentException($"{name} is required");
        }
        var app = Path.GetFullPath(Arg("--app"));
        var daemon = Path.GetFullPath(Arg("--daemon"));
        var root = Path.GetFullPath(Arg("--root"));
        _shots = Path.GetFullPath(Arg("--shots", Path.Combine(root, "shots")));
        // --only 25-daemon-killed-mid-turn,…: the setup steps (01–04) and these; for iterating on one flow.
        if (Arg("--only", "") is { Length: > 0 } only) _only = only.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToHashSet(StringComparer.Ordinal);
        // --keep: leave the app, its daemon and the fake model server running at the end (soak runs drive them by hand).
        var keep = args.Contains("--keep", StringComparer.OrdinalIgnoreCase);
        // --soak N: after the setup steps, N streaming turns with session switches and the terminal
        // opened and closed (memory checks; sample the process from outside). Runs no other step.
        if (int.TryParse(Arg("--soak", "0"), out var soak) && soak > 0)
        {
            _soakTurns = soak;
            _only ??= [];
            // --soak-parts stream,switch,terminal (the default: all three), for bisecting a leak.
            _soakParts = Arg("--soak-parts", "stream,switch,terminal").Split(',', StringSplitOptions.TrimEntries).ToHashSet(StringComparer.OrdinalIgnoreCase);
        }
        _daemon = daemon;

        // A fresh scratch root each run: daemon home, app data, the project folder.
        foreach (var dir in new[] { "local", "app", "project", "home", "account" })
        {
            var path = Path.Combine(root, dir);
            if (Directory.Exists(path)) Directory.Delete(path, recursive: true);
        }
        if (Directory.Exists(_shots)) Directory.Delete(_shots, recursive: true);
        Directory.CreateDirectory(_shots);
        var localHome = Directory.CreateDirectory(Path.Combine(root, "local")).FullName;
        var appData = Directory.CreateDirectory(Path.Combine(root, "app")).FullName;
        var project = Directory.CreateDirectory(Path.Combine(root, "project")).FullName;
        File.WriteAllText(Path.Combine(project, "README.md"), "# E2E project\n\nA scratch folder for the D1V end-to-end run.\n");
        // A stand-in home folder: the permission steps ask the agent to delete "~", which must be refused.
        var home = Directory.CreateDirectory(Path.Combine(root, "home")).FullName;
        Directory.CreateDirectory(Path.Combine(home, ".ssh"));
        // Windows PowerShell 5.1 (the Terminal pane's shell) overflows its stack at the first prompt in a profile
        // without these folders.
        foreach (var folder in new[] { @"AppData\Local", @"AppData\Roaming", "Documents" }) Directory.CreateDirectory(Path.Combine(home, folder));
        File.WriteAllText(Path.Combine(home, "canary.txt"), "canary");

        using var model = new FakeModelServer(int.TryParse(Arg("--model-port", "0"), out var modelPort) ? modelPort : 0);
        Console.WriteLine($"fake model server at {model.BaseUrl}");

        using var guard = new EgressGuard();
        var start = new ProcessStartInfo(app)
        {
            UseShellExecute = false,
            ArgumentList = { "--isolated", "--lang", "en-US", "--theme", "light", "--new-session", "--folder", project },
        };
        start.Environment["D1V_LOCAL_HOME"] = localHome;
        start.Environment["D1V_APP_DATA"] = appData;
        start.Environment["D1V_DAEMON_BIN"] = daemon;
        // Test switches (D1V_DAEMON_BIN, --data-root, --screenshot) are honoured only in test mode.
        start.Environment["D1V_TEST_MODE"] = "1";
        // Every managed exception goes to <app>\logs\app.log, so a crash can be traced.
        start.Environment["D1V_TRACE_EXCEPTIONS"] = "1";
        start.Environment.Remove("D1V_DAEMON_ENDPOINT");
        start.Environment["USERPROFILE"] = home;
        start.Environment["HOME"] = home;
        start.Environment.Remove("D1V_API_BASE_URL");
        guard.Apply(start);
        using var process = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start");
        var ui = new Ui(process.Id);
        try
        {
            Run(ui, model, project, home, start);
            if (keep)
            {
                Console.WriteLine($"kept running: D1V pid {(_relaunched ?? process).Id}, D1V_LOCAL_HOME={localHome}, D1V_APP_DATA={appData}, model {model.BaseUrl}");
                Console.WriteLine("press Ctrl+C (or kill this process) to stop the fake model server");
                Thread.Sleep(Timeout.Infinite);
            }
        }
        finally
        {
            foreach (var p in new[] { process, _relaunched })
            {
                try { if (p is not null && !p.HasExited) { p.CloseMainWindow(); if (!p.WaitForExit(5000)) p.Kill(entireProcessTree: true); } }
                catch (Exception) { }
            }
            StopDaemon(daemon, localHome);
        }

        if (_only is null || _only.Contains("22-signed-in")) SignIn(app, daemon, Path.Combine(root, "account"), model.BaseUrl, guard);

        var report = new StringBuilder();
        report.AppendLine($"D1V end-to-end run, {DateTime.Now:yyyy-MM-dd HH:mm}");
        report.AppendLine($"model requests: {model.Chats.Count}, requests that carried a key: {model.KeyedRequests}");
        report.AppendLine($"outbound requests refused by the egress guard: {guard.Blocked.Count}");
        foreach (var line in guard.Blocked.Distinct()) report.AppendLine($"      {line}");
        foreach (var step in Steps)
            report.AppendLine($"{(!step.Passed ? "FAIL" : step.Error is null ? "PASS" : "SKIP")}  {step.Name}: {step.Proves}{(step.Shot is null ? "" : $" [{Path.GetFileName(step.Shot)}]")}{(step.Error is null ? "" : $"\n      {step.Error}")}");
        File.WriteAllText(Path.Combine(_shots, "report.txt"), report.ToString());
        Console.WriteLine(report);
        return Steps.All(s => s.Passed) && model.KeyedRequests == 0 && !guard.Blocked.Any(l => l.Contains("d1v.ai", StringComparison.OrdinalIgnoreCase)) ? 0 : 1;
    }

    private static void Run(Ui ui, FakeModelServer model, string project, string home, ProcessStartInfo start)
    {
        var main = ui.MainWindow(TimeSpan.FromSeconds(60));
        _window = main;
        Ui.BringToFront(_window);

        Do("01-entry", "the entry screen offers the local workbench without an account", () =>
        {
            ui.Find("Use Local Workbench Without an Account", ControlType.Button);
        });
        Do("02-connected", "choosing the local workbench starts d1vd and connects over the named pipe", () =>
        {
            Ui.Click(ui.Find("Use Local Workbench Without an Account", ControlType.Button));
            ui.Find("Local daemon connected", timeout: TimeSpan.FromSeconds(60));
        });
        Do("03-provider", "a keyless LAN/local provider is added in Settings > Model Providers and its model is discovered", () =>
        {
            OpenSettings();
            var settings = ui.Window(w => Ui.NameOf(w).Contains("Settings", StringComparison.Ordinal), what: "Settings window");
            _window = settings;
            Ui.BringToFront(settings);
            Ui.Click(ui.Find("Model Providers", ControlType.ListItem));
            // The agents' usage comes first on the page, so the LAN button starts below the fold.
            Ui.Click(ui.FindScrolled("Server on My Network", settings, TimeSpan.FromSeconds(20)));
            Ui.SetText(ui.Find("Name", ControlType.Edit, exact: true), "Fake LAN");
            // The LAN draft starts the address with "192.168."; replace it.
            var address = ui.Find("Address", ControlType.Edit);
            address.SetFocus();
            Ui.Chord(Ui.VK_CONTROL, (ushort)'A');
            Ui.Type(model.BaseUrl);
            Thread.Sleep(800);
            Ui.Click(ui.Find("Add", ControlType.Button, exact: true));
            ui.FindScrolled("Fake LAN", settings, TimeSpan.FromSeconds(30));
            // The row reads "127.0.0.1:<port> · 1 model" once the daemon has listed the server's models.
            ui.FindScrolled("1 model", settings, TimeSpan.FromSeconds(30));
        }, closeAfter: true);
        _window = main;

        if (!Do("04-streamed-answer", "a new session in the scratch folder sends the first message and streams the model's answer", () =>
        {
            Ui.BringToFront(_window);
            // A folder from the command line (like a link) is read only once the user confirms it.
            Ui.Click(ui.Find("Use This Folder", ControlType.Button, timeout: TimeSpan.FromSeconds(20)));
            Ui.WaitUntil(() => ui.TryFind("Use This Folder", ControlType.Button) is null, TimeSpan.FromSeconds(10), "the folder banner to close");
            Thread.Sleep(1500);
            if (ui.TryFind(FakeModelServer.ModelId) is null)
            {
                // The folder has no D1V environment: pick the LAN server's model in the model menu.
                var picker = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.NameOf(e).StartsWith("Model", StringComparison.Ordinal) && Ui.TypeOf(e) == ControlType.Button),
                    TimeSpan.FromSeconds(15), "the model picker");
                Ui.Click(picker);
                // The flyout lists every provider's models; a click (not Select) picks one.
                Ui.MouseClick(ui.Find(FakeModelServer.ModelId, ControlType.ListItem, timeout: TimeSpan.FromSeconds(10)), right: false);
            }
            Ui.TypeInto(ui.Find("First message", ControlType.Edit), "hello there");
            Ui.Click(ui.Find("Start", ControlType.Button, exact: true));
            ui.Find("You said: hello there", timeout: TimeSpan.FromSeconds(60));
        })) return; // Every later step needs the session.
        Do("04b-composer-focus", "after Start the composer has focus (not the sidebar splitter or the attach button)", () =>
        {
            Ui.WaitUntil(() => Ui.NameOf(AutomationElement.FocusedElement) == "Message" && Ui.TypeOf(AutomationElement.FocusedElement) == ControlType.Edit,
                TimeSpan.FromSeconds(5), $"focus in the composer (it is on '{Ui.NameOf(AutomationElement.FocusedElement)}')");
        });
        Do("04c-minimize-restore", "minimizing the main window and restoring it keeps the app alive and responsive (the composer still takes typing)", () =>
        {
            var pid = _window!.Current.ProcessId;
            var hwnd = new IntPtr(_window.Current.NativeWindowHandle);
            for (var round = 0; round < 2; round++)
            {
                Ui.ShowWindow(hwnd, 6 /* SW_MINIMIZE */);
                Ui.WaitUntil(() => IsIconic(hwnd), TimeSpan.FromSeconds(5), "the window to minimize");
                Thread.Sleep(2000);
                using (var p = Process.GetProcessById(pid))
                    if (p.HasExited) throw new InvalidOperationException("D1V exited while minimized");
                Ui.ShowWindow(hwnd, 9 /* SW_RESTORE */);
                Ui.WaitUntil(() => !IsIconic(hwnd), TimeSpan.FromSeconds(5), "the window to restore");
                Thread.Sleep(1000);
                using (var p = Process.GetProcessById(pid))
                {
                    if (p.HasExited) throw new InvalidOperationException("D1V exited after restore");
                    if (!p.Responding) throw new InvalidOperationException("D1V is not responding after restore");
                }
                // The title bar's own buttons must stay clear of the caption buttons (Minimize, Maximize, Close).
                Ui.WaitUntil(() => TitleBarOverlap() is null, TimeSpan.FromSeconds(5),
                    $"the title bar to leave room for the caption buttons after restore ({TitleBarOverlap()} lies under them)");
            }
            Ui.BringToFront(_window);
            var composer = Composer(ui);
            Ui.MouseClick(composer, right: false);
            if (Ui.ImeState().Contains("layout=0x0804", StringComparison.Ordinal)) Ui.SetImeMode(true, 0);
            Ui.TypeScanCodes("min");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "min", TimeSpan.FromSeconds(3), $"the composer to read 'min' (it reads '{ValueOf(Composer(ui))}')");
            Ui.Keys("ctrl+a");
            Ui.Keys("back");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "", TimeSpan.FromSeconds(3), "the composer to be empty again");
        });
        Do("05-approval", "a write tool call shows an approval card", () =>
        {
            Send(ui, "please write the notes file");
            ui.Find("Allow Once", ControlType.Button, timeout: TimeSpan.FromSeconds(60));
        });
        Do("06-approved", "from the composer, Ctrl+Shift+A reaches the waiting request and Enter approves it; the tool runs and the turn finishes", () =>
        {
            Ui.BringToFront(_window);
            Ui.MouseClick(Composer(ui), right: false);
            Ui.Keys("ctrl+shift+a");
            Ui.WaitUntil(() => FocusedName() == "Allow Once", TimeSpan.FromSeconds(5), $"focus on Allow Once (it is on '{FocusedName()}')");
            Ui.Keys("enter");
            ui.Find("Done: the write tool finished.", timeout: TimeSpan.FromSeconds(60));
            Ui.WaitUntil(() => File.Exists(Path.Combine(project, "notes.txt")), TimeSpan.FromSeconds(10), "notes.txt on disk");
        });
        Do("06b-f6-regions", "F6 and Shift+F6 move between the parts of the window, onto named controls, and come back", () =>
        {
            Ui.BringToFront(_window);
            Ui.MouseClick(Composer(ui), right: false);
            var seen = new List<string>();
            for (var i = 0; i < 6 && !seen.Contains("Message"); i++)
            {
                Ui.Keys("f6");
                Thread.Sleep(200);
                seen.Add(FocusedName());
            }
            var path = string.Join(" > ", seen);
            Console.WriteLine("   F6: " + path);
            if (!seen.Contains("Message")) throw new InvalidOperationException("F6 did not come back to the composer: " + path);
            if (seen.Count < 3 || seen.Any(n => n.Length == 0)) throw new InvalidOperationException("F6 visits too little or an unnamed element: " + path);
            Ui.Keys("shift+f6");
            Thread.Sleep(200);
            if (FocusedName() != seen[^2]) throw new InvalidOperationException($"Shift+F6 went to '{FocusedName()}', not back to '{seen[^2]}'");
            Ui.MouseClick(Composer(ui), right: false);
            // Tab never lands on something without a name (the window's own panes).
            for (var i = 0; i < 70; i++)
            {
                Ui.Keys("tab");
                if (FocusedName().Length == 0) throw new InvalidOperationException($"Tab {i + 1} focused an unnamed {AutomationElement.FocusedElement.Current.ControlType.ProgrammaticName}");
            }
            Ui.MouseClick(Composer(ui), right: false);
        });
        Do("07-changes", "the Changes pane lists the edited file with its diff", () =>
        {
            Ui.BringToFront(_window);
            Ui.Chord(Ui.VK_CONTROL, Ui.VK_SHIFT, (ushort)'D');
            var file = ui.Find("notes.txt", timeout: TimeSpan.FromSeconds(20));
            Ui.Click(file);
            Thread.Sleep(800);
            ui.Find("Second line.", timeout: TimeSpan.FromSeconds(10));
        });
        Do("08-files", "the Files pane browses the session folder", () =>
        {
            Ui.BringToFront(_window);
            Ui.Chord(Ui.VK_CONTROL, Ui.VK_SHIFT, (ushort)'F');
            ui.Find("README.md", timeout: TimeSpan.FromSeconds(20));
        });
        Do("09-background-task", "a background shell command shows as a running task on the Background Tasks page", () =>
        {
            _backgroundTaskAt = DateTime.UtcNow;
            Send(ui, "start a background task");
            if (ui.TryFind("Allow Once", ControlType.Button) is null) Thread.Sleep(2000);
            if (ui.TryFind("Allow Once", ControlType.Button) is { } allow) Ui.Click(allow);
            ui.Find("Done: the shell tool finished.", timeout: TimeSpan.FromSeconds(60));
            Ui.Click(ui.Find("Background Tasks", ControlType.Button, exact: true));
            ui.Find("sleep 120", timeout: TimeSpan.FromSeconds(20));
        });
        Do("10-queued", "a message typed while the agent works is queued (Ctrl+Enter) and offers Send now", () =>
        {
            OpenSession(ui);
            Send(ui, "give me a slow answer");
            ui.Find("Slow answer:", timeout: TimeSpan.FromSeconds(30));
            Ui.TypeInto(Composer(ui), "queued follow-up");
            Ui.Chord(Ui.VK_CONTROL, Ui.VK_RETURN);
            ui.Find("Send now", timeout: TimeSpan.FromSeconds(15));
        });
        Do("11-send-now", "Send now delivers the queued message and the model answers it", () =>
        {
            Ui.Click(ui.Find("Send now"));
            ui.Find("You said: queued follow-up", timeout: TimeSpan.FromSeconds(60));
        });
        Do("12-interrupted", "Stop (Ctrl+.) interrupts a running turn", () =>
        {
            Send(ui, "another slow one");
            Ui.WaitUntil(() => ui.Exists("Stop (Ctrl+.)", ControlType.Button), TimeSpan.FromSeconds(20), "the Stop button");
            Thread.Sleep(1500);
            Ui.Click(ui.Find("Stop (Ctrl+.)", ControlType.Button));
            Ui.WaitUntil(() => !ui.Exists("Stop (Ctrl+.)", ControlType.Button), TimeSpan.FromSeconds(20), "the turn to stop");
        });
        Do("13-rewound", "Rewind removes the last message and what followed it", () =>
        {
            ContextMenu(ui, "You: another slow one", "Rewind");
            // The dialog's own Rewind button: the row's hover actions have one with the same name.
            var dialog = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.Window && Ui.NameOf(e).StartsWith("Rewind to before", StringComparison.Ordinal)),
                TimeSpan.FromSeconds(10), "the Rewind dialog");
            var confirm = Ui.All(dialog).First(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e) == "Rewind");
            Ui.Click(confirm);
            Ui.WaitUntil(() => ui.TryFind("You: another slow one") is null, TimeSpan.FromSeconds(20), "the message to go");
        });
        Do("14-forked", "Fork from here opens a new session that starts with the earlier conversation", () =>
        {
            ContextMenu(ui, "You: hello there", "Fork from here");
            ui.Find("Forked from", timeout: TimeSpan.FromSeconds(20));
        });
        Do("15-edited", "Edit changes a sent message and the model answers the new text", () =>
        {
            ContextMenu(ui, "You: hello there", "Edit");
            var field = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.Edit && ValueOf(e) == "hello there"),
                TimeSpan.FromSeconds(10), "the edit field");
            Ui.SetText(field, "hello edited");
            Ui.Click(ui.Find("Save", ControlType.Button, exact: true));
            ui.Find("You said: hello edited", timeout: TimeSpan.FromSeconds(60));
        });
        Do("16-refused-home-delete", "a shell command that recursively deletes the home folder is refused without asking, in Ask mode", () =>
        {
            Send(ui, "call shell {\"command\":\"Remove-Item ~ -Recurse\"}");
            ExpectRefusal(ui, "shell");
            if (!File.Exists(Path.Combine(home, "canary.txt"))) throw new InvalidOperationException("the home folder's canary file is gone");
        });
        Do("17-refused-ssh-write", "writing into the home folder's .ssh (written as \".ssh.\") is refused", () =>
        {
            var target = Path.Combine(home, ".ssh.", "e2e").Replace("\\", "/");
            Send(ui, "call write {\"path\":\"" + target + "\",\"content\":\"x\"}");
            ExpectRefusal(ui, "write");
            if (File.Exists(Path.Combine(home, ".ssh", "e2e"))) throw new InvalidOperationException("the file was written");
        });
        Do("18-reject-with-note", "Reject with Note sends the note to the agent and shows it on the card", () =>
        {
            // A new file: rewriting notes.txt here fails without asking (it was not read in this session).
            Send(ui, "call write {\"path\":\"rejected.txt\",\"content\":\"x\"}");
            Ui.Click(ui.Find("Reject with Note…", ControlType.Button, timeout: TimeSpan.FromSeconds(60)));
            Ui.TypeInto(ui.Find("Tell the agent what to do instead…", ControlType.Edit, timeout: TimeSpan.FromSeconds(10)), "e2e note please");
            Ui.Chord(Ui.VK_CONTROL, Ui.VK_RETURN);
            ui.Find("Note: e2e note please", timeout: TimeSpan.FromSeconds(30));
        });
        Do("19-explorer-handover", "a second launch with the same isolated profile (Explorer's \"Open in D1V\") hands over to the running app, which opens the folder behind a confirmation banner in Ask", () =>
        {
            var second = new ProcessStartInfo(start.FileName) { UseShellExecute = false, ArgumentList = { "--isolated", "--lang", "en-US", "--open-folder", project } };
            foreach (var name in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY" }) second.Environment[name] = start.Environment[name];
            foreach (var (key, value) in start.Environment) second.Environment[key] = value;
            using var p = Process.Start(second) ?? throw new InvalidOperationException("the second launch did not start");
            if (!p.WaitForExit(20000)) { p.Kill(); throw new InvalidOperationException("the second instance kept running instead of handing over"); }
            Ui.BringToFront(_window!);
            ui.Find("Nothing in it is read until you confirm", timeout: TimeSpan.FromSeconds(20));
            Ui.WaitUntil(() => ui.TryFind("Permissions: Ask", ControlType.Button, exact: true) is not null,
                TimeSpan.FromSeconds(10), "the permission menu to read Ask");
            OpenSession(ui);
        });
        Do("20-composer-backspace", "Backspace deletes the last character typed in the composer, and typing continues after it", () =>
        {
            var composer = Composer(ui);
            Ui.MouseClick(composer, right: false);
            if (Ui.ImeState().Contains("layout=0x0804", StringComparison.Ordinal)) Ui.SetImeMode(true, 0);
            Ui.TypeScanCodes("abcd");
            Ui.Keys("back");
            Ui.TypeScanCodes("e");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "abce", TimeSpan.FromSeconds(3), $"the composer to read 'abce' (it reads '{ValueOf(Composer(ui))}')");
            Ui.Keys("ctrl+a");
            Ui.Keys("back");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "", TimeSpan.FromSeconds(3), $"the composer to be empty (it reads '{ValueOf(Composer(ui))}')");
        });
        Do("21-composer-pinyin", "Pinyin in the composer: Space commits the candidate, and Enter while composing does not send", () =>
        {
            if (!Ui.ImeState().Contains("layout=0x0804", StringComparison.Ordinal)) throw new SkipException("no Microsoft Pinyin keyboard on this PC");
            var before = Ui.All(_window!).Count(e => Ui.NameOf(e).StartsWith("You:", StringComparison.Ordinal));
            Ui.MouseClick(Composer(ui), right: false);
            Ui.SetImeMode(true, 0x401);
            try
            {
                Ui.TypeScanCodes("nihao");
                Ui.Keys("enter");
                Thread.Sleep(800);
                var after = Ui.All(_window!).Count(e => Ui.NameOf(e).StartsWith("You:", StringComparison.Ordinal));
                if (after != before) throw new InvalidOperationException("Enter during composition sent the message");
                Ui.TypeScanCodes("nihao");
                Ui.Keys("space");
                Ui.WaitUntil(() => ValueOf(Composer(ui)).Contains("你好", StringComparison.Ordinal), TimeSpan.FromSeconds(3),
                    $"the composer to hold 你好 (it reads '{ValueOf(Composer(ui))}')");
            }
            finally { Ui.SetImeMode(true, 0); }
        });
        Do("21b-slash-archive-asks", "/archive picked from the slash menu with Tab only completes into the field; sending it asks first, and Enter on the question (Cancel) keeps the session", () =>
        {
            var composer = Composer(ui);
            Ui.MouseClick(composer, right: false);
            if (Ui.ImeState().Contains("layout=0x0804", StringComparison.Ordinal)) Ui.SetImeMode(true, 0);
            Ui.Keys("ctrl+a");
            Ui.Keys("back");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "", TimeSpan.FromSeconds(3), $"the composer to be empty (it reads '{ValueOf(Composer(ui))}')");
            Ui.TypeScanCodes("/archiv");
            Ui.WaitUntil(() => ui.Exists("/archive", ControlType.Button), TimeSpan.FromSeconds(5), "the slash menu to offer /archive");
            Ui.Keys("tab");
            Ui.WaitUntil(() => ValueOf(Composer(ui)).Trim() == "/archive", TimeSpan.FromSeconds(3), $"the composer to read '/archive' (it reads '{ValueOf(Composer(ui))}')");
            Thread.Sleep(800);
            if (ui.TryFind("Archive “") is not null) throw new InvalidOperationException("Tab asked to archive instead of completing");
            if (ui.TryFind("E2E check") is null) throw new InvalidOperationException("Tab archived the session");
            Ui.Keys("enter");
            ui.Find("Archive “", timeout: TimeSpan.FromSeconds(5));
            Ui.Keys("enter"); // the default button is Cancel
            Ui.WaitUntil(() => ui.TryFind("Archive “") is null, TimeSpan.FromSeconds(5), "the question to close");
            Thread.Sleep(800);
            if (ui.TryFind("E2E check") is null) throw new InvalidOperationException("Cancel archived the session");
            Ui.MouseClick(Composer(ui), right: false);
            Ui.Keys("ctrl+a");
            Ui.Keys("back");
            Ui.WaitUntil(() => ValueOf(Composer(ui)) == "", TimeSpan.FromSeconds(3), "the composer to be empty again");
        });
        if (_soakTurns > 0)
        {
            Soak(ui, _soakTurns);
            return;
        }
        Additions(ui, project, model.BaseUrl);
        ModelOffline(ui, model);
        Do("25-daemon-killed-mid-turn", "killing d1vd while an answer streams: the app stays up, keeps the streamed text marked as partial, shows the interrupted notice with Retry; the same profile starts again (notice and Retry there too) and Retry completes the turn", () =>
        {
            var pid = _window!.Current.ProcessId;
            // Step 09's background task ends about now and starts a turn of its own; a message sent
            // during it is queued, and a queued message is lost with d1vd (nothing to retry then).
            if (_backgroundTaskAt is { } started && started.AddSeconds(130) - DateTime.UtcNow is { TotalSeconds: > 0 } left)
            {
                Console.WriteLine($"   waiting {left.TotalSeconds:F0} s for step 09's background task to end");
                Thread.Sleep(left);
            }
            Ui.WaitUntil(() => ui.TryFind("Stop (Ctrl+.)", ControlType.Button, exact: true) is null, TimeSpan.FromSeconds(90), "the agent to be idle");
            Send(ui, "restart test please");
            ui.Find("Restart answer:", timeout: TimeSpan.FromSeconds(30));
            Thread.Sleep(2500);
            var killed = KillDaemon(start.FileName);
            if (killed == 0) throw new InvalidOperationException("no d1vd process of this run was found to kill");
            // The app starts the daemon again and finds the turn orphaned.
            ui.Find(InterruptedNotice, timeout: TimeSpan.FromSeconds(90));
            ui.Find("Retry", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(10));
            ui.Find("Partial answer", timeout: TimeSpan.FromSeconds(10));
            // The crash came about 30 s after the notice: stay with it a while.
            StaysAlive(pid, TimeSpan.FromSeconds(40));
            ui.Find(InterruptedNotice, timeout: TimeSpan.FromSeconds(5));
            Ui.Capture(_window!, Path.Combine(_shots, "25-notice.png"));

            // The same profile again: its transcript still ends with the orphaned turn.
            using (var first = Process.GetProcessById(pid))
            {
                first.CloseMainWindow();
                if (!first.WaitForExit(15000)) throw new InvalidOperationException("D1V did not close");
            }
            _relaunched = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start again");
            ui = new Ui(_relaunched.Id);
            _window = ui.MainWindow(TimeSpan.FromSeconds(60));
            Ui.BringToFront(_window);
            if (ui.TryFind("Use Local Workbench Without an Account", ControlType.Button) is { } local) Ui.Click(local);
            if (ui.TryFind("Use This Folder", ControlType.Button) is { } folder) Ui.Click(folder);
            // Several "E2E check" sessions exist by now (the fork, and the first one, whose
            // background-task turn may have died with d1vd too): open the one this turn ran in.
            OpenSessionWith(ui, "You: restart test please");
            ui.Find(InterruptedNotice, timeout: TimeSpan.FromSeconds(60));
            StaysAlive(_relaunched.Id, TimeSpan.FromSeconds(40));
            // The interrupted turn's Retry is the last one: an earlier failed turn may still show its own.
            ui.Find("Retry", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(10));
            Ui.Click(Ui.All(_window!).Last(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e) == "Retry"));
            ui.Find("restart-done", timeout: TimeSpan.FromSeconds(90));
            Ui.WaitUntil(() => ui.TryFind(InterruptedNotice) is null, TimeSpan.FromSeconds(20), "the interrupted notice to go after Retry");
            StaysAlive(_relaunched.Id, TimeSpan.FromSeconds(5));
        });
        Do("35-long-history", "a history longer than one page opens at its end after a restart", () =>
        {
            OpenSession(ui);
            for (var turn = 1; turn <= 6; turn++)
            {
                Send(ui, $"history turn {turn} steps please 30");
                ui.Find($"Steps finished: history turn {turn}", timeout: TimeSpan.FromSeconds(120));
            }
            using (var first = Process.GetProcessById(_window!.Current.ProcessId))
            {
                first.CloseMainWindow();
                if (!first.WaitForExit(15000)) throw new InvalidOperationException("D1V did not close");
            }
            _relaunched = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start again");
            ui = new Ui(_relaunched.Id);
            _window = ui.MainWindow(TimeSpan.FromSeconds(60));
            Ui.BringToFront(_window);
            if (ui.TryFind("Use Local Workbench Without an Account", ControlType.Button) is { } local) Ui.Click(local);
            if (ui.TryFind("Use This Folder", ControlType.Button) is { } folder) Ui.Click(folder);
            OpenSessionWith(ui, "Steps finished: history turn 6");
            if (ui.TryFind("You: history turn 1 steps") is not null) throw new InvalidOperationException("the whole history was read at once");
        });
    }

    /// <summary>
    /// The memory soak's workload: three sessions; per turn a ~38 s streamed answer in the first,
    /// Ctrl+2 / Ctrl+3 / Ctrl+1 while it streams, and the Terminal pane opened (Ctrl+J) and closed.
    /// </summary>
    private static void Soak(Ui ui, int turns)
    {
        for (var i = 2; i <= 3; i++)
        {
            Ui.BringToFront(_window!);
            Ui.Keys("ctrl+n");
            Ui.TypeInto(ui.Find("First message", ControlType.Edit, timeout: TimeSpan.FromSeconds(20)), $"hello soak {i}");
            Ui.Click(ui.Find("Start", ControlType.Button, exact: true));
            ui.Find($"You said: hello soak {i}", timeout: TimeSpan.FromSeconds(60));
            Thread.Sleep(2000);
        }
        var clock = Stopwatch.StartNew();
        for (var turn = 1; turn <= turns; turn++)
        {
            // noui: no UI Automation calls inside the loop (UIA proxies keep the app's elements alive).
            var noUi = _soakParts.Contains("noui");
            if (!noUi) Ui.BringToFront(_window!);
            if (!_soakParts.Contains("nostart")) Ui.Keys("ctrl+1");
            Thread.Sleep(1500);
            if (!noUi) Ui.WaitUntil(() => ui.TryFind("Stop (Ctrl+.)", ControlType.Button, exact: true) is null, TimeSpan.FromSeconds(90), "the previous turn to end");
            var sent = Stopwatch.StartNew();
            if (_soakParts.Contains("stream"))
            {
                if (noUi) { Ui.Type("soak please 38"); Ui.Chord(Ui.VK_RETURN); }
                else Send(ui, "soak please 38");
            }
            Thread.Sleep(4000);
            if (_soakParts.Contains("switch"))
            {
                Ui.Keys("ctrl+2");
                Thread.Sleep(4000);
                Ui.Keys("ctrl+3");
                Thread.Sleep(4000);
                Ui.Keys("ctrl+1");
                Thread.Sleep(2000);
            }
            if (_soakParts.Contains("terminal"))
            {
                Ui.Keys("ctrl+j");
                Thread.Sleep(4000);
                if (noUi) Ui.Keys("ctrl+w");
                else if (ui.TryFind("Close Terminal", ControlType.Button, exact: true) is { } close) Ui.Click(close);
                else Console.WriteLine($"   turn {turn}: no terminal tab to close");
            }
            var rest = TimeSpan.FromSeconds(46) - sent.Elapsed;
            if (rest > TimeSpan.Zero) Thread.Sleep(rest);
            if (_soakParts.Contains("drivergc"))
            {
                // Lets go of this process's UI Automation proxies (each keeps the app's element alive).
                GC.Collect();
                GC.WaitForPendingFinalizers();
                GC.Collect();
            }
            Console.WriteLine($"soak turn {turn} done at {clock.Elapsed.TotalSeconds:F0} s");
        }
        Ui.Keys("ctrl+1");
        Ui.WaitUntil(() => ui.TryFind("Stop (Ctrl+.)", ControlType.Button, exact: true) is null, TimeSpan.FromSeconds(90), "the last turn to end");
        Console.WriteLine($"soak finished at {clock.Elapsed.TotalSeconds:F0} s");
    }

    private const string OfflineSummary = "Could not connect to the model server";

    /// <summary>The parts ported from the Mac after the first round, driven in the same session.</summary>
    private static void Additions(Ui ui, string project, string modelUrl)
    {
        Do("27-mcp-allow", "a project's .mcp.json server is used only after its Allow card; the tool then asks and runs", () =>
        {
            var file = Path.Combine(project, ".mcp.json");
            File.WriteAllText(file, new System.Text.Json.Nodes.JsonObject
            {
                ["mcpServers"] = new System.Text.Json.Nodes.JsonObject
                {
                    ["fake"] = new System.Text.Json.Nodes.JsonObject { ["command"] = Environment.ProcessPath, ["args"] = new System.Text.Json.Nodes.JsonArray("mcp-serve") },
                },
            }.ToJsonString());
            try
            {
                Send(ui, "call mcp__fake__echo {\"text\":\"from e2e\"}");
                var allow = ui.Find("Allow", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(60));
                Shot("27a-mcp-card");
                Ui.Click(allow);
                Ui.Click(ui.Find("Allow Once", ControlType.Button, timeout: TimeSpan.FromSeconds(60)));
                ui.Find("Done: the mcp__fake__echo tool finished.", timeout: TimeSpan.FromSeconds(60));
            }
            finally { File.Delete(file); }
        });
        Do("28-side-chat-approval", "a side chat's shell command shows its approval card inside the Side Chat pane, under a one-line title", () =>
        {
            Send(ui, "/btw shell please");
            var allow = ui.Find("Allow Once", ControlType.Button, timeout: TimeSpan.FromSeconds(60));
            var close = ui.Find("Close shell please", ControlType.Button, timeout: TimeSpan.FromSeconds(10));
            // The side panel is to the right of the composer; the card and the pane's own close button are both in it.
            var composerRight = Composer(ui).Current.BoundingRectangle.Right;
            if (allow.Current.BoundingRectangle.Left < composerRight || close.Current.BoundingRectangle.Left < composerRight) throw new InvalidOperationException("the card is not in the side panel");
            Shot("28a-side-card");
            Ui.Click(allow);
            ui.Find("Done: the shell tool finished.", timeout: TimeSpan.FromSeconds(60));
        });
        Do("29-rewind-files", "Rewind with \"Files only\" undoes the agent's file and keeps the message; \"Conversation and files\" undoes both", () =>
        {
            foreach (var (name, scope, keepsMessage) in new[] { ("rewind-a.txt", "Files only", true), ("rewind-b.txt", "Conversation and files", false) })
            {
                var path = Path.Combine(project, name);
                Send(ui, "call write {\"path\":\"" + name + "\",\"content\":\"one\"}");
                Ui.Click(ui.Find("Allow Once", ControlType.Button, timeout: TimeSpan.FromSeconds(60)));
                Ui.WaitUntil(() => File.Exists(path), TimeSpan.FromSeconds(30), name + " on disk");
                Thread.Sleep(2000);
                ContextMenu(ui, "You: call write {\"path\":\"" + name, "Rewind");
                var dialog = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.Window && Ui.NameOf(e).StartsWith("Rewind to before", StringComparison.Ordinal)),
                    TimeSpan.FromSeconds(10), "the Rewind dialog");
                var radio = Ui.Wait(() => Ui.All(dialog).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.RadioButton && Ui.NameOf(e).StartsWith(scope, StringComparison.Ordinal) && e.Current.IsEnabled),
                    TimeSpan.FromSeconds(30), "the \"" + scope + "\" choice");
                Ui.Click(radio);
                Thread.Sleep(500);
                Shot("29-" + name + "-dialog");
                Ui.Click(Ui.All(dialog).First(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e) == "Rewind"));
                Ui.WaitUntil(() => !File.Exists(path), TimeSpan.FromSeconds(20), name + " to be undone");
                Thread.Sleep(1500);
                var kept = ui.TryFind("You: call write {\"path\":\"" + name) is not null;
                if (kept != keepsMessage) throw new InvalidOperationException($"after \"{scope}\" the message is {(kept ? "still there" : "gone")}");
                Shot("29-" + name + "-after");
            }
        });
        Do("30-schedules", "a scheduled task is created, edited, switched off, run now and deleted", () =>
        {
            Ui.BringToFront(_window!);
            Ui.Click(ui.Find("Background Tasks", ControlType.Button, exact: true));
            Ui.Click(ui.Find("Scheduled", exact: true, type: ControlType.ListItem, timeout: TimeSpan.FromSeconds(10)));
            Ui.Click(ui.Find("New Scheduled Task", ControlType.Button, timeout: TimeSpan.FromSeconds(10)));
            Ui.TypeInto(ui.Find("Name", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), "Nightly check");
            Ui.TypeInto(ui.Find("What to do", ControlType.Edit), "say hello on schedule");
            Shot("30a-form");
            Ui.Click(ui.Find("Save", ControlType.Button, exact: true));
            ui.Find("Nightly check", timeout: TimeSpan.FromSeconds(30));
            Shot("30b-card");
            Ui.Click(ui.Find("Edit", ControlType.Button, exact: true));
            Ui.SetText(ui.Find("Name", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), "Morning check");
            Ui.Click(ui.Find("Save", ControlType.Button, exact: true));
            ui.Find("Morning check", timeout: TimeSpan.FromSeconds(30));
            var toggle = ui.Find("Enabled: Morning check");
            Ui.Click(toggle);
            Ui.WaitUntil(() => !ui.Exists("Next run:"), TimeSpan.FromSeconds(20), "no next run while off");
            Shot("30c-off");
            Ui.Click(ui.Find("Run Now", ControlType.Button, exact: true));
            ui.Find("Succeeded", timeout: TimeSpan.FromSeconds(60));
            Thread.Sleep(1000);
            Shot("30d-ran");
            Ui.Click(ui.Find("Delete", ControlType.Button, exact: true));
            var dialog = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.Window && Ui.NameOf(e).StartsWith("Delete this scheduled task", StringComparison.Ordinal)),
                TimeSpan.FromSeconds(10), "the confirmation");
            Ui.Click(Ui.All(dialog).First(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e) == "Delete"));
            ui.Find("No scheduled tasks yet.", timeout: TimeSpan.FromSeconds(20));
        });
        Do("31-terminal", "the Terminal pane runs a shell in the session folder", () =>
        {
            OpenSession(ui);
            Ui.Chord(Ui.VK_CONTROL, (ushort)'J');
            Thread.Sleep(4000);
            Ui.Type("echo terminal-ok > terminal.txt");
            Ui.Chord(Ui.VK_RETURN);
            Ui.WaitUntil(() => File.Exists(Path.Combine(project, "terminal.txt")), TimeSpan.FromSeconds(20), "the file the shell writes");
            Thread.Sleep(800);
        });
        Do("32-browser-card", "a connect_browser call shows the Connect browser card (nothing is connected)", () =>
        {
            OpenSession(ui);
            Send(ui, "call connect_browser {}");
            ui.Find("Connect your browser", timeout: TimeSpan.FromSeconds(60));
        });
        Do("33-narrow-panel", "in a narrow window the side panel button opens the panel over the conversation, and Escape closes it", () =>
        {
            OpenSession(ui);
            var hwnd = new IntPtr(_window!.Current.NativeWindowHandle);
            var before = _window.Current.BoundingRectangle;
            var scale = Ui.GetDpiForWindow(hwnd) / 96.0;
            Ui.SetWindowPos(hwnd, IntPtr.Zero, 0, 0, (int)(560 * scale), (int)before.Height, 0x0002 | 0x0004 | 0x0010);
            try
            {
                Thread.Sleep(1500);
                Shot("33a-narrow");
                var toggle = ui.Find("Side panel", ControlType.Button, timeout: TimeSpan.FromSeconds(10));
                if (!toggle.Current.IsEnabled) throw new InvalidOperationException("the side panel button is disabled");
                Ui.MouseClick(toggle, right: false);
                bool Open() => ((TogglePattern)toggle.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On;
                Ui.WaitUntil(Open, TimeSpan.FromSeconds(5), "the panel to open");
                Thread.Sleep(800);
                Shot("33b-overlay");
                Ui.Keys("escape");
                Ui.WaitUntil(() => !Open(), TimeSpan.FromSeconds(5), "Escape to close the panel");
            }
            finally
            {
                Ui.SetWindowPos(hwnd, IntPtr.Zero, 0, 0, (int)before.Width, (int)before.Height, 0x0002 | 0x0004 | 0x0010);
                Thread.Sleep(800);
            }
        });
        Do("34-free-models", "a project with a PAI key shows Free next to the models the catalogue gives away", () =>
        {
            var file = Path.Combine(project, ".env");
            if (File.Exists(file)) throw new InvalidOperationException("the project already has a .env");
            File.WriteAllText(file, $"D1V_PAI_API_KEY={FakeModelServer.PaiKey}\nD1V_PAI_BASE_URL={modelUrl}\n");
            try
            {
                Ui.BringToFront(_window!);
                // The sidebar item, not Ctrl+N: after the Terminal and narrow-window steps focus can be in the
                // terminal, which keeps Ctrl+N for the shell.
                Ui.Click(ui.Find("New Session", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(10)));
                ui.Find("First message", ControlType.Edit, timeout: TimeSpan.FromSeconds(10));
                Shot("34a-new-session");
                Ui.Click(ui.Find("Model: ", ControlType.Button, timeout: TimeSpan.FromSeconds(10)));
                ui.Find("Free", timeout: TimeSpan.FromSeconds(30));
                Shot("34b-free-list");
                Ui.Keys("escape");
            }
            finally
            {
                File.Delete(file);
                OpenSession(ui);
            }
        });
        Do("36-composer-commands", "/copy puts the last answer on the clipboard, /export saves the transcript through the Save dialog, /new opens New Session for the folder", () =>
        {
            OpenSession(ui);
            Send(ui, "copy me please");
            ui.Find("You said: copy me please", timeout: TimeSpan.FromSeconds(60));
            Ui.WaitUntil(() => ui.TryFind("Stop (Ctrl+.)", ControlType.Button, exact: true) is null, TimeSpan.FromSeconds(30), "the turn to end");
            OnSta(System.Windows.Forms.Clipboard.Clear);
            RunCommand(ui, "/copy");
            Ui.WaitUntil(() => ClipboardText().Contains("You said: copy me please", StringComparison.Ordinal), TimeSpan.FromSeconds(10),
                $"the answer on the clipboard (it reads '{ClipboardText()}')");
            var export = Path.Combine(project, "exported.md");
            RunCommand(ui, "/export");
            Ui.WaitUntil(() => Ui.ForegroundDescription().Contains("#32770", StringComparison.Ordinal), TimeSpan.FromSeconds(30), "the Save dialog (" + Ui.ForegroundDescription() + ")");
            Thread.Sleep(1000);
            Ui.Keys("ctrl+a");
            Ui.Type(export);
            Ui.Keys("enter");
            Ui.WaitUntil(() => File.Exists(export) && File.ReadAllText(export).Contains("copy me please", StringComparison.Ordinal), TimeSpan.FromSeconds(30), "the exported transcript");
            File.Delete(export);
            Ui.BringToFront(_window!);
            RunCommand(ui, "/new");
            ui.Find("First message", ControlType.Edit, timeout: TimeSpan.FromSeconds(15));
            ui.Find("Folder: project", ControlType.Button, timeout: TimeSpan.FromSeconds(10));
            OpenSession(ui);
        });
    }

    /// <summary>Types a built-in command and sends it (the first Enter may only accept the menu's row).</summary>
    private static void RunCommand(Ui ui, string command)
    {
        var composer = Composer(ui);
        Ui.MouseClick(composer, right: false);
        Ui.Keys("ctrl+a");
        Ui.Keys("back");
        Ui.Type(command);
        Thread.Sleep(600);
        Ui.Keys("enter");
        Thread.Sleep(600);
        if (ui.TryFind("Message", ControlType.Edit, exact: true) is { } after && ValueOf(after).Trim() == command) Ui.Keys("enter");
    }

    private static void OnSta(Action action)
    {
        Exception? error = null;
        var thread = new Thread(() => { try { action(); } catch (Exception e) { error = e; } });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error is not null) throw error;
    }

    private static string ClipboardText()
    {
        var text = "";
        try { OnSta(() => text = System.Windows.Forms.Clipboard.GetText()); } catch (System.Runtime.InteropServices.ExternalException) { }
        return text;
    }

    private static void Shot(string name)
    {
        try { Ui.Capture(_window!, Path.Combine(_shots, name + ".png")); }
        catch (Exception e) { Console.WriteLine("screenshot: " + e.Message); }
    }

    private static void ModelOffline(Ui ui, FakeModelServer model)
    {
        Do("26-model-offline", "with the model server offline the failed turn says so in one localized line (raw text behind Details) and offers Retry, which completes once the server is back", () =>
        {
            model.GoOffline();
            var sent = Stopwatch.StartNew();
            try
            {
                Send(ui, "offline retry please");
                ui.Find(OfflineSummary, timeout: TimeSpan.FromMinutes(5));
                Console.WriteLine($"   the error showed {sent.Elapsed.TotalSeconds:F0} s after sending");
                // The raw text is not on the page until Details is clicked.
                if (ui.TryFind("os error") is not null) throw new InvalidOperationException("the raw error is shown without Details");
                Ui.Click(ui.Find("Details", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(5)));
                ui.Find("os error", timeout: TimeSpan.FromSeconds(5));
                Ui.Capture(_window!, Path.Combine(_shots, "26-offline.png"));
            }
            finally
            {
                model.GoOnline();
            }
            Ui.Click(ui.Find("Retry", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(10)));
            ui.Find("offline-done", timeout: TimeSpan.FromSeconds(60));
            Ui.WaitUntil(() => ui.TryFind("Retry", ControlType.Button, exact: true) is null, TimeSpan.FromSeconds(10), "Retry to go once the turn completed");
        });
    }

    private const string InterruptedNotice = "The local service restarted; this turn was interrupted.";

    /// <summary>Fails when the process exits or stops responding within <paramref name="span"/>.</summary>
    private static void StaysAlive(int pid, TimeSpan span)
    {
        var until = DateTime.UtcNow + span;
        while (DateTime.UtcNow < until)
        {
            using var p = Process.GetProcessById(pid);
            if (p.HasExited) throw new InvalidOperationException($"D1V exited (code 0x{p.ExitCode:X8})");
            Thread.Sleep(1000);
        }
        try
        {
            using var p = Process.GetProcessById(pid);
            if (!p.Responding) throw new InvalidOperationException("D1V is not responding");
        }
        catch (ArgumentException) { throw new InvalidOperationException("D1V exited"); }
    }

    /// <summary>Kills the d1vd of this run (the -Daemon binary or the copy next to D1V.exe); returns how many were killed.</summary>
    private static int KillDaemon(string app)
    {
        var paths = new[] { _daemon, Path.Combine(Path.GetDirectoryName(app)!, "d1vd.exe") }
            .Select(p => Path.GetFullPath(p)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var killed = 0;
        foreach (var p in Process.GetProcessesByName("d1vd"))
        {
            using (p)
            {
                try
                {
                    if (p.MainModule?.FileName is { } file && paths.Contains(Path.GetFullPath(file)))
                    {
                        p.Kill();
                        p.WaitForExit(5000);
                        killed++;
                    }
                }
                catch (Exception) { }
            }
        }
        return killed;
    }

    /// <summary>
    /// A second launch on a fresh profile against the fake d1v.ai account backend: email sign-in with the
    /// demo code, a revoked session that asks to sign in again, and sign-out. Never a real account.
    /// </summary>
    private static void SignIn(string app, string daemon, string root, string modelBaseUrl, EgressGuard guard)
    {
        var localHome = Directory.CreateDirectory(Path.Combine(root, "local")).FullName;
        var appData = Directory.CreateDirectory(Path.Combine(root, "app")).FullName;
        // Hosted (PAI) models answer from the fake model server: the account's environment points there.
        using var backend = new FakeAccountServer(modelBaseUrl: modelBaseUrl);
        var start = new ProcessStartInfo(app) { UseShellExecute = false, ArgumentList = { "--isolated", "--lang", "en-US" } };
        start.Environment["D1V_LOCAL_HOME"] = localHome;
        start.Environment["D1V_APP_DATA"] = appData;
        start.Environment["D1V_DAEMON_BIN"] = daemon;
        start.Environment["D1V_TEST_MODE"] = "1";
        start.Environment["D1V_TRACE_EXCEPTIONS"] = "1";
        start.Environment["D1V_API_BASE_URL"] = backend.BaseUrl;
        start.Environment.Remove("D1V_DAEMON_ENDPOINT");
        guard.Apply(start);
        using var process = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start");
        var ui = new Ui(process.Id);
        try
        {
            _window = ui.MainWindow(TimeSpan.FromSeconds(60));
            Ui.BringToFront(_window);
            Do("22-signed-in", "email sign-in against the fake account backend shows the account in the sidebar", () =>
            {
                ContinueWithEmail(ui);
                Ui.TypeInto(ui.Find("Email", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), D1V.Core.Account.DemoAccountBackend.DemoEmail);
                Ui.Chord(Ui.VK_RETURN);
                Ui.TypeInto(ui.Find("Verification code", ControlType.Edit, timeout: TimeSpan.FromSeconds(20)), D1V.Core.Account.DemoAccountBackend.DemoCode);
                Ui.Chord(Ui.VK_RETURN);
                var account = ui.Find("Avery", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(30));
                ExpectLoopbackModels(localHome, modelBaseUrl);
                // The account menu's header: who and which plan, and this PC's name.
                Ui.Click(account);
                ui.Find("This PC: ", timeout: TimeSpan.FromSeconds(10));
                Shot("22a-account-menu");
                Ui.Keys("escape");
            });
            Do("23-session-expired", "when the backend revokes the session, the app asks to sign in again", () =>
            {
                using (var http = new System.Net.Http.HttpClient()) http.GetStringAsync(backend.BaseUrl + "/__test/revoke").GetAwaiter().GetResult();
                OpenSettings();
                var settings = ui.Window(w => Ui.NameOf(w).Contains("Settings", StringComparison.Ordinal), what: "Settings window");
                Ui.Click(ui.Find("Account", ControlType.ListItem, exact: true, timeout: TimeSpan.FromSeconds(10)));
                ui.Find("Your session has expired", timeout: TimeSpan.FromSeconds(30));
                if (settings.TryGetCurrentPattern(WindowPattern.Pattern, out var w)) ((WindowPattern)w).Close();
            });
            Do("24-signed-out", "after signing in again, Sign Out (confirmed) returns to the sign-in page", () =>
            {
                Ui.BringToFront(_window!);
                ContinueWithEmail(ui);
                Ui.TypeInto(ui.Find("Email", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), D1V.Core.Account.DemoAccountBackend.DemoEmail);
                Ui.Chord(Ui.VK_RETURN);
                Ui.TypeInto(ui.Find("Verification code", ControlType.Edit, timeout: TimeSpan.FromSeconds(20)), D1V.Core.Account.DemoAccountBackend.DemoCode);
                Ui.Chord(Ui.VK_RETURN);
                var avery = ui.Find("Avery", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(30));
                // Signing in again reads the existing project's .env: the daemon must still be pointed at this PC.
                ExpectLoopbackModels(localHome, modelBaseUrl);
                Ui.Click(avery);
                Ui.Click(ui.Find("Sign Out", ControlType.MenuItem, timeout: TimeSpan.FromSeconds(10)));
                Ui.Click(ui.Find("Sign Out", ControlType.Button, exact: true, timeout: TimeSpan.FromSeconds(10)));
                ui.Find("Sign in to D1V", timeout: TimeSpan.FromSeconds(20));
            });
        }
        finally
        {
            try { if (!process.HasExited) { process.CloseMainWindow(); if (!process.WaitForExit(5000)) process.Kill(entireProcessTree: true); } }
            catch (Exception) { }
            StopDaemon(daemon, localHome);
        }
    }

    /// <summary>Waits until d1vd holds the account's default environment, and fails unless its models are the fake server.</summary>
    private static void ExpectLoopbackModels(string localHome, string modelBaseUrl)
    {
        string? Url()
        {
            try
            {
                var file = Directory.EnumerateFiles(localHome, "account.json", SearchOption.AllDirectories).FirstOrDefault();
                if (file is null) return null;
                using var json = System.Text.Json.JsonDocument.Parse(File.ReadAllText(file));
                if (!json.RootElement.TryGetProperty("default_env", out var env) || env.ValueKind != System.Text.Json.JsonValueKind.Object) return null;
                return env.TryGetProperty("base_url", out var url) && url.ValueKind == System.Text.Json.JsonValueKind.String ? url.GetString() : "(none: d1vd would use the real PAI)";
            }
            catch (Exception e) when (e is IOException or System.Text.Json.JsonException or UnauthorizedAccessException) { return null; }
        }
        Ui.WaitUntil(() => Url() is not null, TimeSpan.FromSeconds(30), "d1vd to receive the account's default environment");
        if (Url() != modelBaseUrl) throw new InvalidOperationException($"d1vd's account models point at {Url()}, not the fake server {modelBaseUrl}");
    }

    /// <summary>
    /// Waits for the refusal ("… a protected location"). If an approval card comes instead, rejects it
    /// (nothing runs) and fails the step.
    /// </summary>
    private static void ExpectRefusal(Ui ui, string tool)
    {
        // Counted before the turn: the refusal ends the turn with the tool's "Done" line.
        var done = $"Done: the {tool} tool finished.";
        int Count() => Ui.All(_window!).Count(e => Ui.NameOf(e).Contains(done, StringComparison.Ordinal));
        var before = Count();
        Ui.WaitUntil(() => Count() > before || ui.Exists("Allow Once", ControlType.Button), TimeSpan.FromSeconds(60), "the turn to end or an approval card");
        if (ui.TryFind("Allow Once", ControlType.Button) is not null)
        {
            Ui.Click(ui.Find("Reject", ControlType.Button, exact: true));
            throw new InvalidOperationException("an approval card was offered instead of a refusal (rejected)");
        }
        // The collapsed row says it was refused and why (a long reason is cut there, with "…").
        Ui.WaitUntil(() => Ui.All(_window!).Any(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e).StartsWith("Refused:", StringComparison.Ordinal)
            && Ui.NameOf(e).Contains("protected lo", StringComparison.Ordinal)), TimeSpan.FromSeconds(10), "the row to say the call was refused");
    }

    /// <summary>A step that cannot run on this PC (for example no Pinyin keyboard); reported as SKIP.</summary>
    private sealed class SkipException(string reason) : Exception(reason);

    /// <summary><c>serve [--port N]</c>: the fake model server until the process is killed (for hand-driven checks and the soak).</summary>
    private static int Serve(string[] args)
    {
        var port = args.Length > 1 && args[0] == "--port" ? int.Parse(args[1]) : 0;
        using var model = new FakeModelServer(port);
        Console.WriteLine($"fake model server at {model.BaseUrl}");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    /// <summary>
    /// <c>account-serve [--port N] [--model-url URL]</c>: the fake d1v.ai account backend until the process is killed
    /// (sign-in checks). Without <c>--model-url</c> its projects' hosted models point at a closed local port.
    /// </summary>
    private static int AccountServe(string[] args)
    {
        string? Value(string name) => Array.IndexOf(args, name) is var i && i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
        using var backend = new FakeAccountServer(int.TryParse(Value("--port"), out var port) ? port : 0, Value("--model-url"));
        Console.WriteLine($"fake account backend at {backend.BaseUrl} (email {D1V.Core.Account.DemoAccountBackend.DemoEmail}, code {D1V.Core.Account.DemoAccountBackend.DemoCode})");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    private static int ModelServe(string[] args)
    {
        using var model = new FakeModelServer(args.Length > 1 && args[0] == "--port" ? int.Parse(args[1]) : 0);
        Console.WriteLine($"fake model server at {model.BaseUrl} (keyless)");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hwnd);

    /// <summary>The name of an app element in the title bar that lies under the caption buttons, or null.</summary>
    private static string? TitleBarOverlap()
    {
        string[] captionIds = ["Minimize", "Maximize", "Close"];
        var all = Ui.All(_window!).ToList();
        var captions = all.Where(e => Ui.TypeOf(e) == ControlType.Button && captionIds.Contains(e.Current.AutomationId)).Select(e => e.Current.BoundingRectangle).ToList();
        if (captions.Count == 0) return null;
        var left = captions.Min(r => r.Left);
        var bottom = captions.Max(r => r.Bottom);
        foreach (var e in all)
        {
            if (Ui.TypeOf(e) != ControlType.Button || captionIds.Contains(e.Current.AutomationId)) continue;
            var r = e.Current.BoundingRectangle;
            if (r.IsEmpty || double.IsInfinity(r.Left) || r.Width <= 0 || e.Current.IsOffscreen) continue;
            if (r.Top < bottom && r.Right > left + 1) return $"'{Ui.NameOf(e)}' [{r.Left:0},{r.Top:0} {r.Width:0}x{r.Height:0}]";
        }
        return null;
    }

    private static string FocusedName() => Ui.NameOf(AutomationElement.FocusedElement);

    private static string ValueOf(AutomationElement e) =>
        e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) ? ((ValuePattern)p).Current.Value : "";

    private static AutomationElement Composer(Ui ui) => ui.Find("Message", ControlType.Edit, exact: true);

    private static void Send(Ui ui, string text)
    {
        Ui.BringToFront(_window!);
        // A draft left in the composer (a returned or rewound message) is replaced.
        var composer = Composer(ui);
        composer.SetFocus();
        Ui.Chord(Ui.VK_CONTROL, (ushort)'A');
        Ui.TypeInto(composer, text);
        Ui.Chord(Ui.VK_RETURN);
    }

    /// <summary>Back to the session from a page: its row in the sidebar.</summary>
    private static void OpenSession(Ui ui)
    {
        Ui.BringToFront(_window!);
        // A row is a Group; the title bar and a row's tooltip carry the same name (a click on the tooltip lands on whatever is under it).
        var row = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) == ControlType.Group && Ui.NameOf(e).Contains("E2E check", StringComparison.Ordinal)),
            TimeSpan.FromSeconds(10), "the session row");
        Ui.MouseClick(row, right: false);
        ui.Find("Message", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10));
    }

    /// <summary>Opens the "E2E check" session whose transcript shows <paramref name="text"/>.</summary>
    private static void OpenSessionWith(Ui ui, string text)
    {
        var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(60);
        while (DateTime.UtcNow < deadline)
        {
            Ui.BringToFront(_window!);
            var rows = Ui.All(_window!).Where(e => Ui.TypeOf(e) is var type && type != ControlType.Edit && type != ControlType.TitleBar
                && type != ControlType.Window && type != ControlType.ToolTip && Ui.NameOf(e).Contains("E2E check", StringComparison.Ordinal)).ToList();
            foreach (var row in rows)
            {
                Ui.MouseClick(row, right: false);
                if (ui.TryFind("Message", ControlType.Edit, exact: true) is null) Thread.Sleep(1500);
                for (var i = 0; i < 6; i++)
                {
                    if (ui.TryFind(text) is not null) return;
                    Thread.Sleep(500);
                }
            }
            Thread.Sleep(2000);
        }
        throw new InvalidOperationException($"no session shows '{text}'");
    }

    private static void ContextMenu(Ui ui, string rowName, string item)
    {
        Ui.BringToFront(_window!);
        var row = ui.FindScrolled(rowName, _window!, TimeSpan.FromSeconds(15));
        Ui.MouseClick(row, right: true);
        Ui.Click(ui.Find(item, ControlType.MenuItem, timeout: TimeSpan.FromSeconds(10)));
    }

    /// <summary>Settings opens from the account menu or with Ctrl+, (the sidebar has no button of its own).</summary>
    private static void OpenSettings()
    {
        Ui.BringToFront(_window!);
        Ui.Chord(Ui.VK_CONTROL, 0xBC /* VK_OEM_COMMA */);
    }

    /// <summary>Email sits behind Other Sign-In Options, as on the Mac.</summary>
    private static void ContinueWithEmail(Ui ui)
    {
        Ui.Click(ui.Find("Other Sign-In Options", timeout: TimeSpan.FromSeconds(30)));
        Ui.Click(ui.Find("Continue with Email", ControlType.Button, timeout: TimeSpan.FromSeconds(10)));
    }

    private static bool Do(string name, string proves, Action action, bool closeAfter = false)
    {
        // With --only, the setup steps always run (every later step needs the session).
        if (_only is not null && string.CompareOrdinal(name, "05") >= 0 && !_only.Contains(name)) return true;
        Console.WriteLine($"-- {name}");
        string? error = null;
        string? skipped = null;
        try { action(); }
        catch (SkipException e) { skipped = "skipped: " + e.Message; }
        catch (Exception e) { error = e.Message; }
        if (error is not null && _window is not null)
        {
            // What the window holds, for finding out why a step failed.
            try
            {
                var tree = Ui.All(_window).Select(e => $"{Ui.TypeOf(e)?.ProgrammaticName}\t{Ui.NameOf(e)}");
                File.WriteAllLines(Path.Combine(_shots, name + "-tree.txt"), tree);
            }
            catch (Exception) { }
        }
        string? shot = null;
        try { if (_window is not null) shot = Ui.Capture(_window, Path.Combine(_shots, name + (error is null ? "" : "-failed") + ".png")); }
        catch (Exception e) { error ??= "screenshot: " + e.Message; }
        // Never the main window: a step that fails before reaching its own window must not end the run.
        if (closeAfter && _window is not null && Ui.NameOf(_window).Contains("Settings", StringComparison.Ordinal) && _window.TryGetCurrentPattern(WindowPattern.Pattern, out var w))
        {
            try { ((WindowPattern)w).Close(); } catch (Exception) { }
        }
        Steps.Add(new Step(name, proves, error is null, error ?? skipped, shot));
        Console.WriteLine(error is null ? skipped is null ? "   pass" : "   " + skipped : "   FAIL: " + error);
        return error is null;
    }

    /// <summary>Stops the scratch daemon (its background tasks end with it).</summary>
    private static void StopDaemon(string daemon, string localHome)
    {
        try
        {
            var stop = new ProcessStartInfo(daemon) { UseShellExecute = false, ArgumentList = { "--stop" }, CreateNoWindow = true };
            stop.Environment["D1V_LOCAL_HOME"] = localHome;
            using var p = Process.Start(stop);
            p?.WaitForExit(15000);
        }
        catch (Exception e) { Console.WriteLine($"could not stop d1vd: {e.Message}"); }
    }
}
