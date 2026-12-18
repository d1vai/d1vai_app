using D1V.Core.Transport;
using D1V.Platform.Daemon;
using D1V.Platform.Fakes;
using D1V.Platform.Settings;
using D1V.Platform.Shell;
using D1V.Platform.Storage;
using D1V.Platform.SystemServices;
using D1V.Platform.Terminal;

namespace D1V.Platform.Tests;

public sealed class TempDir : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "d1v-platform-tests", Guid.NewGuid().ToString("N"));
    public TempDir() => Directory.CreateDirectory(Path);
    public void Dispose() { try { Directory.Delete(Path, true); } catch (IOException) { } }
}

public class SettingsTests
{
    [Fact]
    public void MissingFileGivesDefaults()
    {
        using var dir = new TempDir();
        var store = new JsonAppSettingsStore(System.IO.Path.Combine(dir.Path, "settings.json"));
        Assert.Equal(AppTheme.System, store.Current.Theme);
        Assert.False(store.Current.ExplorerContextMenu); // integrations are opt-in
        Assert.False(store.Current.StartAtLogin);
        Assert.False(store.Current.GlobalHotkeyEnabled);
    }

    [Fact]
    public void RoundTripsThroughDisk()
    {
        using var dir = new TempDir();
        var path = System.IO.Path.Combine(dir.Path, "settings.json");
        using (var store = new JsonAppSettingsStore(path))
        {
            store.Update(s =>
            {
                s.Theme = AppTheme.Dark;
                s.Backdrop = BackdropKind.MicaAlt;
                s.SidePanelWidth = 412;
                s.MainWindow = new WindowPlacement(10, 20, 1200, 800, true, 144);
                s.SessionWindows["s1"] = new WindowPlacement(1, 2, 3, 4, false);
            });
            store.Flush();
        }
        var loaded = JsonAppSettingsStore.Load(path);
        Assert.Equal(AppTheme.Dark, loaded.Theme);
        Assert.Equal(BackdropKind.MicaAlt, loaded.Backdrop);
        Assert.Equal(412, loaded.SidePanelWidth);
        Assert.Equal(new WindowPlacement(10, 20, 1200, 800, true, 144), loaded.MainWindow);
        Assert.Equal(new WindowPlacement(1, 2, 3, 4, false), loaded.SessionWindows["s1"]);
        Assert.Contains("\"theme\": \"dark\"", File.ReadAllText(path));
    }

    [Fact]
    public void UnknownFieldsAreIgnoredAndMissingKeepDefaults()
    {
        using var dir = new TempDir();
        var path = System.IO.Path.Combine(dir.Path, "settings.json");
        File.WriteAllText(path, "{ \"theme\": \"light\", \"fromTheFuture\": 42, // comment\n }");
        var loaded = JsonAppSettingsStore.Load(path);
        Assert.Equal(AppTheme.Light, loaded.Theme);
        Assert.True(loaded.NotifyTurnFinished);
    }

    [Fact]
    public void CorruptFileIsMovedAsideAndDefaultsUsed()
    {
        using var dir = new TempDir();
        var path = System.IO.Path.Combine(dir.Path, "settings.json");
        File.WriteAllText(path, "{ not json");
        var loaded = JsonAppSettingsStore.Load(path);
        Assert.Equal(AppTheme.System, loaded.Theme);
        Assert.True(File.Exists(path + ".bad"));
    }

    [Fact]
    public void ChangedIsRaised()
    {
        var store = new InMemoryAppSettingsStore();
        AppSettings? seen = null;
        store.Changed += s => seen = s;
        store.Update(s => s.TrayIcon = true);
        Assert.True(seen!.TrayIcon);
    }

    [Fact]
    public void DefaultPathIsUnderLocalAppData()
    {
        var path = JsonAppSettingsStore.DefaultPath(name => name == "LOCALAPPDATA" ? @"C:\Users\ada\AppData\Local" : null);
        Assert.Equal(System.IO.Path.Combine(@"C:\Users\ada\AppData\Local", "D1V", "settings.json"), path);
    }
}

