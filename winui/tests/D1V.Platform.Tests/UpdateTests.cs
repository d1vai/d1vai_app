using System.Net;
using System.Security.Cryptography;
using System.Text;
using D1V.Platform.Diagnostics;
using D1V.Platform.Update;

namespace D1V.Platform.Tests;

/// <summary>The in-app updater against a local fake feed: no request leaves the process.</summary>
public sealed class UpdateTests : IDisposable
{
    private const string FeedUrl = "https://updates.example.invalid/windows/update-manifest.json";
    private const string InstallerUrl = "https://updates.example.invalid/windows/1.3.0/D1V-Setup-x64.exe";
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "d1v-update-tests-" + Guid.NewGuid().ToString("N"));
    private readonly byte[] _installer = Encoding.ASCII.GetBytes("MZ fake installer " + new string('x', 5000));

    public UpdateTests() => Directory.CreateDirectory(_dir);
    public void Dispose() { try { Directory.Delete(_dir, recursive: true); } catch (Exception) { } }

    private string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();

    private string Feed(string version = "1.3.0", string? sha = null, long? size = null, string arch = "x64", string url = InstallerUrl, string? minimum = null) => $$"""
        {
          "schema": 1,
          "product": "d1v-windows",
          "version": "{{version}}",
          "released": "2026-12-18T10:00:00Z",
          "notesUrl": "https://example.invalid/notes",
          "minimumVersion": {{(minimum is null ? "null" : $"\"{minimum}\"")}},
          "installers": [ { "arch": "{{arch}}", "url": "{{url}}", "sha256": "{{sha ?? Sha(_installer)}}", "size": {{size ?? _installer.Length}} } ]
        }
        """;

    [Fact]
    public void MandatoryFlagDefaultsOff()
    {
        Assert.False(UpdateManifest.Parse(Feed()).ForceUpdate);
        Assert.True(UpdateManifest.Parse(Feed().Replace("\"schema\":", "\"forceUpdate\":true,\"schema\":")).ForceUpdate);
    }

    private sealed class FakeHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<Uri> Requests { get; } = [];
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request.RequestUri!);
            return Task.FromResult(respond(request));
        }
    }

    private sealed class FakeVerifier(SignatureState state) : ISignatureVerifier
    {
        public SignatureState Verify(string path, bool checkRevocation = false) => state;
    }

    private sealed class FakeLauncher : IInstallerLauncher
    {
        public List<(string Path, string Arguments)> Launched { get; } = [];
        public void Launch(string installerPath, string arguments) => Launched.Add((installerPath, arguments));
    }

    private (InstallerUpdateService Service, FakeHandler Http, FakeLauncher Launcher) Create(string feed, byte[]? payload = null,
        SignatureState? own = null, SignatureState? theirs = null, string current = "1.2.0", Func<DateTimeOffset>? clock = null)
    {
        var http = new FakeHandler(request => request.RequestUri!.ToString() == FeedUrl
            ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(feed) }
            : request.RequestUri!.ToString() == InstallerUrl
                ? new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(payload ?? _installer) }
                : new HttpResponseMessage(HttpStatusCode.NotFound));
        var launcher = new FakeLauncher();
        var service = new InstallerUpdateService(new Uri(FeedUrl), SemanticVersion.Parse(current), _dir, http,
            new FakeVerifier(theirs ?? SignatureState.Unsigned), launcher, () => own ?? SignatureState.Unsigned, clock,
            osArchitecture: "x64", processArchitecture: "x64");
        return (service, http, launcher);
    }

    [Theory]
    [InlineData("1.2.3", "1.2.4", -1)]
    [InlineData("1.10.0", "1.9.9", 1)]
    [InlineData("1.2.3-beta.1", "1.2.3", -1)]
    [InlineData("1.2.3-beta.2", "1.2.3-beta.10", -1)]
    [InlineData("1.2.3-alpha", "1.2.3-beta", -1)]
    [InlineData("v2.0.0+abc", "2.0.0", 0)]
    public void Versions_compare_as_semver(string a, string b, int expected) =>
        Assert.Equal(expected, Math.Sign(SemanticVersion.Parse(a).CompareTo(SemanticVersion.Parse(b))));

    [Theory]
    [InlineData("")]
    [InlineData("1")]
    [InlineData("1.x.3")]
    [InlineData("1.2.3-")]
    public void Bad_versions_are_rejected(string text) => Assert.Null(SemanticVersion.TryParse(text));

    [Fact]
    public void Manifest_reads_notes_and_the_fallback_download()
    {
        var json = Feed().Replace("\"schema\":", "\"notes\":{\"en\":[\"One\",\"\",7],\"zh-Hans\":[\"一\"]},\"schema\":")
            .Replace("\"arch\":", "\"github\":\"https://x.invalid/b.exe\",\"arch\":");
        var manifest = UpdateManifest.Parse(json);
        Assert.Equal(["One"], manifest.Notes.For(chinese: false));
        Assert.Equal(["一"], manifest.Notes.For(chinese: true));
        Assert.Equal("https://x.invalid/b.exe", manifest.Installers[0].Fallback!.ToString());
        Assert.Empty(UpdateManifest.Parse(Feed()).Notes.For(chinese: true));
    }

    [Fact]
    public async Task A_mirror_that_fails_falls_back_to_the_second_address()
    {
        var feed = Feed().Replace("\"arch\":", "\"github\":\"https://x.invalid/b.exe\",\"arch\":");
        var http = new FakeHandler(request => request.RequestUri!.ToString() switch
        {
            FeedUrl => new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(feed) },
            "https://x.invalid/b.exe" => new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(_installer) },
            _ => new HttpResponseMessage(HttpStatusCode.NotFound),
        });
        var service = new InstallerUpdateService(new Uri(FeedUrl), SemanticVersion.Parse("1.2.0"), _dir, http,
            new FakeVerifier(SignatureState.Unsigned), new FakeLauncher(), () => SignatureState.Unsigned,
            osArchitecture: "x64", processArchitecture: "x64");
        var offer = await service.CheckForUpdateAsync(userInitiated: true);
        Assert.Equal(_installer, await File.ReadAllBytesAsync(await service.DownloadAsync(offer!)));
    }

    [Theory]
    [InlineData("https://github.com/d1vai/d1v-app/releases/download/windows-v2.1.1/D1V-Setup-x64-unsigned.exe", true)]
    [InlineData("https://storage.d1v.ai/public/files/50f4502a-5822-4974-9ede-a2a508a410db", true)]
    [InlineData("https://github.com/someone/else/releases/download/windows-v2.1.1/D1V-Setup-x64.exe", false)]
    [InlineData("https://storage.d1v.ai.example.invalid/public/files/1", false)]
    [InlineData("http://storage.d1v.ai/public/files/1", false)]
    public void Only_D1Vs_own_downloads_are_trusted(string url, bool trusted) =>
        Assert.Equal(trusted, InstallerUpdateService.IsPublishedByD1V(new Uri(url)));

    [Fact]
    public void Manifest_parses_and_picks_the_native_installer()
    {
        var json = Feed().Replace("\"installers\": [", "\"installers\": [ { \"arch\": \"arm64\", \"url\": \"https://x.invalid/a.exe\", \"sha256\": \"" + new string('a', 64) + "\", \"size\": 10 },");
        var manifest = UpdateManifest.Parse(json);
        Assert.Equal("1.3.0", manifest.Version.ToString());
        Assert.Equal(2, manifest.Installers.Count);
        // An x64 build on ARM64 Windows moves to the native build.
        Assert.Equal("arm64", manifest.InstallerFor("arm64", "x64")!.Architecture);
        Assert.Equal("x64", manifest.InstallerFor("x64", "x64")!.Architecture);
    }

    [Theory]
    [InlineData("http://insecure.invalid/D1V-Setup-x64.exe")]
    [InlineData("file:///C:/evil.exe")]
    public void Manifest_refuses_non_https_urls(string url) =>
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed(url: url)));

    [Fact]
    public void Manifest_refuses_bad_checksums_sizes_products_and_architectures()
    {
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed(sha: "abc")));
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed(size: 0)));
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed(arch: "x86")));
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed().Replace("d1v-windows", "other")));
        Assert.Throws<FormatException>(() => UpdateManifest.Parse(Feed().Replace("\"schema\": 1", "\"schema\": 2")));
        Assert.ThrowsAny<Exception>(() => UpdateManifest.Parse("not json"));
    }

    [Fact]
    public void Feed_is_off_without_a_configured_https_url()
    {
        var build = BuildInfo.Read(typeof(UpdateTests).Assembly);
        Assert.Null(InstallerUpdateService.ConfiguredFeed(build, _ => null));
        Assert.Null(InstallerUpdateService.ConfiguredFeed(build, _ => "off"));
        Assert.Null(InstallerUpdateService.ConfiguredFeed(build, _ => "http://plain.invalid/feed.json"));
        Assert.Equal(new Uri(FeedUrl), InstallerUpdateService.ConfiguredFeed(build, _ => FeedUrl));

        var disabled = new InstallerUpdateService(null, SemanticVersion.Parse("1.0.0"), _dir);
        Assert.False(disabled.IsConfigured);
        Assert.Equal(UpdatePhase.Disabled, disabled.Status.Phase);
        Assert.False(disabled.IsBackgroundCheckDue);
    }

    [Fact]
    public async Task Check_offers_a_newer_version_and_reports_an_older_one_as_up_to_date()
    {
        var (service, http, _) = Create(Feed("1.3.0"));
        var offer = await service.CheckForUpdateAsync(userInitiated: true);
        Assert.NotNull(offer);
        Assert.Equal("1.3.0", offer!.Version.ToString());
        Assert.Equal(UpdatePhase.Available, service.Status.Phase);
        Assert.All(http.Requests, u => Assert.EndsWith(".invalid", u.Host));

        var (same, _, _) = Create(Feed("1.2.0"));
        Assert.Null(await same.CheckForUpdateAsync(userInitiated: true));
        Assert.Equal(UpdatePhase.UpToDate, same.Status.Phase);
    }

    [Fact]
    public async Task A_skipped_version_is_not_offered_in_the_background_but_is_on_request()
    {
        var (service, _, _) = Create(Feed("1.3.0"));
        service.Skip((await service.CheckForUpdateAsync(userInitiated: true))!);
        Assert.Null(await service.CheckForUpdateAsync(userInitiated: false));
        Assert.NotNull(await service.CheckForUpdateAsync(userInitiated: true));
    }

    [Fact]
    public async Task Mandatory_offer_supersedes_a_previous_skip_and_still_waits_for_work()
    {
        var (before, _, _) = Create(Feed());
        before.Skip((await before.CheckForUpdateAsync(true))!);
        var (service, _, launcher) = Create(Feed().Replace("\"schema\":", "\"forceUpdate\":true,\"schema\":"));
        var offer = await service.CheckForUpdateAsync(false);
        Assert.True(offer!.IsMandatory);
        await service.DownloadAsync(offer);
        service.Skip(offer);
        Assert.Equal(UpdatePhase.ReadyToInstall, service.Status.Phase);
        var result = await service.InstallAndRestartAsync(() => new BusyState(1, 1), _ => Task.FromResult(false), () => { });
        Assert.Equal(InstallOutcome.DeclinedBecauseBusy, result);
        Assert.Empty(launcher.Launched);
    }

    [Fact]
    public async Task Minimum_version_makes_the_update_mandatory()
    {
        var (service, _, _) = Create(Feed("1.3.0", minimum: "1.2.5"));
        Assert.True((await service.CheckForUpdateAsync(userInitiated: true))!.IsMandatory);
    }

    [Fact]
    public async Task Background_checks_respect_the_interval_and_opt_out()
    {
        var now = new DateTimeOffset(2026, 12, 18, 10, 0, 0, TimeSpan.Zero);
        var (service, _, _) = Create(Feed(), clock: () => now);
        Assert.True(service.IsBackgroundCheckDue);
        await service.CheckForUpdateAsync(userInitiated: false);
        Assert.False(service.IsBackgroundCheckDue);
        now = now.AddHours(25);
        Assert.True(service.IsBackgroundCheckDue);
        service.SetAutomaticChecks(false);
        Assert.False(service.IsBackgroundCheckDue);
        // Persisted across restarts.
        Assert.False(UpdatePreferences.Load(Path.Combine(_dir, "update.json")).AutomaticChecks);
    }

    [Fact]
    public async Task A_failed_feed_request_is_reported_not_thrown()
    {
        var http = new FakeHandler(_ => new HttpResponseMessage(HttpStatusCode.InternalServerError));
        var service = new InstallerUpdateService(new Uri(FeedUrl), SemanticVersion.Parse("1.0.0"), _dir, http);
        Assert.Null(await service.CheckForUpdateAsync(userInitiated: true));
        Assert.Equal(UpdatePhase.Failed, service.Status.Phase);
    }

    [Fact]
    public async Task Download_verifies_the_checksum()
    {
        var (service, _, _) = Create(Feed(), payload: Encoding.ASCII.GetBytes("MZ tampered " + new string('y', 5006)));
        var offer = await service.CheckForUpdateAsync(userInitiated: true);
        var error = await Assert.ThrowsAsync<UpdateVerificationException>(() => service.DownloadAsync(offer!));
        Assert.Contains("SHA-256", error.Message);
        Assert.Empty(Directory.GetFiles(Path.Combine(_dir, "updates")));
        Assert.Equal(UpdatePhase.Failed, service.Status.Phase);
    }

    [Fact]
    public async Task Download_refuses_a_size_mismatch()
    {
        var (service, _, _) = Create(Feed(), payload: _installer.Concat(new byte[] { 1, 2, 3 }).ToArray());
        var offer = await service.CheckForUpdateAsync(userInitiated: true);
        await Assert.ThrowsAsync<UpdateVerificationException>(() => service.DownloadAsync(offer!));
    }

    [Fact]
    public async Task A_signed_build_only_accepts_an_installer_from_the_same_publisher()
    {
        var own = new SignatureState(SignatureStatus.Valid, "CN=d1vai, O=d1vai", "AA");
        foreach (var (theirs, ok) in new[]
                 {
                     (SignatureState.Unsigned, false),
                     (new SignatureState(SignatureStatus.Valid, "CN=Someone Else", "BB"), false),
                     (new SignatureState(SignatureStatus.Invalid, "CN=d1vai, O=d1vai", "AA", unchecked((int)0x80096010)), false),
                     (new SignatureState(SignatureStatus.Valid, "CN=d1vai, O=d1vai", "CC"), true), // renewed certificate, same publisher
                 })
        {
            var (service, _, _) = Create(Feed(), own: own, theirs: theirs);
            var offer = await service.CheckForUpdateAsync(userInitiated: true);
            if (ok) Assert.True(File.Exists(await service.DownloadAsync(offer!)));
            else await Assert.ThrowsAsync<UpdateVerificationException>(() => service.DownloadAsync(offer!));
        }
    }

    [Fact]
    public async Task An_unsigned_build_still_refuses_an_invalid_signature()
    {
        var (service, _, _) = Create(Feed(), theirs: new SignatureState(SignatureStatus.Invalid, Error: 1));
        var offer = await service.CheckForUpdateAsync(userInitiated: true);
        await Assert.ThrowsAsync<UpdateVerificationException>(() => service.DownloadAsync(offer!));
    }

    [Fact]
    public async Task Install_asks_first_when_work_is_running_and_does_nothing_if_declined()
    {
        var (service, _, launcher) = Create(Feed());
        await service.DownloadAsync((await service.CheckForUpdateAsync(userInitiated: true))!);
        var asked = 0;
        var exited = false;
        var outcome = await service.InstallAndRestartAsync(() => new BusyState(1, 2), _ => { asked++; return Task.FromResult(false); }, () => exited = true);
        Assert.Equal(InstallOutcome.DeclinedBecauseBusy, outcome);
        Assert.Equal(1, asked);
        Assert.Empty(launcher.Launched);
        Assert.False(exited);

        outcome = await service.InstallAndRestartAsync(() => new BusyState(1, 0), _ => Task.FromResult(true), () => exited = true);
        Assert.Equal(InstallOutcome.Started, outcome);
        Assert.True(exited);
        var (path, arguments) = Assert.Single(launcher.Launched);
        Assert.EndsWith("D1V-Setup-1.3.0-x64.exe", path);
        Assert.Contains("/D1VUPDATE=1", arguments);
        Assert.Contains("/SILENT", arguments);
    }

    [Fact]
    public async Task Install_when_idle_does_not_ask_and_rechecks_the_file()
    {
        var (service, _, launcher) = Create(Feed());
        var path = await service.DownloadAsync((await service.CheckForUpdateAsync(userInitiated: true))!);
        var outcome = await service.InstallAndRestartAsync(() => BusyState.Idle, _ => throw new InvalidOperationException("must not ask"), () => { });
        Assert.Equal(InstallOutcome.Started, outcome);
        Assert.Single(launcher.Launched);

        // A file swapped after the download is caught by the second check.
        var (again, _, launcher2) = Create(Feed());
        var path2 = await again.DownloadAsync((await again.CheckForUpdateAsync(userInitiated: true))!);
        File.WriteAllBytes(path2, Encoding.ASCII.GetBytes("MZ swapped " + new string('z', 5007)));
        Assert.Equal(InstallOutcome.Failed, await again.InstallAndRestartAsync(() => BusyState.Idle, _ => Task.FromResult(true), () => { }));
        Assert.Empty(launcher2.Launched);
        Assert.NotNull(path);
    }

    [Fact]
    public async Task A_newer_version_without_an_installer_for_this_computer_is_not_up_to_date()
    {
        var (service, _, _) = Create(Feed("1.3.0", arch: "arm64"));
        Assert.Null(await service.CheckForUpdateAsync(userInitiated: true));
        Assert.Equal(UpdatePhase.Failed, service.Status.Phase);
        Assert.Contains("1.3.0", service.Status.Error);
    }

    [Fact]
    public async Task No_native_release_is_not_a_failed_check()
    {
        var http = new FakeHandler(_ => new HttpResponseMessage(HttpStatusCode.NoContent));
        var service = new InstallerUpdateService(new Uri(FeedUrl), SemanticVersion.Parse("1.2.0"), _dir, http);
        Assert.Null(await service.CheckForUpdateAsync(false));
        Assert.Equal(UpdatePhase.UpToDate, service.Status.Phase);
    }

    [Fact]
    public async Task New_work_during_verification_prevents_restart()
    {
        var (service, _, launcher) = Create(Feed());
        await service.DownloadAsync((await service.CheckForUpdateAsync(true))!);
        var checks = 0;
        var result = await service.InstallAndRestartAsync(() => ++checks == 1 ? BusyState.Idle : new BusyState(1, 0),
            _ => Task.FromResult(false), () => throw new InvalidOperationException());
        Assert.Equal(InstallOutcome.DeclinedBecauseBusy, result);
        Assert.Equal(UpdatePhase.ReadyToInstall, service.Status.Phase);
        Assert.Empty(launcher.Launched);
    }

    [Fact]
    public async Task Nothing_to_install_before_a_download()
    {
        var (service, _, launcher) = Create(Feed());
        await service.CheckForUpdateAsync(userInitiated: true);
        Assert.Equal(InstallOutcome.NothingToInstall, await service.InstallAndRestartAsync(() => BusyState.Idle, _ => Task.FromResult(true), () => { }));
        Assert.Empty(launcher.Launched);
    }

    [Fact]
    public void Authenticode_reports_an_unsigned_file_as_unsigned()
    {
        var file = Path.Combine(_dir, "plain.exe");
        File.WriteAllBytes(file, _installer);
        Assert.Equal(SignatureStatus.Unsigned, Authenticode.Verify(file).Status);
    }

    [Fact]
    public void Authenticode_accepts_a_Windows_system_binary()
    {
        // notepad.exe is catalog-signed on some builds; kernel32.dll carries an embedded signature on all.
        var kernel32 = Path.Combine(Environment.SystemDirectory, "kernel32.dll");
        if (!OperatingSystem.IsWindows() || !File.Exists(kernel32)) return;
        var state = Authenticode.Verify(kernel32);
        Assert.Equal(SignatureStatus.Valid, state.Status);
        Assert.Contains("Microsoft", state.Subject);
    }
}
