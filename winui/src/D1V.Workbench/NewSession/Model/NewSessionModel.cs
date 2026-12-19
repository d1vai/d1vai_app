using System.ComponentModel;
using System.Text.Json;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Workbench.Common;

namespace D1V.Workbench.NewSession;

/// <summary>What a folder's session uses for its D1V environment (NewSessionModel.swift).</summary>
public enum EnvironmentChoice
{
    /// <summary>The folder's own <c>.env</c> (bound to a project, or holding a PAI key).</summary>
    Folder,
    /// <summary>A new project environment, created when the session starts. Needs a D1V account.</summary>
    CreateNew,
    /// <summary>No environment: the account's default environment or a provider profile stands in.</summary>
    WithoutEnvironment,
}

/// <summary>The pure rules of the environment option.</summary>
public static class NewSessionEnvironment
{
    /// <summary>True when the folder's <c>.env</c> is a D1V environment: bound to a project or holding a PAI key.</summary>
    public static bool HasOwnEnvironment(LocalEnvStatus env) => env.EnvFile && (env.IsBound || env.HasPaiKey);

    /// <summary>A folder with its own environment keeps it; any other is offered a new one, so projects do not share databases and keys.</summary>
    public static EnvironmentChoice DefaultChoice(LocalEnvStatus env) => HasOwnEnvironment(env) ? EnvironmentChoice.Folder : EnvironmentChoice.CreateNew;

    /// <summary>Offline (or without an account) a folder without an environment starts with none, since a new one cannot be created.</summary>
    public static EnvironmentChoice DefaultChoice(LocalEnvStatus env, bool cloudAvailable)
    {
        var choice = DefaultChoice(env);
        return !cloudAvailable && choice == EnvironmentChoice.CreateNew ? EnvironmentChoice.WithoutEnvironment : choice;
    }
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
/// worktree, the folder's environment, and starting the session. Runs on the UI thread.
/// Cloud-only work (creating or binding a D1V project environment) needs an account; in this
/// build nobody is signed in, so a folder without an environment starts without one.
/// </summary>
public sealed class NewSessionModel : INotifyPropertyChanged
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
    private EnvironmentChoice? _choiceBeforeOffline;
    private bool _envSupported = true;

    /// <param name="fromOutside">
    /// The page was opened from outside the app's own UI (a d1v:// link, the Explorer verb, a share,
    /// the jump list): it starts in Ask whatever the saved default, and a folder it was given is
    /// only shown until the user confirms it (<see cref="ConfirmFolderAsync"/>): no <c>.env</c>
    /// check, no model catalogue, no daemon call and no file system check about it before that.
    /// </param>
    public NewSessionModel(LocalAgentStore store, ISettingsStore settings, IWorkbenchFileSystem fs, bool cloudAvailable, bool isOnline, bool fromOutside = false)
    {
        _store = store;
        _settings = settings;
        _fs = fs;
        _presets = store.PresetMemory;
        _models = store.ModelMemory;
        FromOutside = fromOutside;
        // A link must never start a session in a remembered Bypass (or Accept Edits) default.
        Preset = fromOutside ? LocalPermissionPreset.Ask : _presets.DefaultPreset;
        CloudAvailable = cloudAvailable;
        IsOnline = isOnline;
    }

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
    public bool Worktree { get; set; }
    public LocalPermissionPreset Preset { get; private set; }
    public LocalModelChoice? Choice { get; private set; }
    public LocalEnvStatus? Env { get; private set; }
    public EnvironmentChoice? EnvironmentChoice { get; private set; }
    public bool IsGitRepository { get; private set; }
    public LocalModelsListResult? Catalog { get; private set; }
    public bool IsSending { get; private set; }
    public bool IsLoading { get; private set; }
    public bool CloudAvailable { get; private set; }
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
    public bool HasOwnEnvironment => Env is { } env && NewSessionEnvironment.HasOwnEnvironment(env);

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
    public static bool NeedsEnvironmentHint(EnvironmentChoice? choice, bool hasOwnEnvironment, LocalModelProvider? provider) =>
        choice == NewSession.EnvironmentChoice.WithoutEnvironment && !hasOwnEnvironment
        && provider is { IsPai: true, AccountDefault: false };

