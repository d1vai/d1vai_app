using System.Reflection;

namespace D1V.Tests.Shared;

/// <summary>
/// The winui source tree, for tests that read the sources (string tables, view code). The build
/// embeds the folder it compiled from (<c>AssemblyMetadata("D1VSourceRoot", …)</c> in the test
/// project), so the tests find it wherever the build output goes; <c>D1V_SOURCE_ROOT</c> overrides it,
/// and the folders above the test binary are the last resort. Null only when the sources are truly
/// not on this machine (a copied test binary): then <see cref="SourceFactAttribute"/> skips with a
/// message instead of passing.
/// </summary>
public static class SourceTree
{
    private static readonly Lazy<string?> Found = new(Find);

    public static string? Root => Found.Value;

    /// <summary>The root, or an exception saying where it was looked for.</summary>
    public static string Require() => Root ?? throw new InvalidOperationException(
        $"winui sources not found (D1V_SOURCE_ROOT, the embedded build folder, or above {AppContext.BaseDirectory})");

    private static bool IsRoot(string? dir) => dir is { Length: > 0 } && Directory.Exists(Path.Combine(dir, "src", "D1V.Core"));

    private static string? Find()
    {
        if (Environment.GetEnvironmentVariable("D1V_SOURCE_ROOT") is { } env && IsRoot(env)) return Path.GetFullPath(env);
        var embedded = typeof(SourceTree).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .FirstOrDefault(a => a.Key == "D1VSourceRoot")?.Value;
        if (IsRoot(embedded)) return Path.GetFullPath(embedded!);
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
            if (IsRoot(dir.FullName)) return dir.FullName;
        return null;
    }

    /// <summary>The C# files under <paramref name="relative"/> (e.g. "src"), without bin and obj.</summary>
    public static IEnumerable<string> CSharpFiles(string relative) =>
        Directory.EnumerateFiles(Path.Combine(Require(), relative), "*.cs", SearchOption.AllDirectories)
            .Where(p => !p.Split(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar).Any(part => part is "bin" or "obj"));
}

/// <summary>A test that reads the source tree: skipped, with the reason, when the sources are not on this machine.</summary>
public sealed class SourceFactAttribute : FactAttribute
{
    public SourceFactAttribute()
    {
        if (SourceTree.Root is null)
            Skip = "The winui sources are not on this machine (set D1V_SOURCE_ROOT): the source checks did not run.";
    }
}
