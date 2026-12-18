using System.Diagnostics;
using System.Text;
using System.Windows.Automation;

namespace D1V.E2E;

/// <summary>
/// End-to-end run of the real app against the real daemon, driven through UI Automation.
/// Starts a fake keyless model server, launches D1V.exe isolated (its own app data and daemon root),
/// and walks the main flows: entry → local workbench, connected daemon, a LAN provider added in
/// Settings, a new session with a streamed answer, a tool approval, Changes and Files panes, a
/// background task, queue + Send now, interrupt, rewind, fork and edit. Every step saves a window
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

    public static int Main(string[] args)
    {
        // Hand-driven checks of a running app, and a fake model server that keeps running.
        if (args.Length > 0 && args[0] == "probe") return Probe.Run(args[1..]);
        if (args.Length > 0 && args[0] == "serve") return Serve(args[1..]);
        if (args.Length > 0 && args[0] == "account-serve") return AccountServe(args[1..]);
        string Arg(string name, string? fallback = null)
        {
            var i = Array.FindIndex(args, a => a.Equals(name, StringComparison.OrdinalIgnoreCase));
            return i >= 0 && i + 1 < args.Length ? args[i + 1] : fallback ?? throw new ArgumentException($"{name} is required");
        }
        var app = Path.GetFullPath(Arg("--app"));
        var daemon = Path.GetFullPath(Arg("--daemon"));
        var root = Path.GetFullPath(Arg("--root"));
        _shots = Path.GetFullPath(Arg("--shots", Path.Combine(root, "shots")));

        // A fresh scratch root each run: daemon home, app data, the project folder.
        foreach (var dir in new[] { "local", "app", "project" })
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

        using var model = new FakeModelServer();
        Console.WriteLine($"fake model server at {model.BaseUrl}");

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
        using var process = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start");
        var ui = new Ui(process.Id);
        try
        {
            Run(ui, model, project);
        }
        finally
        {
            try { if (!process.HasExited) { process.CloseMainWindow(); if (!process.WaitForExit(5000)) process.Kill(entireProcessTree: true); } }
            catch (Exception) { }
            StopDaemon(daemon, localHome);
        }

        var report = new StringBuilder();
        report.AppendLine($"D1V end-to-end run, {DateTime.Now:yyyy-MM-dd HH:mm}");
        report.AppendLine($"model requests: {model.Chats.Count}, requests that carried a key: {model.KeyedRequests}");
        foreach (var step in Steps)
            report.AppendLine($"{(step.Passed ? "PASS" : "FAIL")}  {step.Name}: {step.Proves}{(step.Shot is null ? "" : $" [{Path.GetFileName(step.Shot)}]")}{(step.Error is null ? "" : $"\n      {step.Error}")}");
        File.WriteAllText(Path.Combine(_shots, "report.txt"), report.ToString());
        Console.WriteLine(report);
        return Steps.All(s => s.Passed) && model.KeyedRequests == 0 ? 0 : 1;
    }

    private static void Run(Ui ui, FakeModelServer model, string project)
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
            Ui.Click(ui.Find("Settings", ControlType.Button, exact: true));
            var settings = ui.Window(w => Ui.NameOf(w).Contains("Settings", StringComparison.Ordinal), what: "Settings window");
            _window = settings;
            Ui.BringToFront(settings);
            Ui.Click(ui.Find("Model Providers", ControlType.ListItem));
            Ui.Click(ui.Find("Server on My Network", ControlType.Button));
            Ui.SetText(ui.Find("Name", ControlType.Edit, exact: true), "Fake LAN");
            // The LAN draft starts the address with "192.168."; replace it.
            var address = ui.Find("Address", ControlType.Edit);
            address.SetFocus();
            Ui.Chord(Ui.VK_CONTROL, (ushort)'A');
            Ui.Type(model.BaseUrl);
            Thread.Sleep(800);
            Ui.Click(ui.Find("Add", ControlType.Button, exact: true));
            ui.Find("Fake LAN", ControlType.Text, timeout: TimeSpan.FromSeconds(30));
            // The row reads "127.0.0.1:<port> · 1 model" once the daemon has listed the server's models.
            ui.Find("1 model", timeout: TimeSpan.FromSeconds(30));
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
                var picker = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.NameOf(e) == "Model" && Ui.TypeOf(e) != ControlType.Text),
                    TimeSpan.FromSeconds(15), "the model picker");
                Ui.Click(picker);
                // The menu groups models by provider: open the provider's submenu, then pick the model.
                var group = ui.Find("Fake LAN", ControlType.MenuItem, timeout: TimeSpan.FromSeconds(10));
                if (group.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out var expand)) ((ExpandCollapsePattern)expand).Expand();
                else Ui.Click(group);
                Ui.Click(ui.Find(FakeModelServer.ModelId, ControlType.MenuItem, timeout: TimeSpan.FromSeconds(10)));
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
        Do("05-approval", "a write tool call shows an approval card", () =>
        {
            Send(ui, "please write the notes file");
            ui.Find("Allow Once", ControlType.Button, timeout: TimeSpan.FromSeconds(60));
        });
        Do("06-approved", "approving runs the tool and the turn finishes", () =>
        {
            Ui.Click(ui.Find("Allow Once", ControlType.Button));
            ui.Find("Done: the write tool finished.", timeout: TimeSpan.FromSeconds(60));
            Ui.WaitUntil(() => File.Exists(Path.Combine(project, "notes.txt")), TimeSpan.FromSeconds(10), "notes.txt on disk");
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
    }

    /// <summary><c>serve [--port N]</c>: the fake model server until the process is killed (for hand-driven checks and the soak).</summary>
    private static int Serve(string[] args)
    {
        var port = args.Length > 1 && args[0] == "--port" ? int.Parse(args[1]) : 0;
        using var model = new FakeModelServer(port);
        Console.WriteLine($"fake model server at {model.BaseUrl}");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    /// <summary><c>account-serve [--port N]</c>: the fake d1v.ai account backend until the process is killed (sign-in checks).</summary>
    private static int AccountServe(string[] args)
    {
        var port = args.Length > 1 && args[0] == "--port" ? int.Parse(args[1]) : 0;
        using var backend = new FakeAccountServer(port);
        Console.WriteLine($"fake account backend at {backend.BaseUrl} (email {D1V.Core.Account.DemoAccountBackend.DemoEmail}, code {D1V.Core.Account.DemoAccountBackend.DemoCode})");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    private static string ValueOf(AutomationElement e) =>
        e.TryGetCurrentPattern(ValuePattern.Pattern, out var p) ? ((ValuePattern)p).Current.Value : "";

    private static AutomationElement Composer(Ui ui) => ui.Find("Message", ControlType.Edit, exact: true);

    private static void Send(Ui ui, string text)
    {
        Ui.BringToFront(_window!);
        Ui.TypeInto(Composer(ui), text);
        Ui.Chord(Ui.VK_RETURN);
    }

    /// <summary>Back to the session from a page: its row in the sidebar.</summary>
    private static void OpenSession(Ui ui)
    {
        Ui.BringToFront(_window!);
        var row = Ui.Wait(() => Ui.All(_window!).FirstOrDefault(e => Ui.TypeOf(e) != ControlType.Edit && Ui.NameOf(e).Contains("E2E check", StringComparison.Ordinal)),
            TimeSpan.FromSeconds(10), "the session row");
        Ui.MouseClick(row, right: false);
        ui.Find("Message", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10));
    }

    private static void ContextMenu(Ui ui, string rowName, string item)
    {
        Ui.BringToFront(_window!);
        var row = ui.FindScrolled(rowName, _window!, TimeSpan.FromSeconds(15));
        Ui.MouseClick(row, right: true);
        Ui.Click(ui.Find(item, ControlType.MenuItem, timeout: TimeSpan.FromSeconds(10)));
    }

    private static bool Do(string name, string proves, Action action, bool closeAfter = false)
    {
        Console.WriteLine($"-- {name}");
        string? error = null;
        try { action(); }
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
        if (closeAfter && _window is not null && _window.TryGetCurrentPattern(WindowPattern.Pattern, out var w))
        {
            try { ((WindowPattern)w).Close(); } catch (Exception) { }
        }
        Steps.Add(new Step(name, proves, error is null, error, shot));
        Console.WriteLine(error is null ? "   pass" : "   FAIL: " + error);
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
