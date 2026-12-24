using System.ComponentModel;
using D1V.Core.Client;
using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Core.Environments;

public enum EnvironmentActivity { Idle, Binding, Creating, Writing }

/// <summary>
/// The environment option of the New Session page (the environment half of NewSessionModel.swift):
/// the folder's <c>.env</c> status, the choice, and binding or creating a project environment with
/// the merge into <c>.env</c>. Lives on the UI thread. A failed step never leaves a partly written
/// <c>.env</c>: the file is only written by one atomic <c>env.merge</c> once every variable is here.
/// </summary>
public sealed class SessionEnvironmentModel : INotifyPropertyChanged
{
    private readonly IProjectEnvironmentApi _api;
    private readonly IEnvFileStore _files;
    private CancellationTokenSource? _work;
    private SessionEnvironmentChoice? _choiceBeforeOffline;
    private Func<Task<EnvironmentOutcome>>? _retry;
    private bool _startAfterMerge;
    private string? _createdProjectId;
    private string _activityName = "";
    private int _readGeneration;
    private int _account;

    public SessionEnvironmentModel(IProjectEnvironmentApi api, IEnvFileStore files, bool cloudAvailable = true)
    {
        _api = api;
        _files = files;
        CloudAvailable = cloudAvailable;
        Projects = new EnvironmentProjectList(api);
        Projects.PropertyChanged += (_, _) => Raise();
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary><c>.env</c> was written: the page reads models again. Awaited before a session starts.</summary>
    public Func<Task>? EnvFileWritten { get; set; }

    public EnvironmentProjectList Projects { get; }
    public string? Folder { get; private set; }
    /// <summary>The folder's <c>.env</c>, when the daemon could say.</summary>
    public LocalEnvStatus? Status { get; private set; }
    /// <summary>Null until <see cref="Status"/> is known or the user picked.</summary>
    public SessionEnvironmentChoice? Choice { get; private set; }
    public bool CloudAvailable { get; private set; }
    /// <summary>False once the daemon answered <c>method_not_found</c> to <c>env.*</c>.</summary>
    public bool IsSupported { get; private set; } = true;
    public EnvironmentActivity Activity { get; private set; }
    public bool IsBusy => Activity != EnvironmentActivity.Idle;
    /// <summary>True while a request to d1v.ai runs; writing the file cannot be cancelled.</summary>
    public bool CanCancel => Activity is EnvironmentActivity.Binding or EnvironmentActivity.Creating;
    public PendingEnvMerge? PendingMerge { get; private set; }
    public string? Error { get; private set; }
    public string? Notice { get; private set; }
    public bool CanRetry => _retry is not null && !IsBusy;

    // MARK: Derived

    public bool HasOwnEnvironment => Status is { } env && SessionEnvironmentRules.HasOwnEnvironment(env);

    public SessionStartStep StartStep => Choice?.Kind switch
    {
        SessionEnvironmentKind.CreateNew => SessionStartStep.Create,
        SessionEnvironmentKind.Existing => SessionStartStep.Bind,
        _ => SessionStartStep.None,
    };

    /// <summary>The existing project picked for a folder without an environment: the page recommends a new one instead.</summary>
    public EnvironmentProject? IsolationWarning =>
        Choice is { Kind: SessionEnvironmentKind.Existing, Project: { } project } && !HasOwnEnvironment && project.Id != _createdProjectId
            ? project : null;

    public bool ShowsCreatesOnStartNote => Choice?.Kind == SessionEnvironmentKind.CreateNew;
    public bool ShowsFolderOption => IsSupported && HasOwnEnvironment;
    public bool ShowsNoneOption => IsSupported && Status is not null && !HasOwnEnvironment;
    public bool CanCreateOrChoose => IsSupported && CloudAvailable && Folder is not null && !IsBusy;
    public bool CanShowEnvFile => Status?.EnvFile == true;
    public string? EnvFilePath => Folder is { } folder && CanShowEnvFile ? Path.Combine(folder, ".env") : null;
    /// <summary>The project the picker checks: the one picked, else the folder's own.</summary>
    public string? SelectedProjectId => Choice?.Kind == SessionEnvironmentKind.Existing ? Choice.Project?.Id : Status?.ProjectId;

    /// <summary>The text of the environment button.</summary>
    public string Title
    {
        get
        {
            if (ProgressText is { } progress) return progress;
            if (!IsSupported) return EnvironmentStrings.EnvironmentUnknown;
            if (Choice is { Kind: SessionEnvironmentKind.Existing, Project: { } project }) return project.Name;
            if (Status is not { } env) return EnvironmentStrings.EnvironmentPlaceholder;
            if (Choice?.Kind == SessionEnvironmentKind.CreateNew) return EnvironmentStrings.NewEnvironment;
            if (Choice?.Kind == SessionEnvironmentKind.None) return EnvironmentStrings.NoEnvironment;
            if (env.ProjectId is { Length: > 0 } id) return Projects.Find(id)?.Name ?? EnvironmentStrings.ProjectFallbackName(id);
            return env.EnvFile ? EnvironmentStrings.FolderEnv : EnvironmentStrings.NoEnvironment;
        }
    }

    public string? ProgressText => Activity switch
    {
        EnvironmentActivity.Binding => EnvironmentStrings.Binding(_activityName),
        EnvironmentActivity.Creating => EnvironmentStrings.Creating(_activityName),
        EnvironmentActivity.Writing => EnvironmentStrings.Writing,
        _ => null,
    };

    /// <summary>
    /// The page's Send state as it will be once the environment step has run: that step writes a
    /// PAI key into the folder, so a missing one (or an unavailable PAI provider) does not block Send.
    /// </summary>
    public NewSessionDraftState ForSend(NewSessionDraftState state)
    {
        if (IsBusy) return state with { IsSending = true };
        if (StartStep == SessionStartStep.None) return state;
        return state with { Env = new LocalEnvStatus(true, HasPaiKey: true), Provider = state.Provider?.IsPai == true ? null : state.Provider };
    }

    // MARK: Folder and status

    /// <summary>Switches folders and reads the new one's <c>.env</c> status. Running work finishes in its own folder.</summary>
    public async Task SetFolderAsync(string? folder)
    {
        if (folder != Folder)
        {
            Folder = folder;
            Status = null;
            Choice = null;
            _choiceBeforeOffline = null;
            _createdProjectId = null;
            PendingMerge = null;
            ClearMessages();
            Raise();
        }
        await ReloadAsync();
    }

    public async Task ReloadAsync()
    {
        if (Folder is not { } folder) return;
        var generation = ++_readGeneration;
        LocalEnvStatus? status = null;
        try
        {
            status = await _files.StatusAsync(folder);
            IsSupported = true;
        }
        catch (Exception e)
        {
            if (e.IsMethodNotFound()) IsSupported = false;
        }
        if (generation != _readGeneration || folder != Folder) return;
        UpdateStatus(status);
    }

    /// <summary>The choice goes back to the folder's default the first time, and whenever the folder's environment changed.</summary>
    public void UpdateStatus(LocalEnvStatus? status)
    {
        var previous = Status;
        Status = status;
        var changed = previous?.EnvFile != status?.EnvFile || previous?.ProjectId != status?.ProjectId || previous?.HasPaiKey != status?.HasPaiKey;
        if (status is null)
        {
            // A project picked while the status is unknown stays picked.
            if (Choice?.Kind != SessionEnvironmentKind.Existing) Choice = null;
        }
        else if (Choice is null || (changed && previous is not null))
        {
            Choice = SessionEnvironmentRules.DefaultChoice(status, CloudAvailable);
            var online = SessionEnvironmentRules.DefaultChoice(status, true);
            _choiceBeforeOffline = online != Choice ? online : null;
        }
        Raise();
    }

    /// <summary>
    /// Offline (or signed out), an environment still to be made or bound becomes No Environment;
    /// coming back restores it unless the user picked another meanwhile.
    /// </summary>
    public void SetCloudAvailable(bool available)
    {
        if (available == CloudAvailable) return;
        CloudAvailable = available;
        if (!available)
        {
            if (StartStep != SessionStartStep.None)
            {
                _choiceBeforeOffline = Choice;
                Choice = SessionEnvironmentChoice.WithoutEnvironment;
            }
        }
        else if (_choiceBeforeOffline is { } previous)
        {
            _choiceBeforeOffline = null;
            if (Choice?.Kind == SessionEnvironmentKind.None) Choice = previous;
        }
        Raise();
    }

    // MARK: Choice

    /// <summary>Picks the folder's own environment, a new one or none. For an existing project use <see cref="PickProjectAsync"/>.</summary>
    public bool Choose(SessionEnvironmentChoice choice)
    {
        if (choice.Kind == SessionEnvironmentKind.Folder && !HasOwnEnvironment) return false;
        if (choice.Kind is SessionEnvironmentKind.CreateNew or SessionEnvironmentKind.Existing && !CloudAvailable) return false;
        _choiceBeforeOffline = null;
        Choice = choice;
        Raise();
        return true;
    }

    /// <summary>
    /// The picker's choice. A folder with its own environment (or an unknown status) is bound at
    /// once; a folder without one only records it, and the page shows <see cref="IsolationWarning"/>.
    /// </summary>
    public async Task<EnvironmentOutcome> PickProjectAsync(EnvironmentProject project)
    {
        if (Status is not null && !HasOwnEnvironment)
        {
            Choose(SessionEnvironmentChoice.Existing(project));
            return new(EnvironmentOutcomeKind.Ignored);
        }
        return await BindAsync(project);
    }

    // MARK: Bind, create, merge

    /// <summary>Binds the folder to <paramref name="project"/>: reads its variables, then merges them.</summary>
    public Task<EnvironmentOutcome> BindAsync(EnvironmentProject project, bool thenStart = false)
    {
        if (Folder is not { } folder || IsBusy || !CloudAvailable) return Ignored();
        return BindAsync(folder, project, thenStart, created: false);
    }

    private async Task<EnvironmentOutcome> BindAsync(string folder, EnvironmentProject project, bool thenStart, bool created)
    {
        var account = _account;
        var work = Begin(EnvironmentActivity.Binding, project.Name);
        try
        {
            var export = await _api.ExportAsync(project.Id, work.Token);
            work.Token.ThrowIfCancellationRequested();
            var variables = CloudEnvironmentVariables.FromExport(export, project.Id);
            return await OfferAsync(folder, project.Id, project.Name, variables, thenStart);
        }
        catch (Exception e)
        {
            if (account != _account || EnvironmentErrors.IsCancellation(e, work.Token)) return new(EnvironmentOutcomeKind.Cancelled);
            var reason = EnvironmentErrors.Message(e);
            return Failed(created ? EnvironmentStrings.CreatedButNotRead(project.Name, reason) : EnvironmentStrings.ReadFailed(project.Name, reason),
                () => BindAsync(folder, project, thenStart, created));
        }
        finally { End(work); }
    }

    /// <summary>Creates a project environment with <paramref name="services"/>, then merges its variables into the folder.</summary>
    public async Task<EnvironmentOutcome> CreateAsync(string name, IReadOnlySet<EnvironmentService> services, bool thenStart = false)
    {
        name = name.Trim();
        if (Folder is not { } folder || IsBusy || !CloudAvailable || name.Length == 0 || !EnvironmentServices.IsValid(services)) return await Ignored();
        var selection = new HashSet<EnvironmentService>(services);
        Choice = SessionEnvironmentChoice.CreateNew;
        _choiceBeforeOffline = null;
        var account = _account;
        var work = Begin(EnvironmentActivity.Creating, name);
        EnvironmentProject? project = null;
        try
        {
            var result = await _api.CreateAsync(name, selection, work.Token);
            if (account != _account) return new(EnvironmentOutcomeKind.Cancelled);
            project = result.Project;
            // From here the project exists: a retry or the next Send binds it instead of creating another.
            Projects.Upsert(project);
            _createdProjectId = project.Id;
            if (folder == Folder) Choice = SessionEnvironmentChoice.Existing(project);

            var variables = CloudEnvironmentVariables.Variables(result.Variables, project.Id);
            if (result.Variables.IsEmpty)
            {
                try { variables = CloudEnvironmentVariables.FromExport(await _api.ExportAsync(project.Id, work.Token), project.Id); }
                catch (Exception e)
                {
                    if (account != _account || EnvironmentErrors.IsCancellation(e, work.Token)) return new(EnvironmentOutcomeKind.Cancelled);
                    // Unlike the Mac, nothing is written: .env never gets the project id without its keys.
                    return Failed(EnvironmentStrings.CreatedButNotRead(project.Name, EnvironmentErrors.Message(e)),
                        () => BindAsync(folder, result.Project, thenStart, created: true));
                }
            }
            work.Token.ThrowIfCancellationRequested();
            return await OfferAsync(folder, project.Id, project.Name, variables, thenStart);
        }
        catch (Exception e)
        {
            if (account != _account) return new(EnvironmentOutcomeKind.Cancelled);
            if (EnvironmentErrors.IsCancellation(e, work.Token))
            {
                if (project is null)
                {
                    Notice = EnvironmentStrings.MayHaveBeenCreated;
                    _ = Projects.LoadAsync(force: true);
                }
                return new(EnvironmentOutcomeKind.Cancelled);
            }
            if (project is { } made)
                return Failed(EnvironmentStrings.CreatedButNotRead(made.Name, EnvironmentErrors.Message(e)),
                    () => BindAsync(folder, made, thenStart, created: true));
            var message = EnvironmentStrings.CreateFailed(EnvironmentErrors.Message(e));
            // No answer, or one that could not be read: the server may have made the project anyway.
            if (e is Account.AccountApiException { Kind: Account.AccountErrorKind.Transport or Account.AccountErrorKind.Decoding })
            {
                _ = Projects.LoadAsync(force: true);
                return Failed(message + " " + EnvironmentStrings.MayHaveBeenCreated, null);
            }
            return Failed(message, () => CreateAsync(name, selection, thenStart));
        }
        finally { End(work); }
    }

    /// <summary>Merges at once into a folder without <c>.env</c>; otherwise asks first.</summary>
    private async Task<EnvironmentOutcome> OfferAsync(string folder, string projectId, string projectName,
        ValueList<LocalEnvMergeVariable> variables, bool thenStart)
    {
        // From here nothing can be cancelled; only a sign-out still stops the write.
        var account = _account;
        Activity = EnvironmentActivity.Writing;
        Raise();
        LocalEnvStatus status;
        try { status = await _files.StatusAsync(folder); }
        catch (Exception e)
        {
            return Failed(WriteError(e), () => RetryOfferAsync(folder, projectId, projectName, variables, thenStart));
        }
        if (account != _account) return new(EnvironmentOutcomeKind.Cancelled);
        var pending = new PendingEnvMerge(folder, projectId, projectName, variables, status.KeyNames);
        if (status.EnvFile)
        {
            PendingMerge = pending;
            _startAfterMerge = thenStart;
            return new(EnvironmentOutcomeKind.NeedsMergeChoice);
        }
        return await WriteAsync(pending, LocalEnvMergeMode.Fill, thenStart);
    }

    private async Task<EnvironmentOutcome> RetryOfferAsync(string folder, string projectId, string projectName,
        ValueList<LocalEnvMergeVariable> variables, bool thenStart)
    {
        var work = Begin(EnvironmentActivity.Writing, projectName);
        try { return await OfferAsync(folder, projectId, projectName, variables, thenStart); }
        finally { End(work); }
    }

    /// <summary>The merge dialog's "Write .env".</summary>
    public async Task<EnvironmentOutcome> MergeAsync(LocalEnvMergeMode mode)
    {
        if (PendingMerge is not { } pending || IsBusy) return await Ignored();
        var thenStart = _startAfterMerge;
        PendingMerge = null;
        var work = Begin(EnvironmentActivity.Writing, pending.ProjectName);
        try { return await WriteAsync(pending, mode, thenStart); }
        finally { End(work); }
    }

    private async Task<EnvironmentOutcome> WriteAsync(PendingEnvMerge pending, LocalEnvMergeMode mode, bool thenStart)
    {
        var account = _account;
        Activity = EnvironmentActivity.Writing;
        Raise();
        LocalEnvMergeResult result;
        try { result = await _files.MergeAsync(pending.Folder, pending.Variables, mode); }
        catch (Exception e)
        {
            if (account != _account) return new(EnvironmentOutcomeKind.Cancelled);
            // The variables stay in memory for Retry only, and go with the next message, folder or sign-out.
            return Failed(WriteError(e), async () =>
            {
                PendingMerge = pending;
                _startAfterMerge = thenStart;
                return await MergeAsync(mode);
            });
        }
        IsSupported = true;
        if (account != _account) return new(EnvironmentOutcomeKind.Written);
        Notice = EnvironmentStrings.Merged(pending.ProjectName, result.Added.Count, result.Replaced.Count, result.Kept.Count);
        if (pending.Folder != Folder) return new(EnvironmentOutcomeKind.Written);
        await ReloadAsync();
        if (HasOwnEnvironment) Choice = SessionEnvironmentChoice.Folder;
        if (EnvFileWritten is { } written)
        {
            // The variables are in .env; a page that cannot reload its models does not undo that.
            try { await written(); }
            catch (Exception) { }
        }
        return new(EnvironmentOutcomeKind.Written, thenStart && pending.Folder == Folder);
    }

    /// <summary>The merge dialog's Cancel: nothing is written and no session starts.</summary>
    public void DismissMerge()
    {
        PendingMerge = null;
        _startAfterMerge = false;
        Raise();
    }

    /// <summary>Runs the failed step again (without creating a second project).</summary>
    public Task<EnvironmentOutcome> RetryAsync()
    {
        if (_retry is not { } retry || IsBusy) return Ignored();
        ClearMessages();
        return retry();
    }

    /// <summary>Cancels a running request to d1v.ai. A creation the server already accepted still happens there.</summary>
    public void Cancel()
    {
        if (CanCancel) _work?.Cancel();
    }

    public void DismissError()
    {
        ClearMessages();
        Raise();
    }

    /// <summary>Sign-out or account switch: stops work and forgets the projects and any variables held.</summary>
    public void Reset()
    {
        _account++;
        _work?.Cancel();
        PendingMerge = null;
        _startAfterMerge = false;
        _createdProjectId = null;
        _choiceBeforeOffline = null;
        Choice = Status is { } env ? SessionEnvironmentRules.DefaultChoice(env, CloudAvailable) : null;
        Projects.Reset();
        ClearMessages();
        Raise();
    }

    // MARK: Helpers

    private static Task<EnvironmentOutcome> Ignored() => Task.FromResult(new EnvironmentOutcome(EnvironmentOutcomeKind.Ignored));

    private CancellationTokenSource Begin(EnvironmentActivity activity, string name)
    {
        var work = new CancellationTokenSource();
        _work = work;
        Activity = activity;
        _activityName = name;
        ClearMessages();
        Raise();
        return work;
    }

    private void End(CancellationTokenSource work)
    {
        if (ReferenceEquals(_work, work))
        {
            _work = null;
            Activity = EnvironmentActivity.Idle;
            Raise();
        }
        work.Dispose();
    }

    private string WriteError(Exception e)
    {
        if (!e.IsMethodNotFound()) return EnvironmentStrings.WriteFailed(EnvironmentErrors.Message(e));
        IsSupported = false;
        return EnvironmentStrings.WriteUnsupported;
    }

    private EnvironmentOutcome Failed(string message, Func<Task<EnvironmentOutcome>>? retry)
    {
        Error = message;
        _retry = retry;
        Raise();
        return new(EnvironmentOutcomeKind.Failed);
    }

    private void ClearMessages()
    {
        Error = null;
        Notice = null;
        _retry = null;
    }

    private void Raise() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null));
}
