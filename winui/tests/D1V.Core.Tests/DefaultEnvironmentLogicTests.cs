using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>
/// The logic parts of DefaultEnvironmentBootstrapTests.swift: the account.* wire shapes, the
/// tolerant account_default flag, and the account default not blocking a new session. The
/// bootstrap itself (projects API, daemon, device identity) is left for the store port.
/// </summary>
public class DefaultEnvironmentLogicTests
{
    [Fact]
    public void AccountWireShapes()
    {
        Assert.Null(Wire.Decode<LocalAccountStatus>("""{"default_env":null}""").DefaultEnv);
        Assert.Null(Wire.Decode<LocalAccountStatus>("{}").DefaultEnv);
        Assert.Equal(new LocalDefaultEnv("p", "u"), Wire.Decode<LocalAccountStatus>("""{"default_env":{"project_id":"p","base_url":"u"}}""").DefaultEnv);
        var parameters = new LocalSetDefaultEnvParams("p", "sk-secret");
        Assert.DoesNotContain("sk-secret", parameters.ToString());
        var json = JsonValue.Parse(Wire.Encode(parameters));
        Assert.Equal("sk-secret", json["pai_api_key"]?.StringValue);
        Assert.Equal("p", json["project_id"]?.StringValue);
        var empty = LocalFrameEncoder.Request(1, LocalMethod.AccountStatus, LocalAccountEmptyParams.Instance);
        Assert.Contains("\"params\":{}", empty);
    }

    [Fact]
    public void AccountDefaultIsDecodedTolerantly()
    {
        var old = Wire.Decode<LocalModelProvider>("""{"name":"D1V PAI","kind":"pai","available":true}""");
        Assert.False(old.AccountDefault);
        Assert.False(old.UsesAccountDefault);
        var @new = Wire.Decode<LocalModelProvider>("""{"name":"D1V PAI","kind":"pai","available":true,"account_default":true}""");
        Assert.True(@new.AccountDefault);
        Assert.True(@new.UsesAccountDefault);
    }

    [Fact]
    public void TheAccountDefaultDoesNotBlockStartingASession()
    {
        var noKey = new LocalEnvStatus(false);
        var pai = new LocalModelProvider { Id = null, Name = "D1V PAI", Kind = LocalProviderKind.Pai, Models = [new("m")] };
        var blocked = new NewSessionDraftState { IsConnected = true, Folder = "/tmp/x", Text = "go", Env = noKey, Provider = pai };
        Assert.Equal(NewSessionBlocker.NoEnvironment, blocked.Blocker);
        var allowed = blocked with { Provider = pai with { AccountDefault = true } };
        Assert.Null(allowed.Blocker);
    }
}
