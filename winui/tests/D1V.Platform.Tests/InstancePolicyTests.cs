using D1V.Platform.Activation;

namespace D1V.Platform.Tests;

/// <summary>
/// Regression (D1): a second launch with the same --isolated profile started a second process.
/// One D1V runs per data root: isolated launches with the same profile share a key, other
/// profiles and the normal app do not.
/// </summary>
public sealed class InstancePolicyTests
{
    private static readonly string Base = Path.Combine(Path.GetTempPath(), "d1v-instance-tests");

    private static Func<string, string?> Env(string appData, string? localHome = null) => name => name switch
    {
        "D1V_APP_DATA" => appData,
        "D1V_LOCAL_HOME" => localHome,
        _ => null,
    };

    private static readonly LaunchOptions Isolated = new() { Isolated = true };

    [Fact]
    public void TheSameIsolatedProfileIsOneInstance()
    {
        var profile = Path.Combine(Base, "profile-a");
        var first = InstancePolicy.KeyFor(Isolated, Env(profile));
        var second = InstancePolicy.KeyFor(Isolated with { Demo = true }, Env(profile));
        Assert.NotNull(first);
        Assert.Equal(first, second);
        // Written differently, the same folder.
        Assert.Equal(first, InstancePolicy.KeyFor(Isolated, Env(profile + Path.DirectorySeparatorChar)));
        Assert.Equal(first, InstancePolicy.KeyFor(Isolated, Env(profile.ToUpperInvariant())));
        Assert.Equal(first, InstancePolicy.KeyFor(Isolated, Env(Path.Combine(Base, "x", "..", "profile-a"))));
    }

    [Fact]
    public void OtherProfilesAndTheNormalAppAreSeparate()
    {
        var a = InstancePolicy.KeyFor(Isolated, Env(Path.Combine(Base, "profile-a")));
        var b = InstancePolicy.KeyFor(Isolated, Env(Path.Combine(Base, "profile-b")));
        Assert.NotEqual(a, b);
        // The daemon's root is part of the profile (--data-root, else D1V_LOCAL_HOME).
        var appData = Path.Combine(Base, "profile-a");
        var rootOne = InstancePolicy.KeyFor(Isolated with { DataRoot = Path.Combine(Base, "daemon-1") }, Env(appData));
        var rootTwo = InstancePolicy.KeyFor(Isolated with { DataRoot = Path.Combine(Base, "daemon-2") }, Env(appData));
        Assert.NotEqual(rootOne, rootTwo);
        Assert.NotEqual(a, rootOne);
        Assert.Equal(rootOne, InstancePolicy.KeyFor(Isolated, Env(appData, Path.Combine(Base, "daemon-1"))));

        // An isolated launch never takes over the normal app, even with the normal app's folder.
        Assert.Equal(InstancePolicy.MainKey, InstancePolicy.KeyFor(new LaunchOptions(), Env(appData)));
        Assert.NotEqual(InstancePolicy.MainKey, a);
        Assert.StartsWith("D1V.Isolated.", a);
    }

    [Fact]
    public void ScreenshotRunsAreAlwaysTheirOwnProcess()
    {
        Assert.Null(InstancePolicy.KeyFor(new LaunchOptions { ScreenshotPath = "shot.png" }));
        Assert.Null(InstancePolicy.KeyFor(Isolated with { ScreenshotPath = "shot.png" }));
    }
}
