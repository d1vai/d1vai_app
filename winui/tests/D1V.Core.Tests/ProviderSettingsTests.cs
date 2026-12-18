using D1V.Core.Json;
using D1V.Core.Options;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>Port of ProviderSettingsTests.swift: known providers, the provider editor's draft, and the providers.* wire shapes.</summary>
public class ProviderSettingsTests
{
    // MARK: Known providers

    [Fact]
    public void AddressesMatchTheirProviderByHost()
    {
        Assert.Equal("openai", KnownProvider.Match("https://api.openai.com/v1")?.Id);
        Assert.Equal("deepseek", KnownProvider.Match("api.deepseek.com")?.Id);
        Assert.Equal("anthropic", KnownProvider.Match("https://API.Anthropic.com/")?.Id);
        Assert.Equal("ollama", KnownProvider.Match("http://127.0.0.1:11434/v1")?.Id);
        Assert.Equal("ollama", KnownProvider.Match("http://[::1]:11434/v1")?.Id);
        Assert.Equal("lmstudio", KnownProvider.Match("http://localhost:1234/v1")?.Id);
        Assert.Null(KnownProvider.Match("http://localhost:9999/v1"));
        Assert.Null(KnownProvider.Match("https://llm.mycompany.internal/v1"));
        Assert.Null(KnownProvider.Match(""));
    }

    [Fact]
    public void SuggestionsFollowNamesAliasesAndAddresses()
    {
        Assert.Equal(KnownProvider.All.Count, KnownProvider.Suggestions("").Count);
        Assert.All(KnownProvider.Suggestions("kimi"), p => Assert.StartsWith("moonshot", p.Id));
        Assert.Equal(["anthropic"], KnownProvider.Suggestions("claude").Select(p => p.Id));
        Assert.Contains("deepseek", KnownProvider.Suggestions("https://api.deep").Select(p => p.Id));
        Assert.Contains("zhipu", KnownProvider.Suggestions("智谱").Select(p => p.Id));
        Assert.Empty(KnownProvider.Suggestions("nothing-like-this"));
    }

    [Fact]
    public void EveryKnownProviderHasAUsableAddress()
    {
        Assert.Equal(KnownProvider.All.Count, KnownProvider.All.Select(p => p.Id).Distinct().Count());
        foreach (var provider in KnownProvider.All)
        {
            var draft = new ProviderDraft();
            draft.Apply(provider);
            Assert.True(provider.Id == draft.Known?.Id, provider.Id);
            Assert.True(draft.SaveParams() is not null, provider.Id);
            Assert.True(provider.IsLocal || provider.KeyPage is not null, provider.Id);
        }
    }

    // MARK: Draft

    [Fact]
    public void AnUnknownAddressIsAThirdPartyProvider()
    {
        var draft = new ProviderDraft { Address = "llm.mycompany.internal/v1/" };
        draft.AddressChanged();
        Assert.True(draft.IsThirdParty);
        Assert.Equal("https://llm.mycompany.internal/v1", draft.NormalizedAddress);
        Assert.Equal("llm.mycompany.internal", draft.EffectiveName);
        Assert.Equal("https://llm.mycompany.internal/v1", draft.SaveParams()?.BaseUrl);

        draft.Address = "localhost:8080/v1";
        Assert.Equal("http://localhost:8080/v1", draft.NormalizedAddress);
        Assert.True(draft.IsOnLocalNetwork);
        // A bare word is a search, not a third-party address.
        draft.Address = "kimi";
        Assert.False(draft.IsThirdParty);
        Assert.Null(draft.SaveParams());
        // A LAN server (vLLM, Ollama on another machine) speaks plain HTTP, like localhost.
        draft.Address = "10.0.0.5:8000/v1";
        Assert.Equal("http://10.0.0.5:8000/v1", draft.NormalizedAddress);
        draft.Address = "not a url";
        Assert.Null(draft.SaveParams());
        Assert.Equal(ProviderDraftProblem.BadAddress, draft.Problem);
        draft.Address = "";
        Assert.Equal(ProviderDraftProblem.NoAddress, draft.Problem);
    }

    [Fact]
    public void LocalNetworkAddresses()
    {
        Assert.True(LocalNetworkAddress.IsLocal("localhost"));
        Assert.True(LocalNetworkAddress.IsLocal("studio.local"));
        Assert.True(LocalNetworkAddress.IsLocal("192.168.1.20:8000"));
        Assert.True(LocalNetworkAddress.IsLocal("172.20.0.1"));
        Assert.False(LocalNetworkAddress.IsLocal("172.32.0.1"));
        Assert.True(LocalNetworkAddress.IsLocal("[::1]"));
        Assert.True(LocalNetworkAddress.IsLocal("[fd00::1]:8080"));
        Assert.False(LocalNetworkAddress.IsLocal("8.8.8.8"));
        Assert.False(LocalNetworkAddress.IsLocal("api.openai.com"));
    }

