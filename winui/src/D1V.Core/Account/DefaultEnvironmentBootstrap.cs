using D1V.Core.Client;
using D1V.Core.Options;
using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Account;

/// <summary>Identifies this PC to the default-environment bootstrap (DeviceIdentity.swift).</summary>
public interface IDeviceIdentity
{
    /// <summary>8 lowercase hex characters derived from the machine; the same after sign-out, restart and reinstall. Never the machine id itself.</summary>
    string Tag { get; }
    /// <summary>The computer's name, for the project name only. Matching never depends on it.</summary>
    string DisplayName { get; }
}

/// <summary>A fixed identity (tests, demo mode).</summary>
public sealed record FixedDeviceIdentity(string Tag, string DisplayName) : IDeviceIdentity;

/// <summary>
/// Makes sure the local daemon has this device's default D1V project for the signed-in user: the
/// project environment whose PAI key the daemon uses for folders without a key of their own and
/// for light jobs such as session titles. A port of DefaultEnvironmentBootstrap.swift.
///
/// The project is per device and per user, named "Local Workbench · &lt;computer&gt; · &lt;tag&gt;" and
/// created with <c>device_tag</c>. Lookup: the project id remembered for (user, tag) if it still
/// exists, then a project in the user's list with that device tag (or a name ending in
/// "· &lt;tag&gt;"), then a new one.
///
/// Runs are single-flight and idempotent; failures back off (30 s doubling to 30 min) and retry.
/// The key is never logged or stored by the app: it passes from the API response straight to
/// <c>account.set_default_env</c> and is not read back (<c>account.status</c> never returns it).
/// Daemons without <c>account.*</c> are skipped until another daemon version connects.
/// Call it on the UI thread.
/// </summary>
public sealed class DefaultEnvironmentBootstrap
{
    /// <summary>What a run needs: who is signed in and a connected daemon.</summary>
    public sealed record Context(long UserId, LocalClient Client, string DaemonVersion)
    {
        public override string ToString() => $"Context(user: {UserId}, daemon: {DaemonVersion})";
    }

    public enum Outcome
    {
        /// <summary>The daemon already had this device's project.</summary>
        AlreadySet,
        /// <summary>The key was handed to the daemon.</summary>
        Applied,
        /// <summary>Not signed in, or the daemon is not connected.</summary>
        Skipped,
        /// <summary>The daemon does not know <c>account.*</c>.</summary>
        Unsupported,
        /// <summary>Waiting for the backoff after a failure.</summary>
        Deferred,
        /// <summary>Signed out (or switched account) while running.</summary>
        Cancelled,
        /// <summary>The D1V server cannot be reached: the daemon keeps what it has.</summary>
        Offline,
        Failed,
    }

    public const string ProjectNamePrefix = "Local Workbench";
    public const string Separator = " · ";
    public const string KeyVariable = "D1V_PAI_API_KEY";
    public const string BaseUrlVariable = "D1V_PAI_BASE_URL";

    private readonly AccountApiClient _api;
    private readonly IDeviceIdentity _device;
    private readonly ISettingsStore _settings;
    private readonly LocalBackoff _backoff;
    private readonly Func<Context?> _context;
    private readonly Func<bool> _isOnline;
    private readonly TimeProvider _time;
    private readonly IAccountLog? _log;

    private Task<Outcome>? _inFlight;
    private CancellationTokenSource? _inFlightCancel;
    private int _generation;
    private int _failures;
    private DateTimeOffset? _notBefore;
    private CancellationTokenSource? _retry;
    private Task? _pendingSignOut;
    private string? _unsupportedVersion;

    public DefaultEnvironmentBootstrap(AccountApiClient api, IDeviceIdentity device, ISettingsStore settings, Func<Context?> context,
        Func<bool>? isOnline = null, LocalBackoff? backoff = null, TimeProvider? time = null, IAccountLog? log = null)
    {
        _api = api;
        _device = device;
        _settings = settings;
        _context = context;
        _isOnline = isOnline ?? (() => true);
        _backoff = backoff ?? new LocalBackoff(TimeSpan.FromSeconds(30), TimeSpan.FromMinutes(30));
        _time = time ?? TimeProvider.System;
        _log = log;
    }

    /// <summary>The daemon's default environment changed (set or cleared): the model catalogues are stale.</summary>
    public event Action? Changed;