public class RegistryIntegrationTests
{
    private const string Exe = @"C:\Program Files\D1V\D1V.exe";

    [Fact]
    public void ExplorerVerbInstallsForFoldersBackgroundsAndDrivesAndUninstalls()
    {
        var registry = new MemoryRegistry();
        var menu = new ExplorerContextMenu(registry, Exe);
        Assert.False(menu.IsInstalled);
        menu.Install("Open in D1V");
        Assert.True(menu.IsInstalled);
        foreach (var root in ExplorerContextMenu.KeyRoots)
        {
            Assert.Equal("Open in D1V", registry.GetValue($@"{root}\D1V.Open", "MUIVerb"));
            Assert.Equal($"\"{Exe}\" --open-folder \"%V\\.\"", registry.GetValue($@"{root}\D1V.Open\command", null));
        }
        menu.Uninstall();
        Assert.False(menu.IsInstalled);
        Assert.Empty(registry.Values);
    }

    [Fact]
    public void VerbCommandParsesBackToNewSession()
    {
        // What Explorer runs, after %V is replaced, must parse back.
        var args = new[] { "--open-folder", @"C:\Users\ada\My Repo" };
        Assert.Equal(new Activation.ActivationRequest.NewSession(@"C:\Users\ada\My Repo"), Activation.ActivationParser.ParseCommandLine(args).Request);
    }

    [Fact]
    public void ProtocolRegistrationIsIdempotentAndFollowsTheExe()
    {
        var registry = new MemoryRegistry();
        var protocol = new ProtocolRegistration(registry, Exe);
        protocol.Register();
        Assert.True(protocol.IsRegisteredToThisExe);
        Assert.Equal("", registry.GetValue(@"Software\Classes\d1v", "URL Protocol"));
        var moved = new ProtocolRegistration(registry, @"D:\D1V\D1V.exe");
        Assert.False(moved.IsRegisteredToThisExe);
        moved.Register();
        Assert.True(moved.IsRegisteredToThisExe);
        moved.Unregister();
        Assert.Empty(registry.Values);
    }

    [Fact]
    public async Task RunKeyStartup()
    {
        var registry = new MemoryRegistry();
        var startup = new RunKeyStartupService(registry, Exe);
        Assert.False(await startup.IsEnabledAsync());
        Assert.True(await startup.SetEnabledAsync(true));
        Assert.Equal($"\"{Exe}\" --background", registry.GetValue(RunKeyStartupService.RunKey, "D1V"));
        Assert.False(await startup.SetEnabledAsync(false));
    }
}

public class DaemonTests
{
    private static DaemonOptions Options(string root = @"C:\Users\ada\AppData\Local\ai.d1v\local") => new()
    {
        DataRoot = root,
        StartTimeout = TimeSpan.FromSeconds(2),
    };

    private static Task NoDelay(TimeSpan _, CancellationToken token) => Task.CompletedTask;

    [Fact]
    public void LocatorTakesOnlyTheBundledDaemon()
    {
        // Built with Path.Combine so the test also runs on a non-Windows machine. Installed and PATH
        // copies (and the d1v CLI) are never used; D1V_DAEMON_BIN only in test mode (see DaemonHardeningTests).
        var bundled = Path.Combine(@"C:\app", "d1vd.exe");
        var custom = @"C:\custom\d1vd.exe";
        var installed = Path.Combine(@"C:\Users\ada", ".d1v", "bin", "d1vd.exe");
        var cliPath = Path.Combine(@"C:\tools", "d1v.exe");
        var files = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { bundled, custom, installed, cliPath };
        string? Env(string name) => name switch
        {
            "D1V_DAEMON_BIN" => custom,
            "USERPROFILE" => @"C:\Users\ada",
            "PATH" => @"C:\Windows;C:\tools",
            _ => null,
        };
        Assert.Equal(bundled, new DaemonLocator(@"C:\app", files.Contains, Env, _ => null).Locate()!.Executable);
        files.Remove(bundled);
        Assert.Null(new DaemonLocator(@"C:\app", files.Contains, Env, _ => null).Locate());
    }

