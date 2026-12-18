using System.Text;
using D1V.Core.Transport;
using D1V.Platform.Activation;
using D1V.Platform.Daemon;
using D1V.Platform.Notifications;
using D1V.Platform.Security;
using D1V.Platform.Shell;
using D1V.Platform.Storage;
using D1V.Platform.SystemServices;
using D1V.Platform.Terminal;
using D1V.Platform.Tray;

namespace D1V.Platform.Fakes;

// In-memory stand-ins for tests and the demo host. They record what was asked of them.

public sealed class FakeNotificationService : INotificationService
{
    public List<SessionNotification> Shown { get; } = [];
    public List<string> Cleared { get; } = [];
    public bool Registered { get; private set; }
    public event Action<NotificationAction>? Invoked;
    public void Register() => Registered = true;
    public void Unregister() => Registered = false;
    public void Show(SessionNotification notification) => Shown.Add(notification);
    public Task ClearSessionAsync(string sessionId) { Cleared.Add(sessionId); Shown.RemoveAll(n => n.SessionId == sessionId); return Task.CompletedTask; }
    public Task ClearAllAsync() { Shown.Clear(); return Task.CompletedTask; }
    public void Invoke(NotificationAction action) => Invoked?.Invoke(action);
}

public sealed class FakeTaskbarService : ITaskbarService
{
    public TaskbarProgress Progress { get; private set; }
    public int AttentionCount { get; private set; }
    public int FlashCount { get; private set; }
    public void SetProgress(IntPtr window, TaskbarProgress state, double value = 0) => Progress = state;
    public void SetAttentionCount(IntPtr window, int count) => AttentionCount = count;
    public void Flash(IntPtr window) => FlashCount++;
    public void StopFlashing(IntPtr window) { }
}

public sealed class FakeJumpListService : IJumpListService
{
    public JumpListContent? Content { get; private set; }
    public void Update(JumpListContent content) => Content = content;
    public void Clear() => Content = null;
}

public sealed class FakeTrayIconService : ITrayIconService, IGlobalHotkeyService
{
    public bool IsVisible { get; private set; }
    public string Tooltip { get; private set; } = "";
    public HotkeyGesture? Hotkey { get; private set; }
    public event Action? Activated;
    public event Action<int>? MenuItemInvoked;
    public event Action? Pressed;
    public void Show(string tooltip, Func<IReadOnlyList<TrayMenuItem>> menu) { IsVisible = true; Tooltip = tooltip; }
    public void Hide() => IsVisible = false;
    public void SetTooltip(string tooltip) => Tooltip = tooltip;
    public bool Register(HotkeyGesture gesture) { Hotkey = gesture; return true; }
    public void Unregister() => Hotkey = null;
    public void Click() => Activated?.Invoke();
    public void Choose(int id) => MenuItemInvoked?.Invoke(id);
    public void PressHotkey() => Pressed?.Invoke();
}

public sealed class FakeConsentService(ConsentResult result = ConsentResult.Verified, bool available = true) : IUserConsentService
{
    public int Requests { get; private set; }
    public Task<bool> IsAvailableAsync() => Task.FromResult(available);
    public Task<ConsentResult> RequestAsync(IntPtr window, string message) { Requests++; return Task.FromResult(available ? result : ConsentResult.Unavailable); }
}

public sealed class MemorySecretStore : ISecretStore
{
    private readonly Dictionary<string, string> _values = new();
    public void Set(string name, string secret)
    {
        if (DpapiSecretStore.IsForbiddenName(name)) throw new InvalidOperationException("The app never stores model provider keys.");
        _values[name] = secret;
    }
    public string? Get(string name) => _values.GetValueOrDefault(name);
    public void Delete(string name) => _values.Remove(name);
}

public sealed class FakePowerService : IPowerService
{
    public int ActiveHolds { get; private set; }
    public IDisposable KeepAwake(string reason) { ActiveHolds++; return new Release(() => ActiveHolds--); }
    private sealed class Release(Action action) : IDisposable { private Action? _a = action; public void Dispose() { _a?.Invoke(); _a = null; } }
}

