using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using D1V.Platform.Diagnostics;
using D1V.Platform.SystemServices;

namespace D1V.Platform.Update;

/// <summary>An update the feed offers for this machine.</summary>
public sealed record UpdateOffer(SemanticVersion Version, UpdateInstaller Installer, Uri? NotesUrl, bool IsMandatory)
{
    public UpdateNotes Notes { get; init; } = UpdateNotes.None;
}

/// <summary>What is running in the local agent right now; an update stops all of it.</summary>
public sealed record BusyState(int RunningSessions, int BackgroundTasks, bool Unknown = false)
{
    public static BusyState Idle { get; } = new(0, 0);
    public bool IsBusy => Unknown || RunningSessions > 0 || BackgroundTasks > 0;
}

public enum UpdatePhase { Disabled, Idle, Checking, UpToDate, Available, Downloading, ReadyToInstall, Installing, Failed }

public sealed record UpdateStatus(UpdatePhase Phase, UpdateOffer? Offer = null, double Progress = 0, string? Error = null, DateTimeOffset? LastChecked = null);

public enum InstallOutcome { Started, DeclinedBecauseBusy, NothingToInstall, Failed }

/// <summary>Starts the downloaded installer (a seam for tests).</summary>
public interface IInstallerLauncher
{
    void Launch(string installerPath, string arguments);
}

public sealed class ProcessInstallerLauncher : IInstallerLauncher
{
    public void Launch(string installerPath, string arguments) =>
        Process.Start(new ProcessStartInfo(installerPath, arguments) { UseShellExecute = false, WorkingDirectory = Path.GetDirectoryName(installerPath)! })?.Dispose();
}

/// <summary>The user's update preferences and the last check, in <c>%LOCALAPPDATA%\D1V\update.json</c>.</summary>
public sealed class UpdatePreferences
{
    public bool AutomaticChecks { get; set; } = true;
    public DateTimeOffset? LastCheck { get; set; }
    public string? SkippedVersion { get; set; }

    public static UpdatePreferences Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return new UpdatePreferences();
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            var root = document.RootElement;
            var prefs = new UpdatePreferences();
            if (root.TryGetProperty("automaticChecks", out var auto) && auto.ValueKind is JsonValueKind.True or JsonValueKind.False) prefs.AutomaticChecks = auto.GetBoolean();
            if (root.TryGetProperty("lastCheck", out var last) && last.ValueKind == JsonValueKind.String && DateTimeOffset.TryParse(last.GetString(), out var when)) prefs.LastCheck = when;
            if (root.TryGetProperty("skippedVersion", out var skipped) && skipped.ValueKind == JsonValueKind.String) prefs.SkippedVersion = skipped.GetString();
            return prefs;
        }
        catch (Exception) { return new UpdatePreferences(); }
    }

    public void Save(string path)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            using var stream = new MemoryStream();
            using (var writer = new Utf8JsonWriter(stream, new JsonWriterOptions { Indented = true }))
            {
                writer.WriteStartObject();
                writer.WriteBoolean("automaticChecks", AutomaticChecks);
                if (LastCheck is { } last) writer.WriteString("lastCheck", last.ToString("O"));
                if (SkippedVersion is { } skipped) writer.WriteString("skippedVersion", skipped);
                writer.WriteEndObject();
            }
            File.WriteAllBytes(path + ".tmp", stream.ToArray());
            File.Move(path + ".tmp", path, overwrite: true);
        }
        catch (Exception) { }
    }
}

/// <summary>
/// Updates for the per-user Inno Setup install (docs/RELEASE.md). Off until a feed URL is
/// configured: the release script stamps one (<c>-UpdateFeed</c>), or <c>D1V_UPDATE_FEED</c> overrides it
/// (<c>off</c> turns updates off).
///
/// The flow: check the feed (at most once every four hours in the background, or from Settings → About) →
/// "Update available" → download to <c>%LOCALAPPDATA%\D1V\updates</c>, verify size and SHA-256 and the
/// Authenticode signature (when this build is signed, the installer must be validly signed by the
/// same publisher; an invalid signature is always refused) → "Install and restart" → if sessions
/// or background tasks are running the user is asked first (an update stops the local agent) →
/// the installer runs with <c>/SILENT /D1VUPDATE=1</c>, closes D1V and the daemon, installs in
/// place and starts D1V again.
/// </summary>
public sealed class InstallerUpdateService : IUpdateService
{
    public static readonly TimeSpan CheckInterval = TimeSpan.FromHours(4);
    public const string InstallerArguments = "/SILENT /SUPPRESSMSGBOXES /NORESTART /D1VUPDATE=1";