    [Fact]
    public void EndpointComesFromTheBinaryWhenItAnswers()
    {
        var asked = 0;
        IReadOnlyDictionary<string, string>? env = null;
        var resolver = new DaemonEndpointResolver(Options(), new FixedDaemonLocator(new DaemonCommand(@"C:\app\d1vd.exe", [])),
            (cmd, args, e, timeout) => { asked++; env = e; Assert.Equal(["--print-endpoint"], args); return @"\\.\pipe\d1vd-from-binary"; },
            _ => null);
        Assert.Equal(new DaemonEndpoint("d1vd-from-binary"), resolver.Resolve());
        Assert.Equal(new DaemonEndpoint("d1vd-from-binary"), resolver.Resolve());
        Assert.Equal(1, asked); // cached
        Assert.Equal(@"C:\Users\ada\AppData\Local\ai.d1v\local", env!["D1V_LOCAL_HOME"]);
    }

    [Fact]
    public void EndpointFallsBackToTheComputedRuleForTheSameRoot()
    {
        var root = @"C:\Users\ada\AppData\Local\ai.d1v\local";
        var resolver = new DaemonEndpointResolver(Options(root), new FixedDaemonLocator(new DaemonCommand(@"C:\app\d1vd.exe", [])),
            (_, _, _, _) => null, _ => null);
        Assert.Equal(DefaultDaemonEndpointResolver.ForRoot(root), resolver.Resolve());
    }

    [Fact]
    public void EnvironmentOverrideWins()
    {
        var resolver = new DaemonEndpointResolver(Options(), new FixedDaemonLocator(null), (_, _, _, _) => throw new InvalidOperationException(),
            name => name == "D1V_DAEMON_ENDPOINT" ? @"\\.\pipe\override" : null);
        Assert.Equal(new DaemonEndpoint("override"), resolver.Resolve());
    }

    [Fact]
    public void CliIsNotAskedForTheEndpoint()
    {
        var resolver = new DaemonEndpointResolver(Options(), new FixedDaemonLocator(new DaemonCommand(@"C:\tools\d1v.exe", ["daemon", "run"])),
            (_, _, _, _) => throw new InvalidOperationException("must not run"), _ => null);
        Assert.NotNull(resolver.Resolve());
    }

