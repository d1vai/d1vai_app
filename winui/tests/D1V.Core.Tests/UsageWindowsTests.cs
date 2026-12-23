using D1V.Core.Protocol;

namespace D1V.Core.Tests;

public class UsageWindowsTests
{
    private static LocalAgentUsage.Provider Provider(string id, params LocalAgentUsage.Window[] windows) =>
        new(id, id, "ok", "default", [], windows);

    [Fact]
    public void IncludesOneFixedWindowPerProviderAndExcludesUnmeteredUsage()
    {
        var result = UsageWindows.Average([
            Provider("codex", new("5h", 20), new("720h", 100), new("7d", 30)),
            Provider("claude", new("5h", 80), new("30d", 70)),
            Provider("copilot", new LocalAgentUsage.Window("AI", 100)),
            Provider("unavailable")
        ]);
        Assert.Equal(50d, result.FiveHours);
        Assert.Equal(50d, result.Weekly);
    }

    [Fact]
    public void DistinguishesMissingUsageFromAReportedZero()
    {
        var result = UsageWindows.Average([Provider("codex", new LocalAgentUsage.Window("5h", 0))]);
        Assert.Equal(0d, result.FiveHours);
        Assert.Null(result.Weekly);
    }
}