    /// <summary>The last outcome (diagnostics and tests).</summary>
    public Outcome? LastOutcome { get; private set; }

    // MARK: Names and memory

    public static string ProjectName(string deviceName, string tag) => ProjectNamePrefix + Separator + deviceName + Separator + tag;

    /// <summary>True when <paramref name="project"/> is the default project of the device with <paramref name="tag"/>.</summary>
    public static bool Matches(AccountProject project, string tag)
    {
        if (!string.IsNullOrEmpty(project.DeviceTag)) return project.DeviceTag == tag;
        if (!(project.Kind is null || project.IsDevEnvironment)) return false;
        var name = project.Name.Trim();
        return name.EndsWith(Separator + tag, StringComparison.Ordinal) || name.EndsWith("·" + tag, StringComparison.Ordinal);
    }

    public static string RememberedKey(long userId, string tag) => $"localWorkbench.defaultEnvironment.{userId}.{tag}";

    public string? RememberedProjectId(long userId) => _settings.Get(RememberedKey(userId, _device.Tag)) is { Length: > 0 } id ? id : null;

    private void Remember(string? projectId, long userId) => _settings.Set(RememberedKey(userId, _device.Tag), projectId);

    // MARK: Triggers

    /// <summary>Runs in the background when a run can happen now.</summary>
    public void Trigger() => _ = RunAsync();

    /// <summary>One run, or joins the one in flight.</summary>
    public async Task<Outcome> RunAsync()
    {
        while (_pendingSignOut is { } clearing)
        {
            await clearing;
            if (ReferenceEquals(_pendingSignOut, clearing)) _pendingSignOut = null;
        }
        if (_inFlight is { } running) return await running;
        if (_context() is not { } context) return Settle(Outcome.Skipped);
        if (!_isOnline()) return Settle(Outcome.Offline);
        if (_unsupportedVersion == context.DaemonVersion) return Settle(Outcome.Unsupported);
        if (_notBefore is { } notBefore && _time.GetUtcNow() < notBefore) return Settle(Outcome.Deferred);
        var generation = _generation;
        var cancel = new CancellationTokenSource();
        var task = PerformAsync(context, generation, cancel.Token);
        _inFlight = task;
        _inFlightCancel = cancel;
        var outcome = await task;
        if (ReferenceEquals(_inFlight, task)) { _inFlight = null; _inFlightCancel = null; }
        cancel.Dispose();
        Settle(outcome, generation);
        return outcome;
    }

    /// <summary>
    /// Sign-out or account switch: stops a run at once, then clears the daemon's default
    /// environment. The project and the device tag are kept, so signing in again reuses the
    /// project. Runs started later wait for the clearing, so it cannot undo them.
    /// </summary>
    public Task SignOutAsync(LocalClient? client)
    {
        _generation++;
        _retry?.Cancel();
        _retry = null;
        _failures = 0;
        _notBefore = null;
        var running = _inFlight;
        _inFlightCancel?.Cancel();
        _inFlight = null;
        _inFlightCancel = null;
        var previous = _pendingSignOut;
        var task = ClearAsync(previous, running, client);
        _pendingSignOut = task;
        return task;
    }

    private async Task ClearAsync(Task? previous, Task<Outcome>? running, LocalClient? client)
    {
        if (previous is not null) await previous;
        if (running is not null) await running;
        if (client is null) return;
        try
        {
            await client.ClearDefaultEnvAsync();
            _log.Trace("account: the daemon's default environment was cleared");
            Changed?.Invoke();
        }
        catch (Exception)
        {
            // An older daemon, or not connected: nothing this app can reach to clear.
        }
    }

    private Outcome Settle(Outcome outcome, int? generation = null)
    {
        LastOutcome = outcome;
        if (generation is { } g && g != _generation) return outcome;
        switch (outcome)
        {
            case Outcome.Failed:
                _failures++;
                var delay = _backoff.Delay(_failures);
                _notBefore = _time.GetUtcNow() + delay;
                _retry?.Cancel();
                var retry = new CancellationTokenSource();
                _retry = retry;
                _ = RetryLaterAsync(delay, retry.Token);
                break;
            case Outcome.Applied or Outcome.AlreadySet:
                _failures = 0;
                _notBefore = null;
                _retry?.Cancel();
                _retry = null;
                break;
        }
        return outcome;
    }