    [Fact]
    public async Task ElevatedAppGetsAClearErrorAndStartsNothing()
    {
        var launcher = new FakeDaemonLauncher();
        var supervisor = new DaemonSupervisor(Options(), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), launcher, new FakeDaemonProbe { Listening = true }, NoDelay, isElevated: () => true);
        var error = await Assert.ThrowsAsync<DaemonLaunchException>(() => supervisor.EnsureRunningAsync());
        Assert.Equal(DaemonLaunchError.Elevated, error.Error);
        Assert.Empty(launcher.Started);
    }

    [Fact]
    public async Task EarlyExitCarriesTheDaemonsReason()
    {
        using var temp = new TempDir();
        var log = Path.Combine(temp.Path, "logs", "d1vd.log");
        Directory.CreateDirectory(Path.GetDirectoryName(log)!);
        File.WriteAllText(log, "starting\nerror: d1vd refuses to run elevated (administrator)\n");
        var supervisor = new DaemonSupervisor(Options(temp.Path), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), new FakeDaemonLauncher { ExitImmediately = true }, new FakeDaemonProbe(), NoDelay, isElevated: () => false);
        var error = await Assert.ThrowsAsync<DaemonLaunchException>(() => supervisor.EnsureRunningAsync());
        Assert.Equal(DaemonLaunchError.ExitedEarly, error.Error);
        Assert.Contains("refuses to run elevated", error.Message);
    }

    [Fact]
    public async Task EnsureRunningDoesNotStartWhenAlreadyListening()
    {
        var launcher = new FakeDaemonLauncher();
        var probe = new FakeDaemonProbe { Listening = true };
        var supervisor = new DaemonSupervisor(Options(), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), launcher, probe, NoDelay);
        await supervisor.EnsureRunningAsync();
        Assert.Empty(launcher.Started);
        Assert.Equal(DaemonStatus.Running, supervisor.State.Status);
    }

    [Fact]
    public async Task EnsureRunningStartsWithDataRootAndWaits()
    {
        var probe = new FakeDaemonProbe();
        var launcher = new FakeDaemonLauncher { OnStart = () => probe.Listening = true };
        var supervisor = new DaemonSupervisor(Options(@"D:\d1v-root"), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), launcher, probe, NoDelay);
        var states = new List<DaemonStatus>();
        supervisor.StateChanged += s => states.Add(s.Status);
        await supervisor.EnsureRunningAsync();
        Assert.Single(launcher.Started);
        Assert.Equal(@"D:\d1v-root", launcher.LastEnvironment!["D1V_LOCAL_HOME"]);
        Assert.Equal([DaemonStatus.Starting, DaemonStatus.Running], states);
    }

    [Fact]
    public async Task ConcurrentCallersStartOneDaemon()
    {
        var probe = new FakeDaemonProbe();
        var launcher = new FakeDaemonLauncher { OnStart = () => probe.Listening = true };
        var supervisor = new DaemonSupervisor(Options(), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), launcher, probe, NoDelay);
        await Task.WhenAll(Enumerable.Range(0, 5).Select(_ => supervisor.EnsureRunningAsync()));
        Assert.Single(launcher.Started);
    }

    [Fact]
    public async Task MissingDaemonReportsNotInstalled()
    {
        var supervisor = new DaemonSupervisor(Options(), new FixedDaemonLocator(null), new FixedEndpointResolver(new DaemonEndpoint("p")),
            new FakeDaemonLauncher(), new FakeDaemonProbe(), NoDelay);
        var error = await Assert.ThrowsAsync<DaemonLaunchException>(() => supervisor.EnsureRunningAsync());
        Assert.Equal(DaemonLaunchError.NotInstalled, error.Error);
        Assert.Equal(DaemonStatus.NotInstalled, supervisor.State.Status);
    }

    [Fact]
    public async Task ProcessThatExitsEarlyFailsFast()
    {
        var supervisor = new DaemonSupervisor(Options(), new FixedDaemonLocator(new DaemonCommand("d1vd.exe", [])),
            new FixedEndpointResolver(new DaemonEndpoint("p")), new FakeDaemonLauncher { ExitImmediately = true }, new FakeDaemonProbe(), NoDelay);
        var error = await Assert.ThrowsAsync<DaemonLaunchException>(() => supervisor.EnsureRunningAsync());
        Assert.Equal(DaemonLaunchError.ExitedEarly, error.Error);
        Assert.Equal(DaemonStatus.Failed, supervisor.State.Status);
    }

    [Fact]
    public void BackoffRepeatsTheLastStep()
    {
        var steps = new DaemonOptions { DataRoot = "x" }.RestartBackoff;
        Assert.Equal(TimeSpan.FromMilliseconds(500), Backoff.Delay(steps, 0));
        Assert.Equal(TimeSpan.FromSeconds(30), Backoff.Delay(steps, 99));
        Assert.Equal(TimeSpan.Zero, Backoff.Delay([], 3));
    }

    [Fact]
    public void DefaultRootMatchesTheDaemonDefault()
    {
        var options = DaemonOptions.Default(name => name == "LOCALAPPDATA" ? @"C:\Users\ada\AppData\Local" : null);
        Assert.Equal(@"C:\Users\ada\AppData\Local\ai.d1v\local", options.DataRoot);
    }
}

