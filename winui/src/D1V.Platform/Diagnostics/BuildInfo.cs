using System.Reflection;
using System.Runtime.InteropServices;
using D1V.Platform.Update;

namespace D1V.Platform.Diagnostics;

/// <summary>
/// What this build is: version, build number, source commit, update feed and whether its exe is
/// signed. The release script stamps the values (scripts\release.ps1 → Directory.Build.targets →
/// <c>AssemblyMetadata</c>); a developer build shows the defaults.
/// </summary>
public sealed record BuildInfo(
    string Version,
    string InformationalVersion,
    string FileVersion,
    string? Commit,
    string Channel,
    string? UpdateFeed,
    string Architecture)
{
    public static BuildInfo Current { get; } = Read(Assembly.GetEntryAssembly() ?? typeof(BuildInfo).Assembly);

    public static BuildInfo Read(Assembly assembly)
    {
        string? Meta(string key) => assembly.GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(a => a.Key == key)?.Value is { Length: > 0 } v ? v : null;
        var version = assembly.GetName().Version is { } v ? $"{v.Major}.{v.Minor}.{v.Build}" : "0.0.0";
        var informational = assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? version;
        var file = assembly.GetCustomAttribute<AssemblyFileVersionAttribute>()?.Version ?? version;
        return new BuildInfo(version, informational, file, Meta("D1VCommit"), Meta("D1VChannel") ?? "dev", Meta("D1VUpdateFeed"),
            RuntimeInformation.ProcessArchitecture.ToString().ToLowerInvariant());
    }

    /// <summary>"1.2.3 (build 45)" or just "1.2.3".</summary>
    public string DisplayVersion => FileVersion.Split('.') is { Length: 4 } parts && parts[3] != "0" ? $"{Version} (build {parts[3]})" : Version;

    /// <summary>True for a developer build (not made by the release script).</summary>
    public bool IsDevelopment => Channel == "dev";

    private static SignatureState? _signature;

    /// <summary>Whether this process's exe carries a valid Authenticode signature (checked once).</summary>
    public static SignatureState ExecutableSignature =>
        _signature ??= Environment.ProcessPath is { } exe ? Authenticode.Verify(exe) : SignatureState.Unsigned;
}
