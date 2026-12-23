using D1V.Core.Protocol;
using D1V.Workbench.Common;

namespace D1V.Workbench.Tests;

public class AgentTextTests
{
    private static LocalAgentUsage.Provider Agent(string status) => new("opencode", "OpenCode", status, "default", ["default"], []);

    [Fact]
    public void SaysWhyThereIsNoUsageAndWhichSignInToOffer()
    {
        Assert.Equal(ViewStrings.T("Agent_InstallSignIn"), AgentText.SignInTitle(Agent("not_installed")));
        Assert.Equal(ViewStrings.T("Agent_SignInAgain"), AgentText.SignInTitle(Agent("rate_limited")));
        Assert.Equal(ViewStrings.T("Agent_SignIn"), AgentText.SignInTitle(Agent("no_credentials")));
        Assert.Equal(ViewStrings.T("AgentNoPlan"), AgentText.Detail(Agent("no_plan")));
        Assert.Contains("OpenCode Go", AgentText.Detail(Agent("signed_in") with { Connected = ["opencode-go"] }));
        Assert.Contains("1.24M", AgentText.Week(new LocalAgentUsage.WeekUsage(1_240_000, 1.84)));
    }
}