public class TerminalSessionTests
{
    [Fact]
    public void ShellLocatorPrefersPowerShell7ThenWindowsPowerShell()
    {
        string? Env(string n) => n switch { "ProgramFiles" => @"C:\Program Files", "SystemRoot" => @"C:\Windows", _ => null };
        var pwsh = System.IO.Path.Combine(@"C:\Program Files", "PowerShell", "7", "pwsh.exe");
        var winps = System.IO.Path.Combine(@"C:\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
        var both = new DefaultShellLocator(p => p == pwsh || p == winps, Env).Locate(null);
        Assert.Equal(pwsh, both.Executable);
        Assert.Equal(["-NoLogo"], both.Arguments);
        Assert.Equal(winps, new DefaultShellLocator(p => p == winps, Env).Locate(null).Executable);
        Assert.Equal(@"C:\custom\nu.exe", new DefaultShellLocator(p => p == @"C:\custom\nu.exe", Env).Locate(@"C:\custom\nu.exe").Executable);
    }

    [Fact]
    public void EnvironmentDropsDaemonVariables()
    {
        var env = TerminalSession.ShellEnvironment(new System.Collections.Hashtable { ["PATH"] = "x", ["D1V_LOCAL_HOME"] = "y" });
        Assert.False(env.ContainsKey("D1V_LOCAL_HOME"));
        Assert.Equal("D1V", env["TERM_PROGRAM"]);
        Assert.Equal("x", env["PATH"]);
    }

    [Fact]
    public async Task PoolKeepsOneShellPerSessionAndClosesDeletedOnes()
    {
        var factory = new EchoPtyFactory();
        var shells = new DefaultShellLocator(_ => false, _ => null);
        using var pool = new TerminalPool((id, cwd) => new TerminalSession(id, cwd, factory, shells));
        var a = pool.Get("a", @"C:\a");
        Assert.Same(a, pool.Get("a", @"C:\A")); // same folder, any case
        var updated = new TaskCompletionSource();
        a.Updated += () => updated.TrySetResult();
        await updated.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Contains("demo terminal", a.Screen.ScreenText());
        pool.Get("b", @"C:\b");
        pool.KeepOnly(new HashSet<string> { "b" });
        Assert.False(pool.Contains("a"));
        Assert.True(pool.Contains("b"));
    }

    // Regression: Restart left the old process's handlers attached, so its late exit or output
    // reached the new shell's session.
    [Fact]
    public void RestartLetsGoOfTheOldProcess()
    {
        var factory = new RecordingPtyFactory();
        using var session = new TerminalSession("s", @"C:\a", factory, new DefaultShellLocator(_ => false, _ => null));
        session.Start();
        var old = factory.Started[^1];
        old.Exit(3);
        Assert.Equal(3, session.ExitCode);
        session.Restart();
        Assert.True(old.Disposed);
        var exits = 0;
        session.Exited += _ => exits++;
        old.Exit(9);
        old.Emit("late");
        Assert.Equal(0, exits);
        Assert.Null(session.ExitCode);
        Assert.DoesNotContain("late", session.Screen.ScreenText());
        Assert.Equal(2, factory.Started.Count);
    }

    private sealed class RecordingPtyFactory : IPtyFactory
    {
        public List<Pty> Started { get; } = [];
        public IPtyProcess Start(PtyStartInfo info) { var p = new Pty(); Started.Add(p); return p; }

        public sealed class Pty : IPtyProcess
        {
            public event Action<ReadOnlyMemory<byte>>? Output;
            public event Action<int>? Exited;
            public int ProcessId => 7;
            public bool HasExited { get; private set; }
            public bool Disposed { get; private set; }
            public void Exit(int code) { HasExited = true; Exited?.Invoke(code); }
            public void Emit(string text) => Output?.Invoke(System.Text.Encoding.UTF8.GetBytes(text));
            public void Write(ReadOnlySpan<byte> data) { }
            public void Resize(int columns, int rows) { }
            public void Dispose() => Disposed = true;
        }
    }

    [Theory]
    [InlineData("simple", "simple")]
    [InlineData("has space", "\"has space\"")]
    [InlineData("quote\"inside", "\"quote\\\"inside\"")]
    [InlineData(@"C:\dir with space\", "\"C:\\dir with space\\\\\"")]
    [InlineData("", "\"\"")]
    public void CommandLineQuoting(string argument, string expected) => Assert.Equal(expected, CommandLine.Quote(argument));
}

public class MiscTests
{
    [Fact]
    public void FolderHints()
    {
        var longPath = @"C:\" + string.Join('\\', Enumerable.Repeat("deeply-nested-folder", 10));
        Assert.Contains(FolderHint.LongPathsDisabled, FolderAdvisor.Decide(longPath, false, new VolumeFacts("NTFS", false, false), () => false));
        Assert.DoesNotContain(FolderHint.LongPathsDisabled, FolderAdvisor.Decide(longPath, true, null, () => false));
        Assert.Contains(FolderHint.DevDriveAvailable, FolderAdvisor.Decide(@"C:\src", true, new VolumeFacts("NTFS", false, false), () => true));
        Assert.Empty(FolderAdvisor.Decide(@"D:\src", true, new VolumeFacts("ReFS", true, false), () => true));
        Assert.Contains(FolderHint.NetworkLocation, FolderAdvisor.Decide(@"\\nas\repo", true, null, () => false));
    }