    private readonly Uri? _feed;
    private readonly HttpClient _http;
    private readonly SemanticVersion _current;
    private readonly string _downloadDirectory;
    private readonly string _preferencesPath;
    private readonly ISignatureVerifier _verifier;
    private readonly IInstallerLauncher _launcher;
    private readonly Func<SignatureState> _ownSignature;
    private readonly Func<DateTimeOffset> _clock;
    private readonly bool _allowInsecureUrls;
    private readonly string _osArchitecture;
    private readonly string _processArchitecture;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private string? _verifiedInstaller;

    public InstallerUpdateService(Uri? feed, SemanticVersion currentVersion, string dataDirectory, HttpMessageHandler? handler = null,
        ISignatureVerifier? verifier = null, IInstallerLauncher? launcher = null, Func<SignatureState>? ownSignature = null,
        Func<DateTimeOffset>? clock = null, bool allowInsecureUrls = false, string? osArchitecture = null, string? processArchitecture = null)
    {
        _feed = feed;
        _current = currentVersion;
        _downloadDirectory = Path.Combine(dataDirectory, "updates");
        _preferencesPath = Path.Combine(dataDirectory, "update.json");
        _http = handler is null ? new HttpClient() : new HttpClient(handler, disposeHandler: false);
        _http.Timeout = TimeSpan.FromMinutes(10);
        _http.DefaultRequestHeaders.UserAgent.ParseAdd($"D1V-Windows/{currentVersion}");
        _verifier = verifier ?? Authenticode.Instance;
        _launcher = launcher ?? new ProcessInstallerLauncher();
        _ownSignature = ownSignature ?? (() => BuildInfo.ExecutableSignature);
        _clock = clock ?? (() => DateTimeOffset.UtcNow);
        _allowInsecureUrls = allowInsecureUrls;
        _osArchitecture = osArchitecture ?? RuntimeInformation.OSArchitecture.ToString().ToLowerInvariant();
        _processArchitecture = processArchitecture ?? RuntimeInformation.ProcessArchitecture.ToString().ToLowerInvariant();
        Preferences = UpdatePreferences.Load(_preferencesPath);
        Status = new UpdateStatus(feed is null ? UpdatePhase.Disabled : UpdatePhase.Idle, LastChecked: Preferences.LastCheck);
    }