public sealed class FakeStartupService : IStartupService
{
    public bool Enabled { get; private set; }
    public Task<bool> IsEnabledAsync() => Task.FromResult(Enabled);
    public Task<bool> SetEnabledAsync(bool enabled) { Enabled = enabled; return Task.FromResult(Enabled); }
}

public sealed class FakeShellLauncher : IShellLauncher
{
    public List<string> Calls { get; } = [];
    public bool IsVSCodeInstalled { get; set; } = true;
    public void RevealInExplorer(string path, bool select = true) => Calls.Add($"reveal {path}");
    public void OpenInTerminal(string folder) => Calls.Add($"terminal {folder}");
    public bool OpenInVSCode(string folder) { Calls.Add($"code {folder}"); return IsVSCodeInstalled; }
    public void Open(string target) => Calls.Add($"open {target}");
}

public sealed class FakeFilePickerService(string? folder = null) : IFilePickerService
{
    public Task<string?> PickFolderAsync(IntPtr window) => Task.FromResult(folder);
    public Task<IReadOnlyList<string>> PickFilesAsync(IntPtr window) => Task.FromResult<IReadOnlyList<string>>([]);
}

public sealed class FakeFolderAdvisor(params FolderHint[] hints) : IFolderAdvisor
{
    public IReadOnlyList<FolderHint> Analyze(string folder) => hints;
}

/// <summary>A daemon "process" that never exits, for supervisor tests.</summary>
public sealed class FakeDaemonLauncher : IDaemonProcessLauncher
{
    public List<DaemonCommand> Started { get; } = [];
    public Action? OnStart { get; set; }
    public bool ExitImmediately { get; set; }
    public IReadOnlyDictionary<string, string>? LastEnvironment { get; private set; }

    public IDaemonProcess Start(DaemonCommand command, IReadOnlyDictionary<string, string> environment, string workingDirectory, string logPath)
    {
        Started.Add(command);
        LastEnvironment = environment;
        OnStart?.Invoke();
        return new Process(ExitImmediately);
    }

    private sealed class Process(bool exited) : IDaemonProcess
    {
        public int Id => 4242;
        public bool HasExited => exited;
        public int? ExitCode => exited ? 1 : null;
        public void Dispose() { }
    }
}

public sealed class FakeDaemonProbe : IDaemonProbe
{
    public bool Listening { get; set; }
    public int Probes { get; private set; }
    public Task<bool> IsListeningAsync(DaemonEndpoint endpoint, CancellationToken cancellationToken = default) { Probes++; return Task.FromResult(Listening); }
}

public sealed class FixedDaemonLocator(DaemonCommand? command) : IDaemonLocator
{
    public DaemonCommand? Locate() => command;
}

/// <summary>A pty that echoes input and prints a prompt: lets the terminal UI run without a shell.</summary>
public sealed class EchoPtyFactory : IPtyFactory
{
    public IPtyProcess Start(PtyStartInfo info) => new EchoPty(info);

    private sealed class EchoPty : IPtyProcess
    {
        public event Action<ReadOnlyMemory<byte>>? Output;
        public event Action<int>? Exited;
        public int ProcessId => 1;
        public bool HasExited { get; private set; }

        public EchoPty(PtyStartInfo info)
        {
            _ = Task.Run(async () =>
            {
                await Task.Delay(50);
                Emit($"\x1b[1;34mD1V demo terminal\x1b[0m  {info.Executable}\r\n\x1b[32m{info.WorkingDirectory}\x1b[0m> ");
            });
        }

        private void Emit(string text) => Output?.Invoke(Encoding.UTF8.GetBytes(text));

        public void Write(ReadOnlySpan<byte> data)
        {
            var text = Encoding.UTF8.GetString(data);
            if (text == "exit\r") { HasExited = true; Exited?.Invoke(0); return; }
            Emit(text.Replace("\r", "\r\n> ").Replace("\x7f", "\b \b"));
        }

        public void Resize(int columns, int rows) { }
        public void Dispose() { }
    }
}