    [Fact]
    public async Task ConnectivityGoesOfflineOnNetworkErrorAndProbesBack()
    {
        var monitor = new ConnectivityMonitor(new FixedNetworkPath(true), (_, _) => Task.CompletedTask);
        var probes = 0;
        var back = new TaskCompletionSource();
        monitor.Probe = _ => Task.FromResult(++probes >= 2);
        monitor.Changed += online => { if (online) back.TrySetResult(); };
        monitor.Start();
        Assert.True(monitor.IsOnline);
        monitor.ReportNetworkError();
        Assert.False(monitor.IsOnline);
        await back.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.True(monitor.IsOnline);
        Assert.Equal(2, probes);
    }

    [Fact]
    public void ConnectivityOfflineWithoutPath()
    {
        var monitor = new ConnectivityMonitor(new FixedNetworkPath(false));
        monitor.Start();
        Assert.False(monitor.IsOnline);
        monitor.ReportServerAnswered();
        Assert.False(monitor.IsOnline);
    }

    [Fact]
    public void PowerHoldsAreCounted()
    {
        var power = new FakePowerService();
        var a = power.KeepAwake("turn");
        var b = power.KeepAwake("turn");
        a.Dispose();
        a.Dispose();
        Assert.Equal(1, power.ActiveHolds);
        b.Dispose();
        Assert.Equal(0, power.ActiveHolds);
    }

    [Fact]
    public void SecretStoreRefusesProviderKeys()
    {
        var store = new MemorySecretStore();
        Assert.Throws<InvalidOperationException>(() => store.Set("openai_api_key", "sk-…"));
        Assert.Throws<InvalidOperationException>(() => store.Set("Provider.Token", "x"));
        store.Set("pairing", "ok");
        Assert.Equal("ok", store.Get("pairing"));
    }

    [Fact]
    public void BadgeIconRendersDigits()
    {
        var pixels = Notifications.BadgeIcon.Render(3);
        Assert.Equal(32 * 32, pixels.Length);
        Assert.Contains(0xFFFFFFFFu, pixels); // white digit strokes
        Assert.Equal(0u, pixels[0]); // transparent corner
        Assert.NotEqual(Notifications.BadgeIcon.Render(3), Notifications.BadgeIcon.Render(12));
    }

    [Fact]
    public void NotificationGroupsFitTheLimit()
    {
        Assert.Equal("short", Notifications.AppNotificationService.GroupFor("short"));
        Assert.Equal(32, Notifications.AppNotificationService.GroupFor(new string('x', 100)).Length);
    }

