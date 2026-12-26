using D1V.Core.Options;
using D1V.Core.Workbench;
using System.ComponentModel;
using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text;
using D1V.Core.Json;
using D1V.Core.Localization;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

/// <summary>An edit the composer made to its own text (history, accepting a row, clearing, restoring), for the view to apply.</summary>
/// <param name="Range">The range of the text before the edit that was replaced.</param>
/// <param name="Replacement">What replaced it.</param>
/// <param name="Text">The whole text after the edit.</param>
/// <param name="Selection">The caret after the edit.</param>
/// <param name="ReplacesAll">True when the whole draft was replaced (the view may reset its undo stack).</param>
public sealed record ComposerTextEdit(ComposerTextRange Range, ComposerText Replacement, ComposerText Text, ComposerTextRange Selection, bool ReplacesAll);

/// <summary>
/// The composer of one session (ComposerSessionState in ComposerState.swift): the draft (text with
/// mention chips and command tokens, attachments), the open menu, the prompt history and what the
/// last command reported. Lives as long as the app, so a draft survives switching sessions.
/// </summary>
/// <remarks>
/// The view reports the user's edits with <see cref="ViewReplaced"/>, <see cref="ViewSelectionChanged"/>,
/// <see cref="DeleteBackward"/> and <see cref="HandleKey"/>; edits the composer makes itself arrive on
/// <see cref="TextEdited"/>. Not thread-safe: use it from one thread. Async work resumes on the
/// caller's synchronization context when there is one (no <c>ConfigureAwait(false)</c>), so on the UI
/// thread every change happens there.
/// </remarks>
public sealed partial class ComposerSessionState : INotifyPropertyChanged
{
    private readonly ComposerTriggerTracker _tracker = new();
    private readonly ComposerHistory _history = new();
    private readonly Dictionary<Guid, (Task Task, CancellationTokenSource Cancel)> _encodes = [];
    private readonly List<Task> _running = [];
    private CancellationTokenSource? _searchCancel;
    private CancellationTokenSource? _commandsCancel;
    private CancellationTokenSource? _noticeCancel;
    /// <summary>True while the composer replaces the text itself (history), so it is not taken as typing.</summary>
    private bool _replacingText;
    /// <summary>The last file results, kept while newer ones load (filtered to the new query).</summary>
    private IReadOnlyList<LocalFileHit> _fileHits = [];

    private ComposerText _text = ComposerText.Empty;
    private ComposerTextRange _selection;
    private bool _isEmpty = true;
    private ValueList<ComposerAttachment> _attachments = ValueList<ComposerAttachment>.Empty;
    private string? _error;
    private ComposerNotice? _notice;
    private LocalDelivery _delivery = LocalDelivery.Steer;
    private ComposerMenu? _menu;
    private bool _dropTargeted;
    private bool _isSending;
    private int _focusRequest;
    private bool _confirmingBypass;

    public ComposerSessionState(string sessionId, IComposerHost host, ComposerCenter center)
    {
        SessionId = sessionId;
        Host = host;
        Center = center;
        host.WorkingChanged += OnWorkingChanged;
    }

