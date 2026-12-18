using System.Runtime.InteropServices;
using System.Text;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// The text behind Settings → About → "Copy diagnostics": versions, OS, the daemon's state, the
/// last lines of the app's and the daemon's logs and the names of recent crash reports. Redacted
/// as a whole; it holds no prompts or file contents because the logs never do.
/// </summary>
public static class DiagnosticsReport
{
    public sealed record Inputs(
        BuildInfo Build,
        string Signature,
        IReadOnlyList<string> DaemonLines,
        IReadOnlyList<string> AppLogTail,
        IReadOnlyList<string> DaemonLogTail,
        IReadOnlyList<string> CrashReports,
        string? UpdateLine = null);

    public static string Build(Inputs inputs)
    {
        var text = new StringBuilder();
        var b = inputs.Build;
        text.AppendLine("D1V diagnostics");
        text.AppendLine($"Generated (UTC): {DateTime.UtcNow:O}");
        text.AppendLine($"App: {b.InformationalVersion} · file {b.FileVersion} · {b.Channel} · {b.Architecture} · {inputs.Signature}");
        if (b.Commit is { } commit) text.AppendLine($"Commit: {commit}");
        text.AppendLine($"OS: {RuntimeInformation.OSDescription} ({RuntimeInformation.OSArchitecture}), process {RuntimeInformation.ProcessArchitecture}");
        text.AppendLine($".NET: {RuntimeInformation.FrameworkDescription}");
        if (inputs.UpdateLine is { } update) text.AppendLine($"Updates: {update}");
        foreach (var line in inputs.DaemonLines) text.AppendLine(line);
        text.AppendLine();
        text.AppendLine($"Recent crash reports ({inputs.CrashReports.Count}):");
        foreach (var crash in inputs.CrashReports) text.AppendLine("  " + crash);
        text.AppendLine();
        text.AppendLine("app.log (last lines):");
        foreach (var line in inputs.AppLogTail) text.AppendLine("  " + line);
        text.AppendLine();
        text.AppendLine("d1vd.log (last lines):");
        foreach (var line in inputs.DaemonLogTail) text.AppendLine("  " + line);
        return Redactor.Redact(text.ToString());
    }

    /// <summary>Collects the inputs from disk (logs and crash folder) for the running app.</summary>
    public static Inputs Collect(string daemonLogPath, IReadOnlyList<string> daemonLines, string? updateLine = null)
    {
        var signature = BuildInfo.ExecutableSignature;
        var signatureText = signature.Status switch
        {
            Update.SignatureStatus.Valid => $"signed by {signature.Subject}",
            Update.SignatureStatus.Invalid => $"signature INVALID (0x{signature.Error:X8})",
            _ => "unsigned build",
        };
        var daemonLogs = new[] { daemonLogPath, RollingFileLog.RolledName(daemonLogPath, 1) }.Where(File.Exists);
        return new Inputs(BuildInfo.Current, signatureText, daemonLines, AppLog.Current.Tail(150), RollingFileLog.TailOf(daemonLogs, 150),
            CrashReporter.Reports().Take(5).Select(f => $"{f.Name} ({f.LastWriteTime:yyyy-MM-dd HH:mm})").ToList(), updateLine);
    }
}
