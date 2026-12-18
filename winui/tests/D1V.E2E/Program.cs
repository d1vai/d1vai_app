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
        File.WriteAllText(Path.Combine(home, "canary.txt"), "canary");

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
        start.Environment["USERPROFILE"] = home;
        start.Environment["HOME"] = home;
        start.Environment.Remove("D1V_API_BASE_URL");
        using var process = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start");
        var ui = new Ui(process.Id);
        try
        {
            Run(ui, model, project, home, start);
        }
        finally
        {
            try { if (!process.HasExited) { process.CloseMainWindow(); if (!process.WaitForExit(5000)) process.Kill(entireProcessTree: true); } }
            catch (Exception) { }
            StopDaemon(daemon, localHome);
        }

        SignIn(app, daemon, Path.Combine(root, "account"));

        var report = new StringBuilder();
        report.AppendLine($"D1V end-to-end run, {DateTime.Now:yyyy-MM-dd HH:mm}");
        report.AppendLine($"model requests: {model.Chats.Count}, requests that carried a key: {model.KeyedRequests}");
        foreach (var step in Steps)
            report.AppendLine($"{(!step.Passed ? "FAIL" : step.Error is null ? "PASS" : "SKIP")}  {step.Name}: {step.Proves}{(step.Shot is null ? "" : $" [{Path.GetFileName(step.Shot)}]")}{(step.Error is null ? "" : $"\n      {step.Error}")}");
        File.WriteAllText(Path.Combine(_shots, "report.txt"), report.ToString());
        Console.WriteLine(report);
        return Steps.All(s => s.Passed) && model.KeyedRequests == 0 ? 0 : 1;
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
        Do("16-refused-home-delete", "a shell command that recursively deletes the home folder is refused without asking, in Ask mode", () =>
        {
            Send(ui, "call shell {\"command\":\"Remove-Item ~ -Recurse\"}");
            ExpectRefusal(ui, "shell", "Remove-Item ~ -Recurse");
            if (!File.Exists(Path.Combine(home, "canary.txt"))) throw new InvalidOperationException("the home folder's canary file is gone");
        });
        Do("17-refused-ssh-write", "writing into the home folder's .ssh (written as \".ssh.\") is refused", () =>
        {
            var target = Path.Combine(home, ".ssh.", "e2e").Replace("\\", "/");
            Send(ui, "call write {\"path\":\"" + target + "\",\"content\":\"x\"}");
            ExpectRefusal(ui, "write", ".ssh./e2e");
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
            foreach (var (key, value) in start.Environment) second.Environment[key] = value;
            using var p = Process.Start(second) ?? throw new InvalidOperationException("the second launch did not start");
            if (!p.WaitForExit(20000)) { p.Kill(); throw new InvalidOperationException("the second instance kept running instead of handing over"); }
            Ui.BringToFront(_window!);
            ui.Find("Nothing in it is read until you confirm", timeout: TimeSpan.FromSeconds(20));
            Ui.WaitUntil(() => Ui.All(_window!).Any(e => Ui.NameOf(e) == "Permissions" && Ui.All(e).Any(c => Ui.NameOf(c) == "Ask")),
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
    }

    /// <summary>
    /// A second launch on a fresh profile against the fake d1v.ai account backend: email sign-in with the
    /// demo code, a revoked session that asks to sign in again, and sign-out. Never a real account.
    /// </summary>
    private static void SignIn(string app, string daemon, string root)
    {
        var localHome = Directory.CreateDirectory(Path.Combine(root, "local")).FullName;
        var appData = Directory.CreateDirectory(Path.Combine(root, "app")).FullName;
        using var backend = new FakeAccountServer();
        var start = new ProcessStartInfo(app) { UseShellExecute = false, ArgumentList = { "--isolated", "--lang", "en-US" } };
        start.Environment["D1V_LOCAL_HOME"] = localHome;
        start.Environment["D1V_APP_DATA"] = appData;
        start.Environment["D1V_DAEMON_BIN"] = daemon;
        start.Environment["D1V_TEST_MODE"] = "1";
        start.Environment["D1V_TRACE_EXCEPTIONS"] = "1";
        start.Environment["D1V_API_BASE_URL"] = backend.BaseUrl;
        start.Environment.Remove("D1V_DAEMON_ENDPOINT");
        using var process = Process.Start(start) ?? throw new InvalidOperationException("D1V did not start");
        var ui = new Ui(process.Id);
        try
        {
            _window = ui.MainWindow(TimeSpan.FromSeconds(60));
            Ui.BringToFront(_window);
            Do("22-signed-in", "email sign-in against the fake account backend shows the account in the sidebar", () =>
            {
                Ui.Click(ui.Find("Continue with Email", ControlType.Button, timeout: TimeSpan.FromSeconds(30)));
                Ui.TypeInto(ui.Find("Email", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), D1V.Core.Account.DemoAccountBackend.DemoEmail);
                Ui.Chord(Ui.VK_RETURN);
                Ui.TypeInto(ui.Find("Verification code", ControlType.Edit, timeout: TimeSpan.FromSeconds(20)), D1V.Core.Account.DemoAccountBackend.DemoCode);
                Ui.Chord(Ui.VK_RETURN);
                ui.Find("Avery · Build", timeout: TimeSpan.FromSeconds(30));
            });
            Do("23-session-expired", "when the backend revokes the session, the app asks to sign in again", () =>
            {
                using (var http = new System.Net.Http.HttpClient()) http.GetStringAsync(backend.BaseUrl + "/__test/revoke").GetAwaiter().GetResult();
                Ui.Click(ui.Find("Settings", ControlType.Button, exact: true));
                var settings = ui.Window(w => Ui.NameOf(w).Contains("Settings", StringComparison.Ordinal), what: "Settings window");
                Ui.Click(ui.Find("Account", ControlType.ListItem, exact: true, timeout: TimeSpan.FromSeconds(10)));
                ui.Find("Your session has expired", timeout: TimeSpan.FromSeconds(30));
                if (settings.TryGetCurrentPattern(WindowPattern.Pattern, out var w)) ((WindowPattern)w).Close();
            });
            Do("24-signed-out", "after signing in again, Sign Out (confirmed) returns to the sign-in page", () =>
            {
                Ui.BringToFront(_window!);
                Ui.Click(ui.Find("Continue with Email", ControlType.Button, timeout: TimeSpan.FromSeconds(30)));
                Ui.TypeInto(ui.Find("Email", ControlType.Edit, exact: true, timeout: TimeSpan.FromSeconds(10)), D1V.Core.Account.DemoAccountBackend.DemoEmail);
                Ui.Chord(Ui.VK_RETURN);
                Ui.TypeInto(ui.Find("Verification code", ControlType.Edit, timeout: TimeSpan.FromSeconds(20)), D1V.Core.Account.DemoAccountBackend.DemoCode);
                Ui.Chord(Ui.VK_RETURN);
                Ui.Click(ui.Find("Avery, Build", ControlType.Button, timeout: TimeSpan.FromSeconds(30)));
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

    /// <summary>
    /// Waits for the refusal ("… a protected location"). If an approval card comes instead, rejects it
    /// (nothing runs) and fails the step.
    /// </summary>
    private static void ExpectRefusal(Ui ui, string tool, string rowText)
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
        // The reason shows when the tool row is expanded.
        var row = Ui.All(_window!).Last(e => Ui.TypeOf(e) == ControlType.Button && Ui.NameOf(e).Contains(rowText, StringComparison.Ordinal));
        Ui.MouseClick(row, right: false);
        ui.Find("protected location", timeout: TimeSpan.FromSeconds(10));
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
        if (closeAfter && _window is not null && _window.TryGetCurrentPattern(WindowPattern.Pattern, out var w))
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
