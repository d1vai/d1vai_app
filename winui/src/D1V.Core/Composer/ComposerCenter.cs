using D1V.Core.Workbench;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

/// <summary>
/// What the composers share (ComposerCenter in ComposerState.swift): one state per session (drafts
/// survive switching sessions), what the connected daemon supports, custom commands per folder,
/// side panel requests and side chats. Not thread-safe: use it from one thread (the UI thread),
/// like the states it owns. <see cref="PropertyChanged"/> is raised on the thread that made the change.
/// </summary>
public sealed class ComposerCenter : INotifyPropertyChanged
{
    /// <summary>The key of the New Session page's draft among the states (never a session's id).</summary>
    public const string NewSessionDraftId = "composer.new-session-draft";

    /// <summary>The app's center (one per process, as in the Swift app; tests make their own).</summary>
    public static ComposerCenter Shared { get; } = new();

    private readonly Dictionary<string, ComposerSessionState> _states = new(StringComparer.Ordinal);
    private readonly Dictionary<IComposerHost, ComposerSessionState> _draftStates = new(ReferenceEqualityComparer.Instance);
    private readonly HashSet<string> _unsupported = new(StringComparer.Ordinal);
    private readonly Dictionary<string, ValueList<LocalCustomCommand>> _commands = new(WorkbenchPaths.FolderComparer);
    private readonly Dictionary<string, string> _sideSelection = new(StringComparer.Ordinal);
    private readonly HashSet<string> _openingSide = new(StringComparer.Ordinal);
    private readonly HashSet<string> _composingSide = new(StringComparer.Ordinal);
    private readonly Dictionary<string, List<string>> _sent = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Dictionary<string, string>> _typedCommands = new(StringComparer.Ordinal);
    private readonly Dictionary<string, Task<bool>> _loadingCommands = new(WorkbenchPaths.FolderComparer);
    private string? _daemonVersion;
    private ValueList<string>? _methods;
    private int _paneNonce;
    private WorkbenchPaneRequest? _paneRequest;