    /// <summary>The feed this build uses: <c>D1V_UPDATE_FEED</c>, else the stamped one; null when off.</summary>
    public static Uri? ConfiguredFeed(BuildInfo build, Func<string, string?>? environment = null)
    {
        environment ??= Environment.GetEnvironmentVariable;
        var text = environment("D1V_UPDATE_FEED") is { Length: > 0 } env ? env : build.UpdateFeed;
        if (string.IsNullOrWhiteSpace(text) || text.Equals("off", StringComparison.OrdinalIgnoreCase)) return null;
        return Uri.TryCreate(text, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps ? uri : null;
    }

    public bool IsConfigured => _feed is not null;
    public UpdatePreferences Preferences { get; }
    public UpdateStatus Status { get; private set; }
    public event Action<UpdateStatus>? StatusChanged;

    private void SetStatus(UpdateStatus status)
    {
        Status = status;
        StatusChanged?.Invoke(status);
    }

    public void SetAutomaticChecks(bool enabled)
    {
        Preferences.AutomaticChecks = enabled;
        Preferences.Save(_preferencesPath);
    }

    /// <summary>True when a background check is due (configured, opted in, last check over four hours ago).</summary>
    public bool IsBackgroundCheckDue => IsConfigured && Preferences.AutomaticChecks
        && (Preferences.LastCheck is not { } last || _clock() - last >= CheckInterval || last > _clock());

    /// <summary>Checks the feed. A background check skips a version the user chose to skip.</summary>
    public async Task<UpdateOffer?> CheckForUpdateAsync(bool userInitiated, CancellationToken cancellationToken = default)
    {
        if (_feed is null) { SetStatus(new UpdateStatus(UpdatePhase.Disabled)); return null; }
        await _gate.WaitAsync(cancellationToken);
        try
        {
            SetStatus(Status with { Phase = UpdatePhase.Checking, Error = null });
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(TimeSpan.FromSeconds(30));
            using var response = await _http.GetAsync(_feed, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
            response.EnsureSuccessStatusCode();
            if (response.StatusCode == System.Net.HttpStatusCode.NoContent)
            {
                Preferences.LastCheck = _clock();
                Preferences.Save(_preferencesPath);
                SetStatus(new UpdateStatus(UpdatePhase.UpToDate, LastChecked: Preferences.LastCheck));
                return null;
            }
            if (response.Content.Headers.ContentLength is > 256 * 1024) throw new InvalidDataException("The update feed is too large");
            var json = await response.Content.ReadAsStringAsync(timeout.Token);
            if (json.Length > 256 * 1024) throw new InvalidDataException("The update feed is too large");
            var manifest = UpdateManifest.Parse(json, _allowInsecureUrls);
            Preferences.LastCheck = _clock();
            Preferences.Save(_preferencesPath);

            var installer = manifest.InstallerFor(_osArchitecture, _processArchitecture);
            bool mandatory = manifest.ForceUpdate || (manifest.MinimumVersion is { } m && _current < m);
            // Newer, but without an installer for this computer: that is not "up to date".
            if (manifest.Version > _current && installer is null)
                throw new InvalidDataException(Core.Localization.L.T("Version {0} has no installer for this computer yet.", manifest.Version.ToString()));
            if (manifest.Version <= _current || installer is null
                || (!mandatory && !userInitiated && Preferences.SkippedVersion == manifest.Version.ToString()))
            {
                SetStatus(new UpdateStatus(UpdatePhase.UpToDate, LastChecked: Preferences.LastCheck));
                return null;
            }
            // An unsigned build has only the feed's checksum to go by, so D1V's own feed may name only D1V's downloads.
            if (_feed.Host == "api.d1v.ai" && !_ownSignature().IsValid
                && !(IsPublishedByD1V(installer.Url) && (installer.Fallback is null || IsPublishedByD1V(installer.Fallback))))
                throw new InvalidDataException("The update feed points at an unknown download server");
            var offer = new UpdateOffer(manifest.Version, installer, manifest.NotesUrl, mandatory) { Notes = manifest.Notes };
            SetStatus(new UpdateStatus(UpdatePhase.Available, offer, LastChecked: Preferences.LastCheck));
            AppLog.Write($"update available: {offer.Version} ({installer.Architecture})");
            return offer;
        }
        catch (Exception e) when (e is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
        {
            AppLog.Write($"update check failed: {e.GetType().Name}: {e.Message}");
            SetStatus(Status with { Phase = UpdatePhase.Failed, Error = e.Message });
            return null;
        }
        finally { _gate.Release(); }
    }

    public void Skip(UpdateOffer offer)
    {
        if (offer.IsMandatory) return;
        Preferences.SkippedVersion = offer.Version.ToString();
        Preferences.Save(_preferencesPath);
        SetStatus(new UpdateStatus(UpdatePhase.UpToDate, LastChecked: Preferences.LastCheck));
    }

    /// <summary>Downloads and verifies the installer. Returns its path; throws <see cref="UpdateVerificationException"/> on any mismatch.</summary>
    public async Task<string> DownloadAsync(UpdateOffer offer, CancellationToken cancellationToken = default)
    {
        await _gate.WaitAsync(cancellationToken);
        try
        {
            SetStatus(Status with { Phase = UpdatePhase.Downloading, Offer = offer, Progress = 0, Error = null });
            Directory.CreateDirectory(_downloadDirectory);
            var target = Path.Combine(_downloadDirectory, $"D1V-Setup-{offer.Version}-{offer.Installer.Architecture}.exe");
            if (File.Exists(target))
            {
                try
                {
                    await Task.Run(() => Verify(target, offer.Installer), cancellationToken);
                    _verifiedInstaller = target;
                    SetStatus(Status with { Phase = UpdatePhase.ReadyToInstall, Progress = 1 });
                    return target;
                }
                catch (UpdateVerificationException) { File.Delete(target); }
            }
            foreach (var stale in Directory.GetFiles(_downloadDirectory, "D1V-Setup-*")) { try { File.Delete(stale); } catch (Exception) { } }
            var partial = target + ".partial";
            try { await FetchAsync(offer.Installer.Url, offer.Installer, partial, target, cancellationToken); }
            catch (Exception) when (offer.Installer.Fallback is not null && !cancellationToken.IsCancellationRequested)
            {
                await FetchAsync(offer.Installer.Fallback, offer.Installer, partial, target, cancellationToken);
            }
            _verifiedInstaller = target;
            SetStatus(Status with { Phase = UpdatePhase.ReadyToInstall, Progress = 1 });
            AppLog.Write($"update {offer.Version} downloaded and verified");
            return target;
        }
        catch (Exception e)
        {
            AppLog.Write($"update download failed: {e.GetType().Name}: {e.Message}");
            SetStatus(Status with { Phase = UpdatePhase.Failed, Error = e.Message });
            var target = Path.Combine(_downloadDirectory, $"D1V-Setup-{offer.Version}-{offer.Installer.Architecture}.exe");
            foreach (var f in new[] { target, target + ".partial" })
                if (File.Exists(f) && _verifiedInstaller != f) { try { File.Delete(f); } catch (Exception) { } }
            throw;
        }
        finally { _gate.Release(); }
    }

    /// <summary>One of the places D1V publishes its installers.</summary>
    public static bool IsPublishedByD1V(Uri url) => url.Scheme == Uri.UriSchemeHttps && url.IsDefaultPort && url.UserInfo.Length == 0
        && (url.Host == "github.com" && url.AbsolutePath.StartsWith("/d1vai/d1v-app/releases/download/windows-v", StringComparison.Ordinal)
            || url.Host == "storage.d1v.ai" && url.AbsolutePath.StartsWith("/public/files/", StringComparison.Ordinal));

    private async Task FetchAsync(Uri url, UpdateInstaller installer, string partial, string target, CancellationToken cancellationToken)
    {
        using (var response = await _http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken))
        {
            response.EnsureSuccessStatusCode();
            if (response.Content.Headers.ContentLength is { } length && length != installer.Size)
                throw new UpdateVerificationException($"The installer is {length} bytes, the feed says {installer.Size}");
            await using var source = await response.Content.ReadAsStreamAsync(cancellationToken);
            await using var file = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None);
            var buffer = new byte[81920];
            long total = 0;
            int read;
            while ((read = await source.ReadAsync(buffer, cancellationToken)) > 0)
            {
                total += read;
                if (total > installer.Size) throw new UpdateVerificationException("The installer is larger than the feed says");
                await file.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                var percent = (int)(total * 100 / installer.Size);
                if (percent != (int)(Status.Progress * 100)) SetStatus(Status with { Progress = percent / 100.0 });
            }
            if (total != installer.Size) throw new UpdateVerificationException($"The download ended after {total} of {installer.Size} bytes");
        }
        File.Move(partial, target, overwrite: true);
        await Task.Run(() => Verify(target, installer), cancellationToken);
    }

    /// <summary>Checksum and signature policy (see the class summary).</summary>
    public void Verify(string path, UpdateInstaller expected)
    {
        using (var stream = File.OpenRead(path))
        {
            if (stream.Length != expected.Size) throw new UpdateVerificationException("The installer's size does not match the feed");
            var hash = Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
            if (hash != expected.Sha256) throw new UpdateVerificationException("The installer's SHA-256 does not match the feed");
        }
        var own = _ownSignature();
        var theirs = _verifier.Verify(path, checkRevocation: own.IsValid);
        if (theirs.Status == SignatureStatus.Invalid) throw new UpdateVerificationException($"The installer's signature is invalid (0x{theirs.Error:X8})");
        if (own.IsValid)
        {
            if (!theirs.IsValid) throw new UpdateVerificationException("This build is signed but the installer is not");
            if (!string.Equals(own.Subject, theirs.Subject, StringComparison.Ordinal))
                throw new UpdateVerificationException("The installer is signed by a different publisher");
        }
    }

    /// <summary>
    /// Runs the verified installer and asks the app to exit. With work running, <paramref name="confirm"/>
    /// decides (the update stops the local agent, and with it running turns and background tasks).
    /// </summary>
    public async Task<InstallOutcome> InstallAndRestartAsync(Func<BusyState> busy, Func<BusyState, Task<bool>> confirm, Action exitApp)
    {
        if (Status.Phase != UpdatePhase.ReadyToInstall || _verifiedInstaller is not { } path || Status.Offer is not { } offer || !File.Exists(path)) return InstallOutcome.NothingToInstall;
        var state = busy();
        if (state.IsBusy && !await confirm(state)) return InstallOutcome.DeclinedBecauseBusy;
        try
        {
            if (Status.Phase != UpdatePhase.ReadyToInstall || Status.Offer != offer) return InstallOutcome.NothingToInstall;
            SetStatus(Status with { Phase = UpdatePhase.Installing });
            await Task.Run(() => Verify(path, offer.Installer));
            if (!state.IsBusy && busy().IsBusy)
            {
                SetStatus(Status with { Phase = UpdatePhase.ReadyToInstall });
                return InstallOutcome.DeclinedBecauseBusy;
            }
            AppLog.Write($"starting the installer for {offer.Version}");
            _launcher.Launch(path, InstallerArguments);
        }
        catch (Exception e)
        {
            AppLog.Write($"update install failed: {e.GetType().Name}: {e.Message}");
            SetStatus(Status with { Phase = UpdatePhase.Failed, Error = e.Message });
            return InstallOutcome.Failed;
        }
        exitApp();
        return InstallOutcome.Started;
    }

    // MARK: IUpdateService (the older seam Settings used)

    async Task<UpdateInfo?> IUpdateService.CheckAsync(CancellationToken cancellationToken) =>
        await CheckForUpdateAsync(userInitiated: true, cancellationToken) is { } offer ? new UpdateInfo(offer.Version.ToString(), offer.NotesUrl, offer.IsMandatory) : null;

    async Task IUpdateService.ApplyAsync(UpdateInfo update, CancellationToken cancellationToken)
    {
        if (Status.Offer is { } offer && Status.Phase != UpdatePhase.ReadyToInstall) await DownloadAsync(offer, cancellationToken);
    }
}

public sealed class UpdateVerificationException(string message) : Exception(message);
