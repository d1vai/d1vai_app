using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json;
using D1V.Core.Client;
using D1V.Core.Account;
using D1V.Core.Composer;
using D1V.Core.Environments;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.NewSession;

/// <summary>What Send did.</summary>
public enum SendStep
{
    /// <summary>Nothing started: blocked, failed, cancelled, or waiting for the merge choice.</summary>
    Nothing,
    Started,
    /// <summary>The environment has to be created first: the page opens the create dialog.</summary>
    NeedsCreate,
}

public sealed record SendResult(SendStep Step, string? SessionId = null)
{
    public static readonly SendResult Nothing = new(SendStep.Nothing);
    public static readonly SendResult NeedsCreate = new(SendStep.NeedsCreate);
}

/// <summary>Stands in where the build has no account: nothing of the cloud is offered then.</summary>
internal sealed class NoAccountEnvironmentApi : IProjectEnvironmentApi
{
    private static AccountApiException Fail() => new(AccountErrorKind.Unauthorized, EnvironmentStrings.SignInAgain);
    public Task<IReadOnlyList<EnvironmentProject>> ListAsync(CancellationToken ct = default) => Task.FromException<IReadOnlyList<EnvironmentProject>>(Fail());
    public Task<CreatedEnvironment> CreateAsync(string name, IReadOnlySet<EnvironmentService> services, CancellationToken ct = default) =>
        Task.FromException<CreatedEnvironment>(Fail());
    public Task<string> ExportAsync(string projectId, CancellationToken ct = default) => Task.FromException<string>(Fail());
}

/// <summary>A provider runs on this PC or the local network, so it works offline.</summary>
public static class LocalProviders
{
    public static bool IsLocal(LocalModelProvider provider)
    {
        if (provider.BaseUrl is not { } url) return false;
        if (KnownProvider.Match(url) is { IsLocal: true }) return true;
        return KnownProvider.HostOf(url) is { } host && LocalNetworkAddress.IsLocal(host);
    }
}

/// <summary>
/// The New Session page (NewSessionModel.swift): the folder (recent folders, a picker, a dropped
/// folder), the first message, model, effort and permission mode (Bypass needs a confirmation),
/// worktree, the folder's environment (<see cref="SessionEnvironmentModel"/>), and starting the
/// session. Runs on the UI thread.
/// </summary>
public sealed class NewSessionModel : INotifyPropertyChanged, IComposerDraftHost
{
    public const string RecentFoldersKey = "localWorkbench.recentFolders";
    /// <summary>When offline, a new session starts on a local or LAN model if one is set up.</summary>
    public const string OfflinePrefersLocalKey = "localWorkbench.offlinePrefersLocalModel";

    private readonly LocalAgentStore _store;
    private readonly ISettingsStore _settings;
    private readonly IWorkbenchFileSystem _fs;
    private readonly PermissionPresetMemory _presets;
    private readonly ModelChoiceMemory _models;
    private int _loadGeneration;
    private string? _requestedFolder;
    private bool? _signedIn;
    /// <summary>The folder and worktree choice of an unsent draft, so it survives leaving the page (the draft itself is the composer's).</summary>
    private static readonly ConditionalWeakTable<LocalAgentStore, DraftPlace> Places = new();

    private sealed class DraftPlace
    {
        public string? Folder;
        public bool Worktree;
        public bool Plan;
    }