    /// <summary>Why Start is disabled; null when the session can start.</summary>
    public NewSessionBlocker? Blocker
    {
        get
        {
            var state = new NewSessionDraftState
            {
                IsConnected = _store.Connection.IsConnected,
                IsSending = IsSending,
                Folder = Folder,
                Text = Text,
                Env = Env,
                Provider = Provider,
                Worktree = Worktree,
                IsGitRepository = IsGitRepository,
            };
            // Send creates the environment first, which writes a PAI key into the folder.
            if (EnvironmentChoice == NewSession.EnvironmentChoice.CreateNew)
            {
                state = state with { Env = new LocalEnvStatus(true, HasPaiKey: true) };
                if (state.Provider?.IsPai == true) state = state with { Provider = null };
            }
            return state.Blocker;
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
            Env = null;
            EnvironmentChoice = null;
            IsGitRepository = false;
            Worktree = false;
            Raise();
            return;
        }
        var target = NewSessionFolders.Initial(_requestedFolder, Folder ?? stored.FirstOrDefault(), _store.SelectedSession, _store.Sessions);
        _requestedFolder = null;
        if (target is null)
        {
            Raise();
            return;
        }
        await SelectFolderAsync(target);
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
            Env = null;
            EnvironmentChoice = null;
            Notice = null;
            Error = null;
        }
        IsGitRepository = NewSessionFolders.IsGitRepository(path, _store.Sessions, p => _fs.DirectoryExists(p) || _fs.FileExists(p));
        if (!IsGitRepository) Worktree = false;
        Raise();
        await ReloadAsync();
    }

    /// <summary>Reads the folder's environment and model catalogue again.</summary>
    public async Task ReloadAsync()
    {
        if (Folder is not { } folder || !FolderConfirmed) return;
        var generation = ++_loadGeneration;
        if (!_store.Connection.IsConnected) return;
        IsLoading = true;
        Raise();
        var envTask = ReadEnvAsync(folder);
        var catalogTask = _store.LoadCatalogAsync(folder, force: true);
        var env = await envTask;
        var catalog = await catalogTask;
        if (generation != _loadGeneration || folder != Folder) return;
        IsLoading = false;
        UpdateEnv(env);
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

    private async Task<LocalEnvStatus?> ReadEnvAsync(string folder)
    {
        if (!_envSupported) return null;
        try { return await _store.EnvStatusAsync(folder); }
        catch (Exception e)
        {
            if (e.IsMethodNotFound()) _envSupported = false;
            return null;
        }
    }

    /// <summary>Takes a newly read <c>.env</c> status; the choice falls back to the folder's default the first time and whenever the folder's environment changed.</summary>
    public void UpdateEnv(LocalEnvStatus? env)
    {
        var previous = Env;
        Env = env;
        if (env is null)
        {
            EnvironmentChoice = null;
            return;
        }
        var changed = previous?.EnvFile != env.EnvFile || previous?.ProjectId != env.ProjectId || previous?.HasPaiKey != env.HasPaiKey;
        if (EnvironmentChoice is null || changed)
        {
            EnvironmentChoice = NewSessionEnvironment.DefaultChoice(env, CloudAvailable);
            var online = NewSessionEnvironment.DefaultChoice(env);
            _choiceBeforeOffline = online != EnvironmentChoice ? online : null;
        }
        Raise();
    }

    /// <summary>
    /// The cloud became unavailable or available again. A new environment that still has to be
    /// made becomes No Environment (the folder's own <c>.env</c> stays); coming back restores it
    /// unless the user picked another meanwhile.
    /// </summary>
    public void SetCloudAvailable(bool available)
    {
        if (available == CloudAvailable) return;
        CloudAvailable = available;
        if (!available)
        {
            if (EnvironmentChoice == NewSession.EnvironmentChoice.CreateNew)
            {
                _choiceBeforeOffline = EnvironmentChoice;
                EnvironmentChoice = NewSession.EnvironmentChoice.WithoutEnvironment;
            }
        }
        else if (_choiceBeforeOffline is { } previous)
        {
            _choiceBeforeOffline = null;
            if (EnvironmentChoice == NewSession.EnvironmentChoice.WithoutEnvironment) EnvironmentChoice = previous;
        }
        Raise();
    }

    public void SetOnline(bool online)
    {
        if (online == IsOnline) return;
        IsOnline = online;
        if (!online) ResolveChoice();
        Raise();
    }

    /// <summary>Picks the folder's own environment, a new one (needs the cloud) or none.</summary>
    public bool ChooseEnvironment(EnvironmentChoice choice)
    {
        if (choice == NewSession.EnvironmentChoice.CreateNew && !CloudAvailable) return false;
        if (choice == NewSession.EnvironmentChoice.Folder && !HasOwnEnvironment) return false;
        _choiceBeforeOffline = null;
        EnvironmentChoice = choice;
        Raise();
        return true;
    }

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

    /// <summary>
    /// Starts the session and sends the first message in one go. On failure everything stays as
    /// it was. When only the message failed, the session is kept and the text waits in
    /// <see cref="NewSessionDrafts"/> for the session's composer. Returns the new session's id.
    /// </summary>
    public async Task<string?> StartAsync()
    {
        if (Folder is not { } folder || Blocker is not null || !FolderConfirmed) return null;
        if (EnvironmentChoice == NewSession.EnvironmentChoice.CreateNew)
        {
            // Only reachable while signed in, which this build cannot be yet.
            Error = ViewStrings.T("NewSession_CreateEnvNeedsAccount");
            Raise();
            return null;
        }
        IsSending = true;
        Error = null;
        Raise();
        string? returned = null;
        void OnReturned(string sessionId, string text) => returned = text;
        _store.DraftReturned += OnReturned;
        try
        {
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
            var session = await _store.StartSessionAsync(parameters, Text);
            if (returned is { } draft) NewSessionDrafts.Put(session.Id, draft);
            RememberFolder(folder);
            if (Choice is { } choice) _models.Remember(choice);
            Text = "";
            Notice = null;
            return session.Id;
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