    private void OnWorkingChanged(string sessionId)
    {
        if (sessionId != SessionId) return;
        OnPropertyChanged(nameof(IsTurnRunning));
        // Send's tooltip, the Stop button and the placeholder follow the turn: the view redraws them on this.
        OnPropertyChanged(nameof(CanSend));
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>Raised when the composer changes its own text; the view applies it (and may record it for Undo).</summary>
    public event EventHandler<ComposerTextEdit>? TextEdited;

    public string SessionId { get; }
    public IComposerHost Host { get; }
    public ComposerCenter Center { get; }

    /// <summary>Set for the New Session page's composer, which has no session yet.</summary>
    public IComposerDraftHost? DraftHost { get; set; }

    public LocalSessionInfo? Session => IsDraft ? null : Host.Session(SessionId);

    /// <summary>True for the New Session page's composer.</summary>
    public bool IsDraft => DraftHost is not null;

    /// <summary>The folder of the session, or the one the New Session page has picked.</summary>
    public string? Cwd => DraftHost?.ComposerFolder ?? Session?.Cwd;

    // MARK: Observable state

    /// <summary>The draft text. The view shows it; edits go through the View* methods.</summary>
    public ComposerText Text { get => _text; private set => Set(ref _text, value); }

    /// <summary>The selection or caret in <see cref="Text"/> (UTF-16 offsets).</summary>
    public ComposerTextRange Selection { get => _selection; private set => Set(ref _selection, value); }

    public bool IsEmpty { get => _isEmpty; private set { if (Set(ref _isEmpty, value)) OnPropertyChanged(nameof(CanSend)); } }

    public ValueList<ComposerAttachment> Attachments
    {
        get => _attachments;
        private set
        {
            if (!Set(ref _attachments, value)) return;
            OnPropertyChanged(nameof(CanSend));
            OnPropertyChanged(nameof(CanAddAttachments));
            OnPropertyChanged(nameof(HasPendingEncodes));
            DraftHost?.ComposerDraftChanged(this);
        }
    }

    /// <summary>A problem to show under the field (a limit, a failed command).</summary>
    public string? Error { get => _error; set => Set(ref _error, value); }

    public ComposerNotice? Notice { get => _notice; set => Set(ref _notice, value); }

    /// <summary>How a message sent while a turn runs is delivered: Return steers, Ctrl+Return queues.</summary>
    public LocalDelivery Delivery { get => _delivery; set => Set(ref _delivery, value); }

    public ComposerMenu? Menu { get => _menu; private set => Set(ref _menu, value); }

    public bool DropTargeted { get => _dropTargeted; set => Set(ref _dropTargeted, value); }

    /// <summary>Waiting for images to finish encoding before sending.</summary>
    public bool IsSending { get => _isSending; private set { if (Set(ref _isSending, value)) OnPropertyChanged(nameof(CanSend)); } }

    /// <summary>Bumped to put the focus in the field.</summary>
    public int FocusRequest { get => _focusRequest; private set => Set(ref _focusRequest, value); }

    /// <summary>Bypass Permissions was picked from <c>/mode</c> and needs the user's confirmation.</summary>
    public bool ConfirmingBypass { get => _confirmingBypass; set => Set(ref _confirmingBypass, value); }

    public bool HasPendingEncodes => Attachments.Any(a => a.Status == ComposerAttachmentStatus.Preparing);

    /// <summary>Whether Send is possible now (encodes in progress still count: Send waits for them).</summary>
    public bool CanSend => Host.Connection.IsConnected && !IsSending && (!IsEmpty || !Attachments.IsEmpty) && !Attachments.Any(a => a.IsFailed);

    public void RequestFocus() => FocusRequest++;

    /// <summary>The draft as it would be sent.</summary>
    public ComposerTextExport Exported => Text.Export();

    // MARK: Text

    /// <summary>Replaces the whole draft; the caret goes to the end. Used for clearing after a send and restoring a draft.</summary>
    public void SetText(ComposerText text)
    {
        var wasReplacing = _replacingText;
        _replacingText = true;
        try
        {
            var all = new ComposerTextRange(0, Text.Length);
            Text = text.Validated();
            Selection = ComposerTextRange.Caret(Text.Length);
            TextEdited?.Invoke(this, new ComposerTextEdit(all, Text, Text, Selection, ReplacesAll: true));
            TextChanged(isComposing: false);
        }
        finally
        {
            _replacingText = wasReplacing;
        }
    }

    public void SetPlainText(string text) => SetText(ComposerText.Plain(text));

    /// <summary>Replaces <paramref name="range"/> with <paramref name="replacement"/>, as an undoable edit of the view.</summary>
    private void Replace(ComposerTextRange range, ComposerText replacement)
    {
        if (range.Location < 0 || range.End > Text.Length) return;
        Text = Text.Replacing(range, replacement);
        Selection = ComposerTextRange.Caret(range.Location + replacement.Length);
        TextEdited?.Invoke(this, new ComposerTextEdit(range, replacement, Text, Selection, ReplacesAll: false));
        TextChanged(isComposing: false);
    }

    private void TextChanged(bool isComposing)
    {
        IsEmpty = Text.Length == 0;
        if (!_replacingText && !isComposing) _history.Reset();
        UpdateTrigger(isComposing);
        DraftHost?.ComposerDraftChanged(this);
    }

    // MARK: View events

    /// <summary>
    /// The user typed, pasted or deleted in the field: <paramref name="range"/> of the text was replaced
    /// by plain <paramref name="replacement"/> (chips in the range go). The caret follows the insertion.
    /// <paramref name="isComposing"/> is true while an input method has marked text.
    /// </summary>
    public void ViewReplaced(ComposerTextRange range, string replacement, bool isComposing = false)
    {
        if (range.Location < 0 || range.End > Text.Length) return;
        Text = Text.Replacing(range, replacement);
        Selection = ComposerTextRange.Caret(range.Location + replacement.Length);
        TextChanged(isComposing);
    }

    /// <summary>Typing at the selection (replaces a selected range).</summary>
    public void TypeText(string text, bool isComposing = false) => ViewReplaced(Selection, text, isComposing);

    /// <summary>The selection moved (clicks, arrows) or an input method finished composing.</summary>
    public void ViewSelectionChanged(ComposerTextRange selection, bool isComposing = false)
    {
        Selection = new ComposerTextRange(Math.Clamp(selection.Location, 0, Text.Length),
            Math.Clamp(selection.Length, 0, Text.Length - Math.Clamp(selection.Location, 0, Text.Length)));
        if (_replacingText) return;
        UpdateTrigger(isComposing);
    }

    /// <summary>An input method committed or abandoned its marked text.</summary>
    public void ViewCompositionEnded() => TextChanged(isComposing: false);

    /// <summary>
    /// Backspace: a selection goes; after a <c>/command</c> token the whole token goes, as for a mention
    /// chip; else the character before the caret (one text element, so a surrogate pair or a chip as one).
    /// Raises <see cref="TextEdited"/>. Returns false when there was nothing to delete.
    /// </summary>
    public bool DeleteBackward()
    {
        var selection = Selection;
        ComposerTextRange range;
        if (selection.Length > 0) range = selection;
        else if (Text.CommandRange(selection.Location) is { } token) range = token;
        else if (selection.Location > 0)
        {
            var before = Text.String[..selection.Location];
            var starts = StringInfo.ParseCombiningCharacters(before);
            var last = starts.Length > 0 ? starts[^1] : selection.Location - 1;
            range = new ComposerTextRange(last, selection.Location - last);
        }
        else return false;
        Replace(range, ComposerText.Empty);
        return true;
    }

    /// <summary>
    /// A key the composer may take over; true when handled. <paramref name="atBoundary"/> tells, for Up
    /// and Down, that the caret is on the first (Up) or last (Down) line. The view never calls this
    /// while an input method composes (Return, arrows and Esc belong to it then). Tab without a menu is
    /// not handled: the view moves the focus.
    /// </summary>
    public bool HandleKey(ComposerKey key, bool atBoundary = true)
    {
        switch (key)
        {
            case ComposerKey.Submit:
                if (Menu is not null) AcceptSelection();
                else Submit();
                return true;
            case ComposerKey.ForceSubmit:
                SubmitQueued();
                return true;
            case ComposerKey.Up:
                if (Menu is not null)
                {
                    MoveSelection(-1);
                    return true;
                }
                return atBoundary && RecallPrevious();
            case ComposerKey.Down:
                if (Menu is not null)
                {
                    MoveSelection(1);
                    return true;
                }
                return atBoundary && RecallNext();
            case ComposerKey.Tab:
                if (Menu is null) return false;
                AcceptSelection();
                return true;
            case ComposerKey.Backtab:
                // Shift+Tab cycles the permission mode, as in Claude.
                if (DraftHost is { } draftHost)
                {
                    draftHost.ComposerCyclePreset();
                    return true;
                }
                if (Session is not { } session) return false;
                Host.SetPreset(SessionId, session.Preset.Next(Host.BypassAccepted));
                return true;
            case ComposerKey.Cancel:
                if (Menu is not null) DismissMenu();
                return true;
            default:
                return false;
        }
    }

    /// <summary>Files pasted or dropped on the field. A folder dropped on the New Session page's field picks the folder.</summary>
    public bool AcceptFiles(IReadOnlyList<string> paths, bool isDrop = false)
    {
        if (paths.Count == 0) return false;
        if (isDrop && DraftHost is { } draftHost && paths.FirstOrDefault(Directory.Exists) is { } folder)
        {
            draftHost.ComposerDroppedFolder(folder);
            return true;
        }
        AddFiles(paths);
        return true;
    }

    /// <summary>
    /// Pasted or dropped text too long for the field (<see cref="ComposerPaste.IsLongPaste"/>) becomes a card.
    /// Returns false for shorter text: the caller inserts it into the field as typed text.
    /// </summary>
    public bool AcceptLongText(string text)
    {
        if (!ComposerPaste.IsLongPaste(text)) return false;
        AddLongText(text);
        return true;
    }

    // MARK: Menus

    private void UpdateTrigger(bool isComposing)
    {
        var previous = _tracker.Current;
        var trigger = _tracker.Update(Text.String, Selection, isComposing);
        if (isComposing) return;
        // A selection change after an edit reports the same trigger again: nothing to do.
        if (trigger is not null && trigger == previous && Menu is not null) return;
        if (trigger is null)
        {
            // Second-level lists have no trigger; any edit closes them, like the menus.
            if (Menu is not null) CloseMenu();
            return;
        }
        var reopened = previous?.Location != trigger.Location || previous?.Kind != trigger.Kind || Menu is null;
        switch (trigger.Kind)
        {
            case ComposerTriggerKind.Slash: ShowSlashMenu(trigger.Query, refreshCommands: reopened); break;
            case ComposerTriggerKind.Mention: ShowMentionMenu(trigger.Query); break;
        }
    }

    public void CloseMenu()
    {
        _searchCancel?.Cancel();
        _searchCancel = null;
        if (Menu is not null) Menu = null;
    }

    /// <summary>Esc on an open menu.</summary>
    public void DismissMenu()
    {
        _tracker.Dismiss();
        CloseMenu();
    }

    public void MoveSelection(int delta)
    {
        if (Menu is { } menu) Menu = menu.Moved(delta);
    }

    /// <summary>Highlights row <paramref name="index"/> (a pointer that moved over it).</summary>
    public void Select(int index)
    {
        if (Menu is { } menu && index >= 0 && index < menu.Items.Count) Menu = menu.Selecting(index);
    }

    private void SetMenu(ComposerMenuMode mode, IReadOnlyList<ComposerMenuItem> items, bool isSearching = false, string? title = null, string? footer = null)
    {
        var list = items.ToValueList();
        if (Menu is { } menu && menu.Mode == mode)
            Menu = menu.WithItems(list) with { IsSearching = isSearching, Title = title, Footer = footer };
        else
            Menu = new ComposerMenu(mode, ValueList<ComposerMenuItem>.Empty, IsSearching: isSearching, Title: title, Footer: footer).WithItems(list);
    }

    // MARK: `/` menu

    /// <summary>Built-in commands the connected daemon can run.</summary>
    private IReadOnlyList<ComposerBuiltin> AvailableBuiltins
    {
        get
        {
            // Before the session exists, only its options can change.
            if (IsDraft) return [ComposerBuiltin.Plan, ComposerBuiltin.Model, ComposerBuiltin.Effort, ComposerBuiltin.Mode];
            return ComposerBuiltins.All.Where(builtin => builtin switch
            {
                ComposerBuiltin.Btw => Center.Supports(LocalMethod.SessionsSide),
                ComposerBuiltin.Fork => Center.Supports(LocalMethod.SessionsFork),
                ComposerBuiltin.Compact => Center.Supports(LocalMethod.SessionsCompact),
                _ => true,
            }).ToList();
        }
    }

    public static IReadOnlyList<ComposerMenuItem> SlashItems(string query, IReadOnlyList<ComposerBuiltin> builtins, IReadOnlyList<LocalCustomCommand> custom)
    {
        var builtinSection = L.T("Commands");
        var projectSection = L.T("Project Commands");
        var userSection = L.T("Your Commands");
        var ranked = ComposerFuzzy.Rank(builtins, query, b => [b.Name(), b.Summary()]);
        var items = ranked.Select(builtin => new ComposerMenuItem("builtin:" + builtin.Name(), builtinSection, "/" + builtin.Name(),
            new ComposerMenuAction.Builtin(builtin), builtin.SystemImage(), Detail: builtin.Summary(), Hint: builtin.ArgumentHint())).ToList();
        var builtinNames = builtins.Select(b => b.Name()).ToHashSet(StringComparer.Ordinal);
        // A custom command with a built-in's name never runs (the built-in wins): leave it out.
        var customs = ComposerFuzzy.Rank(custom.Where(c => !builtinNames.Contains(c.Name)), query, c => [c.Name, c.Description]);
        foreach (var source in new[] { LocalCommandSource.Project, LocalCommandSource.User, LocalCommandSource.Unknown })
        {
            foreach (var command in customs.Where(c => c.Source == source))
            {
                var isProject = source == LocalCommandSource.Project;
                items.Add(new ComposerMenuItem("custom:" + command.Name, isProject ? projectSection : userSection, "/" + command.Name,
                    new ComposerMenuAction.Custom(command), isProject ? "folder" : "person",
                    Detail: command.Description.Length == 0 ? null : command.Description, Hint: command.ArgumentHint));
            }
        }
        return items;
    }

    private void ShowSlashMenu(string query, bool refreshCommands)
    {
        if (Cwd is not { } cwd) return;
        var items = SlashItems(query, AvailableBuiltins, Center.CustomCommands(cwd));
        if (items.Count == 0) CloseMenu();
        else SetMenu(ComposerMenuMode.Slash, items);
        if (!refreshCommands) return;
        // Custom commands are cached per folder and read again each time the menu opens.
        _commandsCancel?.Cancel();
        var cancel = _commandsCancel = new CancellationTokenSource();
        Track(RefreshSlashMenuAsync(cwd, cancel.Token));
    }

    private async Task RefreshSlashMenuAsync(string cwd, CancellationToken cancellation)
    {
        // Shown again even when this call found the list unchanged: a read already under way
        // (from an earlier `/`) may have brought the commands this menu lacks.
        await Center.RefreshCommandsAsync(cwd, Host);
        // Not when the menu was closed meanwhile (Esc).
        if (cancellation.IsCancellationRequested || Menu?.Mode != ComposerMenuMode.Slash) return;
        if (_tracker.Current is not { Kind: ComposerTriggerKind.Slash } trigger) return;
        ShowSlashMenu(trigger.Query, refreshCommands: false);
    }

    // MARK: `@` menu

    /// <summary>Other sessions to mention: not this one, not side questions; the current folder's first.</summary>
    public static IReadOnlyList<ComposerMenuItem> SessionItems(string query, IReadOnlyList<LocalSessionInfo> sessions, LocalSessionInfo? current, int limit = 5)
    {
        var section = L.T("Sessions");
        var candidates = sessions.Where(s => s.Id != current?.Id && s.SideOf is null).ToList();
        var folder = current?.Folder;
        var ordered = candidates.Where(s => s.Folder == folder).Concat(candidates.Where(s => s.Folder != folder));
        return ComposerFuzzy.Rank(ordered, query, s => [s.Title]).Take(limit).Select(session =>
            new ComposerMenuItem("session:" + session.Id, section, session.Title, new ComposerMenuAction.Session(session.Id, session.Title),
                "bubble.left.and.bubble.right", Detail: SessionSidebarModel.FolderTitle(session.Folder))).ToList();
    }

    public static IReadOnlyList<ComposerMenuItem> FileItems(IEnumerable<LocalFileHit> hits)
    {
        var section = L.T("Files");
        return hits.Select(hit => new ComposerMenuItem("file:" + hit.Path, section, hit.IsDirectory ? hit.Name + "/" : hit.Name,
            new ComposerMenuAction.File(hit), hit.IsDirectory ? "folder" : "doc", Detail: hit.Parent.Length == 0 ? null : hit.Parent)).ToList();
    }

    /// <summary>File hits from an earlier query that still fit <paramref name="query"/>, shown until the new results arrive.</summary>
    public static IReadOnlyList<LocalFileHit> CarriedOver(IReadOnlyList<LocalFileHit> hits, string query)
    {
        if (query.Length == 0)
            return hits.Where(h => !(h.IsDirectory && h.Path.EndsWith('/') ? h.Path[..^1] : h.Path).Contains('/')).ToList();
        if (query.EndsWith('/'))
            return hits.Where(h => h.Path.StartsWith(query, StringComparison.Ordinal) && h.Path != query).ToList();
        return ComposerFuzzy.Rank(hits, query, h => [h.Name, h.Path]);
    }

    private void ShowMentionMenu(string query)
    {
        if (Cwd is not { } cwd) return;
        // A query naming a folder (`src/`) is a drill-down: sessions do not match it.
        var sessions = query.Contains('/') ? [] : SessionItems(query, Host.Sessions, Session);
        var canSearch = Center.Supports(LocalMethod.FilesSearch) && Host.Connection.IsConnected;
        _fileHits = CarriedOver(_fileHits, query);
        SetMenu(ComposerMenuMode.Mention, sessions.Concat(FileItems(_fileHits)).ToList(), isSearching: canSearch);
        _searchCancel?.Cancel();
        _searchCancel = null;
        if (!canSearch)
        {
            if (Menu?.Items.IsEmpty == true) CloseMenu();
            return;
        }
        var cancel = _searchCancel = new CancellationTokenSource();
        Track(SearchAsync(cwd, query, cancel.Token));
    }

    private async Task SearchAsync(string cwd, string query, CancellationToken cancellation)
    {
        try
        {
            // Debounced: fast typing sends one search, and a cancelled one never shows.
            if (Center.SearchDebounce > TimeSpan.Zero) await Task.Delay(Center.SearchDebounce, Center.Time, cancellation);
            if (cancellation.IsCancellationRequested) return;
            var result = await Host.SearchFilesAsync(cwd, query, 50, cancellation);
            if (cancellation.IsCancellationRequested || _tracker.Current is not { Kind: ComposerTriggerKind.Mention } current || current.Query != query) return;
            _fileHits = result.Items;
            var sessions = query.Contains('/') ? [] : SessionItems(query, Host.Sessions, Session);
            var items = sessions.Concat(FileItems(result.Items)).ToList();
            if (items.Count == 0) CloseMenu();
            else SetMenu(ComposerMenuMode.Mention, items);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
        }
        catch (Exception error)
        {
            if (cancellation.IsCancellationRequested) return;
            Center.NoteFailure(error, LocalMethod.FilesSearch);
            if (Menu is { Mode: ComposerMenuMode.Mention } menu)
                Menu = menu.Items.IsEmpty ? null : menu with { IsSearching = false };
        }
    }

    // MARK: Second-level lists

    /// <summary>The model and effort of the session, or the ones the New Session page has picked.</summary>
    private LocalModelChoice? CurrentChoice
    {
        get
        {
            if (DraftHost is { } draftHost) return draftHost.ComposerChoice;
            return Session is { } session ? new LocalModelChoice(session.Provider, session.Model, session.Effort) : null;
        }
    }

    private LocalPermissionPreset? CurrentPreset => DraftHost is { } draftHost ? draftHost.ComposerPreset : Session?.Preset;

    public void PickModel(LocalModelInfo model, LocalModelProvider provider)
    {
        if (!provider.Available || Session == null) return;
        var choice = ModelChoiceMemory.WithEffort(new LocalModelChoice(provider.Id, model.Id, CurrentChoice?.Effort), model, null);
        Accept(new ComposerMenuItem(model.Id, provider.Name, model.DisplayName, new ComposerMenuAction.Model(choice), "cpu"));
    }

    public LocalModelsListResult? CurrentCatalog
    {
        get
        {
            if (DraftHost is { } draftHost) return draftHost.ComposerCatalog;
            return Session is { } session ? Host.ModelCatalog(session.Cwd) : null;
        }
    }

    /// <summary>Opens the second-level list of <c>/model</c>, <c>/effort</c> or <c>/mode</c>, on the current value.</summary>
    public void ShowOptionList(ComposerMenuMode mode)
    {
        if (Session is null && !IsDraft) return;
        var current = CurrentChoice;
        _tracker.Reset();
        switch (mode)
        {
            case ComposerMenuMode.Model:
            {
                var items = new List<ComposerMenuItem>();
                foreach (var provider in CurrentCatalog?.Providers ?? ValueList<LocalModelProvider>.Empty)
                {
                    foreach (var model in provider.Models)
                    {
                        // Keeps the effort for a model that has one (medium when there was none); drops it otherwise.
                        var choice = ModelChoiceMemory.WithEffort(new LocalModelChoice(provider.Id, model.Id, current?.Effort), model, null);
                        items.Add(new ComposerMenuItem($"model:{provider.Id ?? ""}/{model.Id}", provider.Name, model.DisplayName,
                            new ComposerMenuAction.Model(choice), "cpu", Detail: provider.Available ? null : provider.Reason,
                            IsCurrent: current?.Provider == provider.Id && current?.Model == model.Id, IsEnabled: provider.Available,
                            IsFree: model.Free));
                    }
                }
                if (items.Count == 0)
                {
                    Error = L.T("The local agent did not list any models.");
                    return;
                }
                SetMenu(ComposerMenuMode.Model, items, title: L.T("Model"));
                SelectCurrent();
                break;
            }
            case ComposerMenuMode.Effort:
            {
                // Only models that take a reasoning effort offer one, as in the model menu.
                if (CurrentCatalog is { } catalog && current is not null
                    && catalog.Provider(current.Provider)?.Model(current.Model) is { SupportsEffort: false } model)
                {
                    Error = L.T("{0} has no reasoning effort to change.", model.DisplayName);
                    return;
                }
                var items = LocalEffortTitles.Offered.Select(effort => new ComposerMenuItem("effort:" + effort.WireName(), L.T("Effort"), effort.Title(),
                    new ComposerMenuAction.Effort(effort), "gauge.with.dots.needle.50percent", IsCurrent: current?.Effort == effort)).ToList();
                SetMenu(ComposerMenuMode.Effort, items, title: L.T("Effort"));
                SelectCurrent();
                break;
            }
            case ComposerMenuMode.Mode:
            {
                var preset = CurrentPreset;
                var items = PermissionPresets.Offered.Select(p => new ComposerMenuItem("mode:" + p.WireName(), L.T("Permission Mode"),
                    ComposerOptions.PresetTitle(p), new ComposerMenuAction.Preset(p), ComposerOptions.PresetSystemImage(p),
                    Detail: ComposerOptions.PresetDetail(p), IsCurrent: preset == p)).ToList();
                var session = Session;
                var footer = session is not null && ComposerOptions.PresetAppliesNextTurn(session.Provider, session.State)
                    ? L.T("Changes apply from the next turn") : null;
                SetMenu(ComposerMenuMode.Mode, items, title: L.T("Permission Mode"), footer: footer);
                SelectCurrent();
                break;
            }
            default:
                break;
        }
        RequestFocus();
    }

    private void SelectCurrent()
    {
        if (Menu is not { } menu) return;
        for (var i = 0; i < menu.Items.Count; i++)
            if (menu.Items[i].IsCurrent) { Select(i); return; }
    }

    // MARK: Accepting a row

    public void AcceptSelection()
    {
        if (Menu?.SelectedItem is { IsEnabled: true } item) Accept(item);
    }

    public void Accept(ComposerMenuItem item)
    {
        if (!item.IsEnabled) return;
        var trigger = _tracker.Current;
        switch (item.Action)
        {
            case ComposerMenuAction.Builtin { Command: var builtin }:
                if (builtin.TakesArguments())
                {
                    ReplaceTrigger(trigger, ComposerText.CommandToken(builtin.Name()));
                    CloseMenu();
                }
                else
                {
                    ReplaceTrigger(trigger, ComposerText.Empty);
                    CloseMenu();
                    Run(builtin, "");
                }
                break;
            case ComposerMenuAction.Custom { Command: var command }:
                // On the New Session page the command is the first message: it runs on Send.
                if (string.IsNullOrEmpty(command.ArgumentHint) && !IsDraft)
                {
                    ReplaceTrigger(trigger, ComposerText.Empty);
                    CloseMenu();
                    RunCustom(command, "", [], ValueList<LocalMention>.Empty);
                }
                else
                {
                    ReplaceTrigger(trigger, ComposerText.CommandToken(command.Name));
                    CloseMenu();
                }
                break;
            case ComposerMenuAction.Session { SessionId: var id, Title: var title }:
                InsertChip(LocalMention.Session(id, title), title, trigger);
                break;
            case ComposerMenuAction.File { Hit: var hit }:
                if (hit.IsDirectory)
                {
                    // Drill into the folder: the menu stays open on its entries.
                    ReplaceTrigger(trigger, ComposerText.Plain("@" + hit.Path));
                }
                else
                {
                    InsertChip(LocalMention.File(hit.Path), hit.Name, trigger);
                }
                break;
            case ComposerMenuAction.Model { Choice: var choice }:
                CloseMenu();
                if (DraftHost is { } modelHost)
                {
                    modelHost.ComposerPick(choice);
                    return;
                }
                Host.RememberModelChoice(choice);
                Host.SetModel(SessionId, choice);
                break;
            case ComposerMenuAction.Effort { Value: var effort }:
            {
                CloseMenu();
                if (CurrentChoice is not { } current) return;
                var choice = current with { Effort = effort };
                if (DraftHost is { } effortHost)
                {
                    effortHost.ComposerPick(choice);
                    return;
                }
                Host.SetModel(SessionId, choice);
                break;
            }
            case ComposerMenuAction.Preset { Value: var preset }:
                CloseMenu();
                if (DraftHost is { } presetHost)
                {
                    presetHost.ComposerPick(preset);
                    return;
                }
                // Bypass Permissions picked before it was ever accepted: confirm first.
                if (preset == LocalPermissionPreset.FullAccess && !Host.BypassAccepted) ConfirmingBypass = true;
                else Host.SetPreset(SessionId, preset);
                break;
        }
        RequestFocus();
    }

    private void ReplaceTrigger(ComposerTrigger? trigger, ComposerText replacement)
    {
        if (trigger is null) return;
        Replace(trigger.Range, replacement);
    }

    private void InsertChip(LocalMention mention, string display, ComposerTrigger? trigger)
    {
        if (trigger is null) return;
        CloseMenu();
        Replace(trigger.Range, ComposerText.Chip(mention, display));
    }

    // MARK: History

    private IReadOnlyList<string> HistoryEntries
    {
        get
        {
            var transcript = Host.UserMessages(SessionId).Select(t => Center.TypedCommand(t, SessionId) ?? t).ToList();
            return ComposerHistory.Entries(transcript, Center.Sent(SessionId));
        }
    }

    /// <summary>Up at the first line: the previous message. Returns false when there is none.</summary>
    public bool RecallPrevious()
    {
        if (_history.Previous(HistoryEntries, Exported.Text) is not { } text) return false;
        _replacingText = true;
        try { SetPlainText(text); }
        finally { _replacingText = false; }
        return true;
    }

    /// <summary>Down at the last line while browsing: the next message, then the draft.</summary>
    public bool RecallNext()
    {
        if (!_history.IsBrowsing || _history.Next(HistoryEntries) is not { } text) return false;
        SetPlainText(text);
        return true;
    }

    // MARK: Notices

    /// <summary>Shows a notice above the field; it goes after <see cref="ComposerCenter.NoticeDuration"/>.</summary>
    public void Show(ComposerNotice notice)
    {
        Notice = notice;
        _noticeCancel?.Cancel();
        var cancel = _noticeCancel = new CancellationTokenSource();
        _ = HideNoticeAsync(notice.Id, cancel.Token);
    }

    private async Task HideNoticeAsync(Guid id, CancellationToken cancellation)
    {
        try
        {
            await Task.Delay(Center.NoticeDuration, Center.Time, cancellation);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        if (!cancellation.IsCancellationRequested && Notice?.Id == id) Notice = null;
    }

    // MARK: Background work

    private void Track(Task task)
    {
        if (task.IsCompleted) return;
        lock (_running)
        {
            _running.RemoveAll(t => t.IsCompleted);
            _running.Add(task);
        }
    }

    /// <summary>Completes once the background work the composer started (sends, searches, commands, encodes) has finished.</summary>
    public async Task WhenIdleAsync()
    {
        while (true)
        {
            Task[] pending;
            lock (_running)
            {
                _running.RemoveAll(t => t.IsCompleted);
                pending = [.. _running, .. _encodes.Values.Select(e => e.Task).Where(t => !t.IsCompleted)];
            }
            if (pending.Length == 0) return;
            try { await Task.WhenAll(pending); }
            catch { /* Each task reports its own failure. */ }
        }
    }

    // MARK: Observable plumbing

    private bool Set<TValue>(ref TValue field, TValue value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<TValue>.Default.Equals(field, value)) return false;
        field = value;
        OnPropertyChanged(name);
        return true;
    }

    private void OnPropertyChanged(string? name) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