    /// <param name="fromOutside">
    /// The page was opened from outside the app's own UI (a d1v:// link, the Explorer verb, a share,
    /// the jump list): it starts in Ask whatever the saved default, and a folder it was given is
    /// only shown until the user confirms it (<see cref="ConfirmFolderAsync"/>): no <c>.env</c>
    /// check, no model catalogue, no daemon call and no file system check about it before that.
    /// </param>
    /// <param name="cloudAvailable">Signed in and online: new or existing project environments need it.</param>
    public NewSessionModel(LocalAgentStore store, ISettingsStore settings, IWorkbenchFileSystem fs, bool cloudAvailable, bool isOnline, bool fromOutside = false,
        IProjectEnvironmentApi? environments = null, IEnvFileStore? envFiles = null)
    {
        _store = store;
        _settings = settings;
        _fs = fs;
        _presets = store.PresetMemory;
        _models = store.ModelMemory;
        FromOutside = fromOutside;
        _plan = Places.TryGetValue(store, out var kept) && kept.Plan;
        // A link must never start a session in a remembered Bypass (or Accept Edits) default.
        Preset = fromOutside ? LocalPermissionPreset.Ask : _presets.DefaultPreset;
        IsOnline = isOnline;
        Environment = new SessionEnvironmentModel(environments ?? new NoAccountEnvironmentApi(), envFiles ?? new AgentEnvFileStore(store), cloudAvailable)
        {
            EnvFileWritten = ReloadCatalogAsync,
        };
        Environment.PropertyChanged += (_, _) => Raise();
    }

    /// <summary>The environment option: the folder's <c>.env</c>, the choice, binding and creating.</summary>
    public SessionEnvironmentModel Environment { get; }

    /// <summary>Opened from a link, the Explorer verb, a share or the jump list.</summary>
    public bool FromOutside { get; }

    /// <summary>False while a folder that came from outside waits for the user to confirm it.</summary>
    public bool FolderConfirmed { get; private set; } = true;

    /// <summary>The folder came from outside and has not been confirmed: show it in full and read nothing about it.</summary>
    public bool AwaitsFolderConfirmation => !FolderConfirmed && Folder is not null;

