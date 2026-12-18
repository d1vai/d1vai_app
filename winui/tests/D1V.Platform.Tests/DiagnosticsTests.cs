using D1V.Platform.Diagnostics;
using D1V.Platform.Shell;
using D1V.Platform.Update;

namespace D1V.Platform.Tests;

public sealed class DiagnosticsTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "d1v-diag-tests-" + Guid.NewGuid().ToString("N"));

    public DiagnosticsTests() => Directory.CreateDirectory(_dir);
    public void Dispose() { try { Directory.Delete(_dir, recursive: true); } catch (Exception) { } }

    // Secrets of every shape the app could meet. None may survive redaction.
    private static readonly string[] Secrets =
    [
        "sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789",
        "sk-proj-AbCdEfGhIjKlMnOpQrStUvWx12345678",
        "ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789",
        "github_pat_11ABCDEFG0123456789_abcdefghijklmnop",
        "AKIAIOSFODNN7EXAMPLE",
        "AIzaSyA-1234567890abcdefghijklmnopqrstu",
        "xoxb-123456789012-abcdefghijkl",
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
        "hunter2-password-value",
        "d1v_live_0123456789abcdefABCDEF",
        "Zm9vYmFyYmF6cXV4cXV1eGNvcmdlZ3JhdWx0Z2FycGx5d2FsZG9wbHVnaA==",
    ];

    private static string Sample() =>
        $"""
        POST https://api.example.com/v1/chat failed: 401
        Authorization: Bearer {Secrets[0]}
        x-api-key: {Secrets[1]}
        remote https://user:{Secrets[8]}@git.example.com/repo.git
        token={Secrets[2]} and GITHUB_TOKEN="{Secrets[3]}"
        aws {Secrets[4]} google {Secrets[5]} slack {Secrets[6]}
        cookie: session={Secrets[7]}
        "password": "{Secrets[8]}"
        presigned https://bucket.s3.amazonaws.com/f?X-Amz-Signature=abcdef0123456789&X-Amz-Credential=AKIAxyz
        d1v key {Secrets[9]}
        blob {Secrets[10]}
        -----BEGIN PRIVATE KEY-----
        MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC
        -----END PRIVATE KEY-----
        mail ada.lovelace@example.com
        path C:\Users\ada\AppData\Local\D1V\logs\app.log
        """;

    [Fact]
    public void Redactor_removes_keys_tokens_passwords_emails_and_the_user_name()
    {
        var redacted = Redactor.Redact(Sample(), userProfile: @"C:\Users\ada", userName: "ada");
        foreach (var secret in Secrets) Assert.DoesNotContain(secret, redacted);
        Assert.DoesNotContain("abcdef0123456789", redacted);
        Assert.DoesNotContain("MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC", redacted);
        Assert.DoesNotContain("ada.lovelace", redacted);
        Assert.DoesNotContain(@"\Users\ada\", redacted);
        Assert.Contains(@"%USERPROFILE%\AppData\Local\D1V\logs\app.log", redacted);
        // Still useful: the host, the status, the header names.
        Assert.Contains("api.example.com", redacted);
        Assert.Contains("401", redacted);
        Assert.Contains("Authorization", redacted);
    }

    [Fact]
    public void Redactor_keeps_ordinary_log_lines()
    {
        const string line = "daemon Running at \\\\.\\pipe\\d1vd-ba88e30de3d9a8469d0cd331594e44c3; session ses_01HXYZ turn finished in 1234 ms (D1V.Platform.Daemon.DaemonSupervisor.EnsureRunningAsync)";
        Assert.Equal(line, Redactor.Redact(line, userProfile: @"C:\Users\nobody", userName: "nobody"));
    }

    [Fact]
    public void Crash_report_is_redacted()
    {
        Exception error;
        try { throw new InvalidOperationException("request failed", new HttpRequestException(Sample())); }
        catch (Exception e) { error = e; }
        var report = CrashReporter.BuildReport(error, "test", fatal: true, [$"Context: api_key={Secrets[1]}"], logTail: [$"Bearer {Secrets[0]}", Secrets[7]]);
        foreach (var secret in Secrets) Assert.DoesNotContain(secret, report);
        Assert.Contains("InvalidOperationException", report);
        Assert.Contains("HttpRequestException", report);
        Assert.Contains("Crash_report_is_redacted", report); // the stack survives
    }

    [Fact]
    public void Crash_reporter_writes_a_text_report_and_prunes_old_ones()
    {
        var dir = Path.Combine(_dir, "crashes");
        for (var i = 0; i < CrashReporter.KeepReports + 3; i++)
        {
            Directory.CreateDirectory(dir);
            var old = Path.Combine(dir, $"crash-2020010{i % 10}-00000{i}-{i}.txt");
            File.WriteAllText(old, "old");
            File.SetLastWriteTimeUtc(old, DateTime.UtcNow.AddDays(-30 + i));
        }
        var reporter = new CrashReporter(dir);
        var path = reporter.Write(new InvalidOperationException($"boom {Secrets[2]}"), "test", fatal: false, dump: false);
        Assert.NotNull(path);
        Assert.DoesNotContain(Secrets[2], File.ReadAllText(path!));
        Assert.True(CrashReporter.Reports(dir).Count <= CrashReporter.KeepReports);
        Assert.Equal(path, CrashReporter.Reports(dir)[0].FullName);
    }

    [Fact]
    public void Diagnostics_text_is_redacted()
    {
        var text = DiagnosticsReport.Build(new DiagnosticsReport.Inputs(BuildInfo.Read(typeof(DiagnosticsTests).Assembly), "unsigned build",
            [$"daemon root C:\\Users\\{Environment.UserName}\\AppData\\Local\\ai.d1v\\local"], [$"token={Secrets[2]}"], [$"Bearer {Secrets[0]}", $"OPENAI_API_KEY={Secrets[1]}"],
            ["crash-20261218-1.txt"]));
        foreach (var secret in Secrets) Assert.DoesNotContain(secret, text);
        Assert.Contains("D1V diagnostics", text);
        Assert.Contains("crash-20261218-1.txt", text);
    }

    [Fact]
    public void Rolling_log_caps_size_and_count()
    {
        var log = new RollingFileLog(Path.Combine(_dir, "logs", "app.log"), maxBytes: 2_000, keep: 3);
        for (var i = 0; i < 400; i++) log.Write($"line {i:D4} {new string('.', 40)}");
        var files = log.Files();
        Assert.Equal(4, files.Count);
        Assert.All(files, f => Assert.True(new FileInfo(f).Length <= 2_000));
        Assert.False(File.Exists(RollingFileLog.RolledName(log.Path, 4)));
        var tail = log.Tail(5);
        Assert.Equal(5, tail.Count);
        Assert.Contains("line 0399", tail[^1]);
        Assert.Contains("line 0395", tail[0]);
    }

    [Fact]
    public void Rolling_log_redacts_what_it_writes()
    {
        var log = new RollingFileLog(Path.Combine(_dir, "r.log"));
        log.Write($"provider error for key {Secrets[1]}");
        Assert.DoesNotContain(Secrets[1], File.ReadAllText(log.Path));
    }

    [Fact]
    public void Daemon_log_is_rolled_when_too_large()
    {
        var path = Path.Combine(_dir, "d1vd.log");
        File.WriteAllText(path, new string('x', 3000));
        Assert.False(RollingFileLog.RollIfLarger(path, 5000, keep: 2));
        Assert.True(RollingFileLog.RollIfLarger(path, 1000, keep: 2));
        Assert.False(File.Exists(path));
        Assert.True(File.Exists(RollingFileLog.RolledName(path, 1)));
    }

    [Fact]
    public void Uninstall_removes_only_this_installs_registry_entries()
    {
        var exe = @"C:\Users\ada\AppData\Local\Programs\D1V\D1V.exe";
        var registry = new MemoryRegistry();
        new ProtocolRegistration(registry, exe).Register();
        new ExplorerContextMenu(registry, exe).Install("Open in D1V");
        new RunKeyStartupService(registry, exe).SetEnabledAsync(true).GetAwaiter().GetResult();
        registry.SetValue(@"Software\Classes\other", null, "keep");

        var removed = InstallerIntegration.RemoveRegistryIntegrations(registry, exe);
        Assert.Equal(3, removed.Count);
        Assert.Single(registry.Values);

        // Entries that point at another copy (a developer build) stay.
        var other = new MemoryRegistry();
        new ProtocolRegistration(other, @"C:\src\winui\artifacts\bin\D1V.exe").Register();
        Assert.Empty(InstallerIntegration.RemoveRegistryIntegrations(other, exe));
        Assert.NotEmpty(other.Values);
    }

    [Fact]
    public void Build_info_reads_defaults_for_a_developer_build()
    {
        var info = BuildInfo.Read(typeof(DiagnosticsTests).Assembly);
        Assert.Equal("dev", info.Channel);
        Assert.Null(info.UpdateFeed);
        Assert.Matches(@"^\d+\.\d+\.\d+$", info.Version);
    }
}