    private async Task RetryLaterAsync(TimeSpan delay, CancellationToken token)
    {
        try { await Task.Delay(delay, _time, token); }
        catch (OperationCanceledException) { return; }
        await RunAsync();
    }

    // MARK: Run

    private async Task<Outcome> PerformAsync(Context context, int generation, CancellationToken token)
    {
        var client = context.Client;
        try
        {
            LocalAccountStatus status;
            try
            {
                status = await client.AccountStatusAsync();
            }
            catch (Exception e) when (e.IsMethodNotFound())
            {
                _unsupportedVersion = context.DaemonVersion;
                return Outcome.Unsupported;
            }
            var current = status.DefaultEnv?.ProjectId;
            var remembered = RememberedProjectId(context.UserId);
            if (remembered is { } id && current == id)
            {
                // Still there? It may have been deleted elsewhere; its key then no longer works.
                // Offline or another error: keep what the daemon has.
                try
                {
                    _ = await _api.ProjectAsync(id, token);
                    return Outcome.AlreadySet;
                }
                catch (AccountApiException e) when (IsGone(e))
                {
                    Remember(null, context.UserId);
                    remembered = null;
                }
                catch (Exception)
                {
                    return Outcome.AlreadySet;
                }
            }

            var (project, variables) = await FindOrCreateAsync(context.UserId, remembered, token);
            if (!IsCurrent(generation, token)) return Outcome.Cancelled;
            Remember(project.Id, context.UserId);
            if (current == project.Id) return Outcome.AlreadySet;

            if (!variables.TryGetValue(KeyVariable, out var key) || key.Length == 0)
            {
                var export = await _api.ExportEnvAsync(project.Id, token);
                variables = DotEnv.Parse(export).GroupBy(e => e.Key).ToDictionary(g => g.Key, g => g.Last().Value, StringComparer.Ordinal);
            }
            if (!variables.TryGetValue(KeyVariable, out key) || key.Length == 0)
            {
                _log.Trace("account: the default project has no PAI key");
                return Outcome.Failed;
            }
            var baseUrl = variables.TryGetValue(BaseUrlVariable, out var b) && b.Length > 0 ? b : null;
            if (!IsCurrent(generation, token)) return Outcome.Cancelled;
            try
            {
                await client.SetDefaultEnvAsync(new LocalSetDefaultEnvParams(project.Id, key, baseUrl));
            }
            catch (Exception e) when (e.IsMethodNotFound())
            {
                _unsupportedVersion = context.DaemonVersion;
                return Outcome.Unsupported;
            }
            _log.Trace($"account: default environment handed to the daemon (project {project.Id})");
            Changed?.Invoke();
            return Outcome.Applied;
        }
        catch (Exception e)
        {
            if (!IsCurrent(generation, token)) return Outcome.Cancelled;
            _log.Trace($"account: default environment failed ({(e is AccountApiException api ? api.Kind.ToString() : e.GetType().Name)})");
            return Outcome.Failed;
        }
    }

    private bool IsCurrent(int generation, CancellationToken token) => !token.IsCancellationRequested && generation == _generation;

    /// <summary>The device's project for the user, and the variables that came with it when it was created.</summary>
    private async Task<(AccountProject Project, IReadOnlyDictionary<string, string> Variables)> FindOrCreateAsync(long userId, string? remembered, CancellationToken token)
    {
        if (remembered is not null)
        {
            try
            {
                // The remembered id wins even when the project was renamed.
                return (await _api.ProjectAsync(remembered, token), new Dictionary<string, string>());
            }
            catch (AccountApiException e) when (IsGone(e))
            {
                Remember(null, userId);
            }
        }
        var tag = _device.Tag;
        if ((await _api.ProjectsAsync(token)).FirstOrDefault(p => Matches(p, tag)) is { } existing)
            return (existing, new Dictionary<string, string>());
        token.ThrowIfCancellationRequested();
        var result = await _api.CreateDevEnvironmentAsync(new DevEnvironmentRequest(ProjectName(_device.DisplayName, tag), tag), token);
        // Remembered at once, so a failure later in the run does not create a second project.
        Remember(result.Project.Id, userId);
        return (result.Project, result.Variables);
    }

    /// <summary>True when the server says the project no longer exists for this user.</summary>
    public static bool IsGone(AccountApiException error) =>
        (error.Kind == AccountErrorKind.Http && error.Status is 404 or 403)
        || error.BusinessCode is 403 or 404 or 40300 or 40400;
}
