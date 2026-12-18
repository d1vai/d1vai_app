using System.Diagnostics;
using D1V.Core.Client;
using D1V.Platform.Daemon;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// <c>D1V.exe --self-check</c>: without a window, finds and starts the daemon the app would use,
/// connects, says hello, prints the versions and exits. Release scripts and the installer test run
/// it on the installed copy; support can ask a user to run it. When it had to start the daemon
/// itself, it stops it again afterwards, so it leaves nothing running.
///
/// Exit codes: 0 connected; 2 no daemon found; 3 the daemon did not start or answer; 4 protocol mismatch.
/// </summary>
public static class SelfCheck
{
    public sealed record Result(int ExitCode, IReadOnlyList<string> Lines);

    public static async Task<Result> RunAsync(DaemonOptions options, TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        var lines = new List<string>();
        var build = BuildInfo.Current;
        var watch = Stopwatch.StartNew();
        lines.Add($"app: D1V {build.InformationalVersion} ({build.Architecture}, {build.Channel})");
        var signature = BuildInfo.ExecutableSignature;
        lines.Add($"signature: {(signature.IsValid ? "signed by " + signature.Subject : signature.Status == Update.SignatureStatus.Invalid ? "INVALID" : "unsigned")}");
        lines.Add($"daemon-root: {Redactor.Redact(options.DataRoot)}");

        var locator = new DaemonLocator();
        var command = locator.Locate();
        if (command is null)
        {
            lines.Add("daemon: not found (no bundled d1vd.exe, D1V_DAEMON_BIN or d1v CLI)");
            return new Result(2, lines);
        }
        lines.Add($"daemon-binary: {Redactor.Redact(command.Executable)}{(command.IsCli ? " " + string.Join(' ', command.Arguments) : "")}");

        using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutSource.CancelAfter(timeout);
        var token = timeoutSource.Token;
        using var supervisor = DaemonSupervisor.CreateDefault(options);
        var resolver = new DaemonEndpointResolver(options, locator);
        var wasRunning = false;
        LocalClient? client = null;
        try
        {
            var endpoint = await resolver.ResolveAsync(token);
            if (endpoint is not null) wasRunning = await new NamedPipeProbe().IsListeningAsync(endpoint, token);
            lines.Add($"endpoint: {endpoint}{(wasRunning ? " (already running)" : "")}");

            await supervisor.EnsureRunningAsync(token);
            lines.Add($"daemon-started-ms: {watch.ElapsedMilliseconds}");
            client = new LocalClient(supervisor.ConnectTransportAsync, clientName: "d1v-windows-self-check", clientVersion: build.Version);
            client.Start();
            while (true)
            {
                var notification = await client.Notifications.ReadAsync(token);
                if (notification is not LocalNotification.Connection { State: var state }) continue;
                if (state.Kind == LocalConnectionKind.Connected)
                {
                    var hello = client.Daemon;
                    lines.Add($"daemon: d1vd {state.DaemonVersion} (protocol {hello?.Protocol}, pid {hello?.Pid})");
                    lines.Add($"connected-ms: {watch.ElapsedMilliseconds}");
                    lines.Add("result: ok");
                    return new Result(0, lines);
                }
                if (state.Kind == LocalConnectionKind.Incompatible)
                {
                    lines.Add($"daemon: protocol {state.DaemonProtocol}, app expects {D1V.Core.Protocol.LocalProtocolVersion.Version}");
                    lines.Add("result: incompatible");
                    return new Result(4, lines);
                }
            }
        }
        catch (DaemonLaunchException e) when (e.Error == DaemonLaunchError.NotInstalled)
        {
            lines.Add($"daemon: {e.Message}");
            return new Result(2, lines);
        }
        catch (Exception e)
        {
            lines.Add($"error: {Redactor.Redact(e.Message)}");
            lines.Add("result: failed");
            return new Result(3, lines);
        }
        finally
        {
            client?.Stop();
            if (!wasRunning)
            {
                try
                {
                    using var stopTimeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                    await supervisor.StopAsync(stopTimeout.Token);
                    lines.Add("daemon-stopped: yes (the self-check started it)");
                }
                catch (Exception e) { lines.Add($"daemon-stopped: no ({e.Message})"); }
            }
        }
    }
}