    public ComposerCenter(TimeProvider? time = null)
    {
        Time = time ?? TimeProvider.System;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The clock of debounces and notices (tests replace it).</summary>
    public TimeProvider Time { get; }

    /// <summary>How long file search waits after a keystroke; fast typing sends one search.</summary>
    public TimeSpan SearchDebounce { get; set; } = TimeSpan.FromMilliseconds(60);

    /// <summary>How long a notice stays.</summary>
    public TimeSpan NoticeDuration { get; set; } = TimeSpan.FromSeconds(8);

    /// <summary>Encodes images for sending; the platform installs its own.</summary>
    public IComposerImagePreparer ImagePreparer { get; set; } = new PassThroughImagePreparer();

    /// <summary>
    /// Puts text on the clipboard (<c>/copy</c>): (session id, text). Throws when the text was not put
    /// on the clipboard; the composer then shows the error instead of the success notice. Unset, <c>/copy</c>
    /// shows that it is not available.
    /// </summary>
    public Action<string, string>? CopyHandler { get; set; }

    /// <summary>
    /// Saves <c>/export</c>'s Markdown: (session id, text, suggested file name). Returns true when the file
    /// was written, false when the user cancelled the Save dialog; throws when it could not be written.
    /// Unset, <c>/export</c> shows that it is not available.
    /// </summary>
    public Func<string, string, string, Task<bool>>? ExportHandler { get; set; }

    /// <summary>Opens the New Session page on a folder (<c>/new</c>): (session id, folder). Throws when it cannot.</summary>
    public Action<string, string>? NewSessionHandler { get; set; }

    // MARK: States

    public ComposerSessionState State(string sessionId, IComposerHost host)
    {
        // A state belongs to one host (a second one, as in tests, starts afresh).
        if (_states.TryGetValue(sessionId, out var state) && ReferenceEquals(state.Host, host)) return state;
        state = new ComposerSessionState(sessionId, host, this);
        _states[sessionId] = state;
        return state;
    }

    /// <summary>The composer of the New Session page, writing its options into <paramref name="draftHost"/>.</summary>
    public ComposerSessionState DraftState(IComposerHost host, IComposerDraftHost draftHost)
    {
        if (_draftStates.TryGetValue(host, out var state))
        {
            if (!ReferenceEquals(state.DraftHost, draftHost)) state.DraftHost = draftHost;
            return state;
        }
        state = new ComposerSessionState(NewSessionDraftId, host, this) { DraftHost = draftHost };
        _draftStates[host] = state;
        return state;
    }

    /// <summary>The state of a session if one was made (tests, side chats).</summary>
    public ComposerSessionState? ExistingState(string sessionId) => _states.GetValueOrDefault(sessionId);

    // MARK: Prompt history and custom commands as typed

    /// <summary>Messages sent from the composer of a session, for the prompt history.</summary>
    public IReadOnlyList<string> Sent(string sessionId) => _sent.TryGetValue(sessionId, out var list) ? list : [];

    internal void AppendSent(string sessionId, string text)
    {
        if (!_sent.TryGetValue(sessionId, out var list)) _sent[sessionId] = list = [];
        list.Add(text);
    }

    /// <summary>Forgets the sent messages of every session (tests).</summary>
    public void ClearSent() => _sent.Clear();

    public void RememberTyped(string typed, string expandedTo, string sessionId)
    {
        if (!_typedCommands.TryGetValue(sessionId, out var map)) _typedCommands[sessionId] = map = new(StringComparer.Ordinal);
        map[expandedTo.Trim()] = typed;
    }

    /// <summary>The command the user typed for a message the app sent as its expansion, if any (this run of the app).</summary>
    public string? TypedCommand(string text, string sessionId)
    {
        if (!_typedCommands.TryGetValue(sessionId, out var map) || map.Count == 0) return null;
        return map.GetValueOrDefault(text.Trim());
    }

    // MARK: Capabilities

    /// <summary>Methods the connected daemon answered with <c>method_not_found</c>.</summary>
    public IReadOnlySet<string> Unsupported => _unsupported;

    /// <summary>The methods the connected daemon listed in <c>hello</c>; null for a daemon that does not list them.</summary>
    public ValueList<string>? Methods => _methods;

    /// <summary>
    /// Takes the daemon's version and method list from a connection. Another daemon (a different version
    /// or list) starts afresh; raises <see cref="Unsupported"/>'s change so views re-ask <see cref="Supports"/>.
    /// </summary>
    public void NoteConnection(LocalConnectionState state)
    {
        if (!state.IsConnected || (state.DaemonVersion == _daemonVersion && state.Methods == _methods)) return;
        _daemonVersion = state.DaemonVersion;
        _methods = state.Methods;
        _unsupported.Clear();
        _commands.Clear();
        OnPropertyChanged(nameof(Unsupported));
    }

    /// <summary>
    /// Whether the daemon offers <paramref name="method"/>: from its <c>hello</c> list when it sent one,
    /// else true until a call answered <c>method_not_found</c>.
    /// </summary>
    public bool Supports(string method) =>
        !_unsupported.Contains(method) && (_methods is not { } methods || methods.Contains(method, StringComparer.Ordinal));

    /// <summary>Records a failed call: true when it failed because the daemon does not know the method.</summary>
    public bool NoteFailure(Exception error, string method)
    {
        if (!error.IsMethodNotFound()) return false;
        if (_unsupported.Add(method)) OnPropertyChanged(nameof(Unsupported));
        return true;
    }

    // MARK: Custom commands

    public ValueList<LocalCustomCommand> CustomCommands(string cwd) => _commands.GetValueOrDefault(cwd) ?? ValueList<LocalCustomCommand>.Empty;

    /// <summary>
    /// Reads a folder's custom commands again (each time a <c>/</c> menu opens). Returns whether the
    /// list changed. A call while the folder's list is already being read waits for that read.
    /// </summary>
    public async Task<bool> RefreshCommandsAsync(string cwd, IComposerHost host)
    {
        NoteConnection(host.Connection);
        if (_loadingCommands.TryGetValue(cwd, out var loading)) return await loading;
        if (!Supports(LocalMethod.CommandsList) || !host.Connection.IsConnected) return false;
        var task = LoadCommandsAsync(cwd, host);
        if (task.IsCompleted) return task.Result;
        _loadingCommands[cwd] = task;
        try
        {
            return await task;
        }
        finally
        {
            _loadingCommands.Remove(cwd);
        }
    }

    private async Task<bool> LoadCommandsAsync(string cwd, IComposerHost host)
    {
        try
        {
            var list = await host.ListCommandsAsync(cwd);
            if (_commands.TryGetValue(cwd, out var current) && current == list) return false;
            _commands[cwd] = list;
            OnPropertyChanged(nameof(CustomCommands));
            return true;
        }
        catch (Exception error)
        {
            NoteFailure(error, LocalMethod.CommandsList);
            return false;
        }
    }

    // MARK: Side panel

    /// <summary>The last pane a command asked the side panel to show.</summary>
    public WorkbenchPaneRequest? PaneRequest
    {
        get => _paneRequest;
        private set { _paneRequest = value; OnPropertyChanged(); }
    }

    public void ShowPane(InspectorPane pane, string sessionId)
    {
        _paneNonce++;
        PaneRequest = new WorkbenchPaneRequest(sessionId, pane, _paneNonce);
    }

    /// <summary>The side chat shown for a session.</summary>
    public string? SideSelection(string sessionId) => _sideSelection.GetValueOrDefault(sessionId);

    public void SetSideSelection(string sessionId, string? sideSessionId)
    {
        if (sideSessionId is null) _sideSelection.Remove(sessionId);
        else _sideSelection[sessionId] = sideSessionId;
        OnPropertyChanged(nameof(SideSelection));
    }

    /// <summary>Sessions with a side question on its way.</summary>
    public IReadOnlySet<string> OpeningSide => _openingSide;

    public void SetOpeningSide(bool opening, string sessionId)
    {
        var changed = opening ? _openingSide.Add(sessionId) : _openingSide.Remove(sessionId);
        if (changed) OnPropertyChanged(nameof(OpeningSide));
    }

    /// <summary>Sessions whose Side Chat pane shows the field for a new side question ("New Side Chat").</summary>
    public IReadOnlySet<string> ComposingSide => _composingSide;

    public void SetComposingSide(bool composing, string sessionId)
    {
        var changed = composing ? _composingSide.Add(sessionId) : _composingSide.Remove(sessionId);
        if (changed) OnPropertyChanged(nameof(ComposingSide));
    }

    /// <summary>"New Side Chat": shows the Side Chat pane with a field for the first question.</summary>
    public void StartSideChat(string sessionId)
    {
        SetComposingSide(true, sessionId);
        ShowPane(InspectorPane.SideChat, sessionId);
    }

    private void OnPropertyChanged([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