    [Fact]
    public void FileUriParsing()
    {
        Assert.Equal(@"C:\a b\c", Terminal.Vt.TerminalScreen.ParseFileUri("file:///C:/a%20b/c"));
        Assert.Null(Terminal.Vt.TerminalScreen.ParseFileUri("https://x"));
    }
}

/// <summary>Real ConPTY and named pipes: these run on Windows only (they pass trivially elsewhere).</summary>
public class WindowsIntegrationTests
{
    [Fact]
    public async Task ConPtyRunsAShellAndTheScreenShowsItsOutput()
    {
        if (!OperatingSystem.IsWindows()) return;
        var cmd = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
        var locator = new FixedShell(cmd, ["/d", "/k", "echo d1v-conpty-ok"]);
        using var session = new TerminalSession("t", Environment.CurrentDirectory, new PseudoConsoleFactory(), locator);
        var updated = new TaskCompletionSource();
        session.Updated += () => { lock (session.Screen.SyncRoot) if (session.Screen.ScreenText().Contains("d1v-conpty-ok")) updated.TrySetResult(); };
        session.Start();
        await Task.WhenAny(updated.Task, Task.Delay(TimeSpan.FromSeconds(15)));
        string text;
        lock (session.Screen.SyncRoot) text = session.Screen.ScreenText();
        Assert.True(updated.Task.IsCompleted, "screen was: " + text);

        // Typing reaches the shell, and a resize keeps it running.
        var echoed = new TaskCompletionSource();
        session.Updated += () => { lock (session.Screen.SyncRoot) if (session.Screen.ScreenText().Contains("typed-42")) echoed.TrySetResult(); };
        session.Resize(90, 20);
        session.Send("echo typed-42\r");
        await Task.WhenAny(echoed.Task, Task.Delay(TimeSpan.FromSeconds(15)));
        Assert.True(echoed.Task.IsCompleted);
        Assert.True(session.IsRunning);
    }

    // Regression: Exited fired before the reader drained the pipe (the last lines were lost), the
    // process handle was closed while the wait thread still used it, and a resize could race the
    // pseudo console's close.
    [Fact]
    public async Task ConPtyExitComesAfterTheLastOutputAndResizeAfterCloseIsSafe()
    {
        if (!OperatingSystem.IsWindows()) return;
        var cmd = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
        for (var round = 0; round < 5; round++)
        {
            var process = PseudoConsoleProcess.Start(new PtyStartInfo(cmd, ["/d", "/c", "echo last-line-" + round], Environment.CurrentDirectory,
                TerminalSession.ShellEnvironment(), 80, 24));
            var output = new System.Text.StringBuilder();
            var exited = new TaskCompletionSource<string>();
            process.Output += data => { lock (output) output.Append(System.Text.Encoding.UTF8.GetString(data.Span)); };
            process.Exited += _ => { lock (output) exited.TrySetResult(output.ToString()); };
            var resizing = Task.Run(() => { for (var i = 0; i < 200; i++) process.Resize(80 + i % 20, 24); });
            var seen = await exited.Task.WaitAsync(TimeSpan.FromSeconds(15));
            await resizing;
            Assert.Contains("last-line-" + round, seen);
            Assert.True(process.HasExited);
            process.Resize(100, 30); // closed: a no-op, not a use after free
            process.Dispose();
        }
    }

    [Fact]
    public async Task ConPtyDisposeEndsTheShell()
    {
        if (!OperatingSystem.IsWindows()) return;
        var cmd = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
        var process = PseudoConsoleProcess.Start(new PtyStartInfo(cmd, ["/d", "/k"], Environment.CurrentDirectory, TerminalSession.ShellEnvironment(), 80, 24));
        var exited = new TaskCompletionSource();
        process.Exited += _ => exited.TrySetResult();
        await Task.Delay(500);
        var pid = process.ProcessId;
        process.Dispose();
        await exited.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.Throws<ArgumentException>(() => System.Diagnostics.Process.GetProcessById(pid));
    }

    private sealed class FixedShell(string exe, IReadOnlyList<string> args) : IShellLocator
    {
        public (string Executable, IReadOnlyList<string> Arguments) Locate(string? preferred) => (exe, args);
    }
}