    [Fact]
    public void PickingASuggestionFillsNameAndProtocolUntilTheUserTypesAName()
    {
        var draft = new ProviderDraft();
        draft.Apply(KnownProvider.All.First(p => p.Id == "anthropic"));
        Assert.Equal("Anthropic", draft.Name);
        Assert.Equal(LocalProviderProtocolChoice.Anthropic, draft.Protocol);
        draft.Address = "https://api.openai.com/v1";
        draft.AddressChanged();
        Assert.Equal("OpenAI", draft.Name);
        draft.Name = "Work OpenAI";
        draft.NameEdited = true;
        draft.Apply(KnownProvider.All.First(p => p.Id == "deepseek"));
        Assert.Equal("Work OpenAI", draft.Name);
    }

    [Fact]
    public void EditingKeepsTheKeyButANewHostNeedsItAgain()
    {
        var saved = new LocalModelProvider
        {
            Id = "prov_1", Name = "Mine", BaseUrl = "https://api.openai.com/v1", RequestedProtocol = LocalProviderProtocolChoice.Chat,
            PinnedModels = ["gpt-a", "gpt-b"], IsDefault = true,
        };
        var draft = new ProviderDraft(saved);
        Assert.Equal("gpt-a, gpt-b", draft.ModelsText);
        var parameters = draft.SaveParams();
        Assert.Equal("prov_1", parameters?.Id);
        Assert.Null(parameters?.ApiKey);
        Assert.Equal(["gpt-a", "gpt-b"], parameters?.Models!);
        Assert.Equal(true, parameters?.MakeDefault);

        draft.Address = "https://api.deepseek.com";
        Assert.True(draft.HostChanged);
        Assert.Equal(ProviderDraftProblem.KeyNeededForNewHost, draft.Problem);
        draft.Key = "  sk-new  ";
        Assert.Null(draft.Problem);
        Assert.Equal("sk-new", draft.SaveParams()?.ApiKey);
        Assert.DoesNotContain("sk-new", draft.ToString());
        Assert.Equal("sk-new", draft.TestParams()?.ApiKey);
    }

    // MARK: Wire

    [Fact]
    public void KeysAreNeverPrintedAndEmptyKeysNotSent()
    {
        var save = new LocalProvidersSaveParams("X", "https://x", ApiKey: "sk-secret");
        Assert.DoesNotContain("sk-secret", save.ToString());
        var test = new LocalProvidersTestParams("https://x", ApiKey: "sk-secret");
        Assert.DoesNotContain("sk-secret", test.ToString());

        var keep = JsonValue.Parse(Wire.Encode(new LocalProvidersSaveParams("X", "https://x", ApiKey: "", Id: "p")));
        Assert.Null(keep["api_key"]);
        var sent = JsonValue.Parse(Wire.Encode(save));
        Assert.Equal("sk-secret", sent["api_key"]?.StringValue);
        Assert.Equal("https://x", sent["base_url"]?.StringValue);
        Assert.Equal("auto", sent["protocol"]?.StringValue);
    }

    [Fact]
    public void ProfileFieldsDecodeAndOlderDaemonsStillDecode()
    {
        var result = Wire.Decode<LocalModelsListResult>("""{"providers":[{"id":"p","name":"Mine","kind":"profile","available":true,"protocol":"chat","models":[],"base_url":"https://x/v1","requested_protocol":"anthropic","pinned_models":["m"],"is_default":true},{"id":"q","name":"Old","kind":"profile","available":true,"protocol":"chat","models":[]}]}""");
        Assert.Equal("https://x/v1", result.Providers[0].BaseUrl);
        Assert.Equal(LocalProviderProtocolChoice.Anthropic, result.Providers[0].RequestedProtocol);
        Assert.Equal(["m"], result.Providers[0].PinnedModels);
        Assert.True(result.Providers[0].IsDefault);
        Assert.Null(result.Providers[1].BaseUrl);
        Assert.False(result.Providers[1].IsDefault);

        var failed = Wire.Decode<LocalProvidersTestResult>("""{"ok":false,"error":"401"}""");
        Assert.False(failed.Ok);
        Assert.Equal("401", failed.Error);
    }
}