    /// <summary>The user checked the folder shown: now it is read (environment, models) like any other.</summary>
    public async Task ConfirmFolderAsync()
    {
        if (FolderConfirmed || Folder is not { } folder) return;
        FolderConfirmed = true;
        await SelectFolderAsync(folder);
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public string? Folder { get; private set; }
    public IReadOnlyList<string> Recents { get; private set; } = [];
    public string Text { get; set; } = "";
    private bool _worktree;
    public bool Worktree
    {
        get => _worktree;
        set
        {
            _worktree = value;
            Places.GetOrCreateValue(_store).Worktree = value;
        }
    }
    public LocalPermissionPreset Preset { get; private set; }
    private bool _plan;
    /// <summary>The session starts by planning; for this one only, kept with the unsent draft.</summary>
    public bool ComposerPlan
    {
        get => _plan;
        set
        {
            if (_plan == value) return;
            _plan = value;
            Places.GetOrCreateValue(_store).Plan = value;
            Raise();
        }
    }
    public LocalModelChoice? Choice { get; private set; }
    public LocalEnvStatus? Env => Environment.Status;
    public SessionEnvironmentKind? EnvironmentChoice => Environment.Choice?.Kind;
    public bool IsGitRepository { get; private set; }
    public LocalModelsListResult? Catalog { get; private set; }
    public bool IsSending { get; private set; }
    public bool IsLoading { get; private set; }
    public bool CloudAvailable => Environment.CloudAvailable;
    public bool IsOnline { get; private set; }
    public string? Error { get; set; }
    public string? Notice { get; private set; }

    public bool OfflinePrefersLocal
    {
        get => _settings.Get(OfflinePrefersLocalKey) != "false";
        set => _settings.SetBool(OfflinePrefersLocalKey, value);
    }

    public LocalModelProvider? Provider => Catalog?.Provider(Choice?.Provider);
    public LocalModelInfo? Model => Choice is { } c ? Provider?.Model(c.Model) : null;
    public bool SupportsOptions => _store.SupportsOptions == true;
    public bool BypassAccepted => _presets.BypassAccepted;
    public bool HasOwnEnvironment => Environment.HasOwnEnvironment;

    // MARK: Composer (the first message is the sessions' own composer)

    /// <summary>The composer holding the first message and its attachments; none in a headless use of the model.</summary>
    public ComposerSessionState? Composer { get; private set; }

    /// <summary>Takes over the draft composer, with whatever was typed or attached before the page was left.</summary>
    public void AttachComposer(ComposerSessionState composer)
    {
        Composer = composer;
        composer.DraftHost = this;
        Text = composer.Exported.Text;
        _attachmentCount = composer.Attachments.Count;
        Raise();
    }

    private int _attachmentCount;

    /// <summary>Enter in the field with something to send.</summary>
    public event Action? SubmitRequested;
    /// <summary><c>/mode</c> picked Bypass Permissions, which needs the user's confirmation.</summary>
    public event Action? BypassRequested;

    // Nothing in a folder from outside is read (not even for @) before it is confirmed.
    string? IComposerDraftHost.ComposerFolder => FolderConfirmed ? Folder : null;
    LocalModelsListResult? IComposerDraftHost.ComposerCatalog => Catalog;
    LocalModelChoice? IComposerDraftHost.ComposerChoice => Choice;
    LocalPermissionPreset IComposerDraftHost.ComposerPreset => Preset;
    void IComposerDraftHost.ComposerPick(LocalModelChoice choice) => Pick(choice);

    void IComposerDraftHost.ComposerPick(LocalPermissionPreset preset)
    {
        if (!PickPreset(preset)) BypassRequested?.Invoke();
    }

    void IComposerDraftHost.ComposerCyclePreset() => PickPreset(Preset.Next(BypassAccepted && !FromOutside));

    void IComposerDraftHost.ComposerDraftChanged(ComposerSessionState state)
    {
        var wasEmpty = Text.Trim().Length == 0;
        var attachments = state.Attachments.Count;
        Text = state.Exported.Text;
        // Typing changes nothing else the page shows.
        if (wasEmpty == (Text.Trim().Length == 0) && attachments == _attachmentCount) return;
        _attachmentCount = attachments;
        Raise();
    }

    void IComposerDraftHost.ComposerSubmit() => SubmitRequested?.Invoke();

    void IComposerDraftHost.ComposerDroppedFolder(string path) => _ = SelectFolderAsync(path);

    /// <summary>Choosing a new environment needs the cloud: say so next to the option.</summary>
    public OnlineGate NewEnvironmentGate => OnlineGates.Make(true, CloudAvailable ? CloudAvailability.Available : IsOnline ? CloudAvailability.SignedOut : CloudAvailability.Offline);

    /// <summary>The folder has no environment of its own and starts without one: D1V models need an environment, so the user is told to pick a provider profile or a local model.</summary>
    public bool ShowsNoEnvironmentHint => NeedsEnvironmentHint(EnvironmentChoice, HasOwnEnvironment, Provider);

    /// <summary>
    /// True when "D1V models need an environment" applies: the session starts without an environment
    /// (none of the folder's own) and the chosen model is a D1V-hosted one (the PAI provider) that
    /// has no account default to stand in. Another provider (a profile, a custom OpenAI-compatible
    /// endpoint, a local model) needs no D1V environment, and with no model chosen there is nothing to say.
    /// </summary>
    public static bool NeedsEnvironmentHint(SessionEnvironmentKind? choice, bool hasOwnEnvironment, LocalModelProvider? provider) =>
        choice == SessionEnvironmentKind.None && !hasOwnEnvironment
        && provider is { IsPai: true, AccountDefault: false };

    /// <summary>Why Start is disabled; null when the session can start.</summary>
    public NewSessionBlocker? Blocker
    {
        get
        {
            var state = new NewSessionDraftState
            {
                IsConnected = _store.Connection.IsConnected,
                IsSending = IsSending || Composer?.IsSending == true,
                HasAttachments = Composer is { Attachments.Count: > 0 },
                Folder = Folder,
                Text = Text,
                Env = Env,
                Provider = Provider,
                Worktree = Worktree,
                IsGitRepository = IsGitRepository,
            };
            // Where Send sets the environment up first, that writes a PAI key into the folder.
            return Environment.ForSend(state).Blocker;
        }
    }

    public bool CanStart => Blocker is null && FolderConfirmed;

    // MARK: Folder

    /// <summary>Asks the page to switch to <paramref name="path"/> when it next prepares (a sidebar folder menu, a dropped folder, d1v://new?folder=).</summary>
    public void Request(string path) => _requestedFolder = path;

    /// <summary>Called when the page shows: picks the folder and reads its environment and models.</summary>
    public async Task PrepareAsync()
    {
        var stored = RefreshRecents();
        if (FromOutside && _requestedFolder is { } outside && Folder is null)
        {
            // From a link: shown, not touched, until the user confirms it.
            _requestedFolder = null;
            Folder = outside;
            FolderConfirmed = false;
            IsGitRepository = false;
            Worktree = false;
            Raise();
            return;
        }
        // An unsent draft stays with the folder it was written for.
        var place = !FromOutside && _requestedFolder is null && Folder is null && (Text.Length > 0 || _attachmentCount > 0)
            && Places.TryGetValue(_store, out var kept) && kept.Folder is not null ? kept : null;
        var keptWorktree = place?.Worktree == true;
        var target = NewSessionFolders.Initial(_requestedFolder, Folder ?? place?.Folder ?? stored.FirstOrDefault(), _store.SelectedSession, _store.Sessions);
        _requestedFolder = null;
        if (target is null)
        {
            Raise();
            return;
        }
        await SelectFolderAsync(target);
        if (keptWorktree && IsGitRepository)
        {
            Worktree = true;
            Raise();
        }
    }

    /// <summary>The stored recent folders (last used first).</summary>
    public IReadOnlyList<string> StoredRecents
    {
        get
        {
            try
            {
                if (_settings.Get(RecentFoldersKey) is { Length: > 0 } json)
                    return JsonSerializer.Deserialize<List<string>>(json) ?? [];
            }
            catch (JsonException) { }
            return [];
        }
    }

    private void RememberFolder(string folder)
    {
        var list = StoredRecents.Where(f => !string.Equals(f, folder, StringComparison.OrdinalIgnoreCase)).Prepend(folder).Take(10).ToList();
        _settings.Set(RecentFoldersKey, JsonSerializer.Serialize(list));
    }

    public IReadOnlyList<string> RefreshRecents()
    {
        var stored = StoredRecents;
        Recents = NewSessionFolders.Recents(stored, _store.Sessions, _fs.DirectoryExists);
        Raise();
        return stored;
    }

    /// <summary>Switches to a folder the user chose (recents, picker, drop, sidebar) and reads what the daemon knows about it.</summary>
    public async Task SelectFolderAsync(string path)
    {
        // Choosing a folder in the page is the user's own choice: it needs no further confirmation.
        FolderConfirmed = true;
        path = NewSessionFolders.Normalize(path);
        if (path != Folder)
        {
            Folder = path;
            Notice = null;
            Error = null;
        }
        IsGitRepository = NewSessionFolders.IsGitRepository(path, _store.Sessions, p => _fs.DirectoryExists(p) || _fs.FileExists(p));
        if (!IsGitRepository) Worktree = false;
        Places.GetOrCreateValue(_store).Folder = path;
        Raise();
        await ReloadAsync();
    }

    /// <summary>Reads the folder's environment and model catalogue again.</summary>
    public async Task ReloadAsync()
    {
        if (Folder is not { } folder || !FolderConfirmed) return;
        var generation = ++_loadGeneration;
        // Forgets the previous folder's environment at once, then reads this one's.
        var envTask = Environment.SetFolderAsync(folder);
        if (!_store.Connection.IsConnected) return;
        IsLoading = true;
        Raise();
        var catalogTask = _store.LoadCatalogAsync(folder, force: true);
        await envTask;
        var catalog = await catalogTask;
        if (generation != _loadGeneration || folder != Folder) return;
        IsLoading = false;
        Catalog = catalog;
        ResolveChoice();
        Raise();
    }

    /// <summary>
    /// Takes a newer catalogue of the folder that someone else loaded (Settings after a provider was
    /// added or removed), so the model menu shows the new models without reopening the page.
    /// </summary>
    public void AdoptStoreCatalog()
    {
        if (Folder is not { } folder || IsLoading) return;
        if (!_store.ModelCatalogs.TryGetValue(folder, out var latest) || ReferenceEquals(latest, Catalog)) return;
        Catalog = latest;
        ResolveChoice();
        Raise();
    }

    /// <summary>After <c>.env</c> was written: the folder's models may be others now.</summary>
    private async Task ReloadCatalogAsync()
    {
        if (Folder is not { } folder) return;
        var catalog = await _store.LoadCatalogAsync(folder, force: true);
        if (catalog is null || folder != Folder) return;
        Catalog = catalog;
        ResolveChoice();
        Raise();
    }

    /// <summary>Offline or signed out, an environment still to be made or bound becomes No Environment.</summary>
    public void SetCloudAvailable(bool available) => Environment.SetCloudAvailable(available);

    /// <summary>The account changed: signing out also forgets the projects and any variables held.</summary>
    public void SetAccount(bool signedIn, bool cloudAvailable)
    {
        Environment.SetCloudAvailable(cloudAvailable);
        if (_signedIn == true && !signedIn) Environment.Reset();
        _signedIn = signedIn;
    }

    public void SetOnline(bool online)
    {
        if (online == IsOnline) return;
        IsOnline = online;
        if (!online) ResolveChoice();
        Raise();
    }

    /// <summary>Picks the folder's own environment, a new one (needs the cloud) or none.</summary>
    public bool ChooseEnvironment(SessionEnvironmentChoice choice) => Environment.Choose(choice);

    // MARK: Model and permissions

    /// <summary>Keeps the current choice when the catalogue still offers it, else the remembered one; offline, a local model if the setting asks for it.</summary>
    private void ResolveChoice()
    {
        if (Catalog is not { } catalog)
        {
            Choice = null;
            return;
        }
        if (Choice is { } current && catalog.Provider(current.Provider) is { Available: true } provider && provider.Model(current.Model) is not null
            && (IsOnline || !OfflinePrefersLocal || LocalProviders.IsLocal(provider) || !catalog.Providers.Any(p => p.Available && LocalProviders.IsLocal(p))))
            return;
        Choice = _models.InitialChoice(catalog);
        if (!IsOnline && OfflinePrefersLocal && (Provider is null || !LocalProviders.IsLocal(Provider))
            && catalog.Providers.FirstOrDefault(p => p.Available && !p.Models.IsEmpty && LocalProviders.IsLocal(p)) is { } local)
            Choice = _models.Choice(local, catalog);
    }

    public void Pick(LocalModelChoice choice)
    {
        Choice = choice;
        _models.Remember(choice);
        Raise();
    }

    public void PickModel(LocalModelInfo model, LocalModelProvider provider) => Pick(_models.Pick(model, provider, Choice?.Effort));

    public void PickEffort(LocalEffort effort)
    {
        if (Choice is null || Model?.SupportsEffort != true) return;
        Pick(Choice with { Effort = effort });
    }

    /// <summary>Applies a permission mode; false when Bypass Permissions needs the user's confirmation first (then <see cref="ConfirmBypass"/>).</summary>
    public bool PickPreset(LocalPermissionPreset preset)
    {
        // From outside, Bypass is confirmed (Windows Hello) every time, even when it was accepted before.
        if (preset == LocalPermissionPreset.FullAccess && FromOutside) return false;
        var outcome = _presets.Choose(preset, forNewSession: true);
        if (outcome.NeedsConfirmation) return false;
        Preset = outcome.Applied!.Value;
        Raise();
        return true;
    }

    public void ConfirmBypass()
    {
        _presets.ConfirmBypass();
        Preset = LocalPermissionPreset.FullAccess;
        Raise();
    }

    // MARK: Send

    /// <summary>Send: sets the folder's environment up first where the choice needs it, then starts.</summary>
    public async Task<SendResult> SendAsync()
    {
        if (!CanStart) return SendResult.Nothing;
        return Environment.StartStep switch
        {
            SessionStartStep.Create => SendResult.NeedsCreate,
            SessionStartStep.Bind => await ContinueAsync(await Environment.BindAsync(Environment.Choice!.Project!, thenStart: true)),
            _ => Started(await StartSessionAsync()),
        };
    }

    /// <summary>After an environment step (create, bind, merge, retry): starts when it says so.</summary>
    public async Task<SendResult> ContinueAsync(EnvironmentOutcome outcome) =>
        outcome.StartSession ? Started(await StartSessionAsync()) : SendResult.Nothing;

    private static SendResult Started(string? id) => id is null ? SendResult.Nothing : new SendResult(SendStep.Started, id);

    /// <summary>Starts at once where the environment needs no step first (<see cref="SendAsync"/> does them).</summary>
    public async Task<string?> StartAsync() => Environment.StartStep == SessionStartStep.None ? await StartSessionAsync() : null;

    /// <summary>
    /// Starts the session and sends the first message in one go. On failure everything stays as
    /// it was. When only the message failed, the session is kept and the text waits in
    /// <see cref="NewSessionDrafts"/> for the session's composer. Returns the new session's id.
    /// </summary>
    private async Task<string?> StartSessionAsync()
    {
        if (Folder is not { } folder || Blocker is not null || !FolderConfirmed) return null;
        IsSending = true;
        Error = null;
        Raise();
        var composer = Composer;
        string? returned = null;
        void OnReturned(string sessionId, string text) => returned = text;
        _store.DraftReturned += OnReturned;
        try
        {
            // Images finish encoding and a custom command of the folder is expanded first.
            var message = composer is null
                ? new ComposerOutgoingMessage(Text, null, ValueList<LocalAttachment>.Empty, ValueList<LocalMention>.Empty)
                : await composer.OutgoingMessageAsync(folder);
            var options = SupportsOptions;
            var parameters = new LocalSessionsCreateParams
            {
                Cwd = folder,
                Preset = Preset,
                Provider = Choice?.Provider,
                Model = Choice?.Model,
                Effort = options ? Choice?.Effort : null,
                Worktree = options && Worktree && IsGitRepository ? true : null,
            };
            var session = await _store.StartSessionAsync(parameters, message.Text, message.Attachments, message.Mentions, ComposerPlan);
            if (returned is { } draft)
            {
                // The message did not go: it waits in the new session's composer, attachments and all.
                if (composer is null) NewSessionDrafts.Put(session.Id, draft);
                else
                {
                    var held = composer.Center.State(session.Id, _store);
                    held.AdoptDraft(composer);
                    held.Error = _store.DraftReturnedReason;
                }
            }
            else composer?.DraftStarted(message, session.Id);
            RememberFolder(folder);
            if (Choice is { } choice) _models.Remember(choice);
            Places.Remove(_store);
            _plan = false;
            Text = "";
            _attachmentCount = 0;
            Notice = null;
            return session.Id;
        }
        catch (ComposerDraftException e)
        {
            Error = e.Message;
            return null;
        }
        catch (Exception e)
        {
            Error = LocalAgentStore.Message(e);
            return null;
        }
        finally
        {
            _store.DraftReturned -= OnReturned;
            IsSending = false;
            Raise();
        }
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}

/// <summary>
/// First messages that a new session was started with but that could not be sent: the session's
/// composer takes its draft from here when it first shows (the composer may not exist yet when
/// the store's DraftReturned fires).
/// </summary>
public static class NewSessionDrafts
{
    private static readonly Dictionary<string, string> Drafts = new(StringComparer.Ordinal);

    /// <summary>Raised with the session id when a draft is waiting.</summary>
    public static event Action<string>? Waiting;

    public static void Put(string sessionId, string text)
    {
        lock (Drafts) Drafts[sessionId] = text;
        Waiting?.Invoke(sessionId);
    }

    /// <summary>The waiting draft of a session, removed; null when there is none.</summary>
    public static string? Take(string sessionId)
    {
        lock (Drafts) return Drafts.Remove(sessionId, out var text) ? text : null;
    }
}
