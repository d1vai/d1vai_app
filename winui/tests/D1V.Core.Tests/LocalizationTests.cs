using D1V.Core.Client;
using D1V.Core.Localization;
using D1V.Core.Store;
using D1V.Core.Workbench;
using D1V.Core.Transcript;
using Xunit;

namespace D1V.Core.Tests;

/// <summary>The embedded string tables: English keys, Simplified Chinese from the macOS app's Localizable.xcstrings.</summary>
public sealed class LocalizationTests
{
    [Theory]
    [InlineData(42_000, "42s", "42 秒")]
    [InlineData(185_000, "3m 05s", "3 分 05 秒")]
    [InlineData(3_720_000, "1h 02m", "1 小时 02 分")]
    public void DurationsInBothLanguages(long milliseconds, string english, string chinese)
    {
        using (L.Use("en")) Assert.Equal(english, LocalDurationFormat.Compact(milliseconds));
        using (L.Use("zh-Hans")) Assert.Equal(chinese, LocalDurationFormat.Compact(milliseconds));
    }

    [Fact]
    public void StoreMessagesAreTranslated()
    {
        using var _ = L.Use("zh-CN");
        Assert.Equal("本地智能体服务未连接。", LocalAgentStore.Message(LocalClientException.NotConnected()));
        Assert.Equal("本地智能体服务没有及时响应。", LocalAgentStore.Message(LocalClientException.TimedOut("hello")));
    }

    [Theory]
    [InlineData("authentication failed: invalid API key", LocalErrorCategory.AuthenticationFailed)]
    [InlineData("provider returned 403: {\"error\":\"forbidden\"}", LocalErrorCategory.AuthenticationFailed)]
    [InlineData("rate limited", LocalErrorCategory.RateLimited)]
    [InlineData("context window exceeded: 300000 tokens", LocalErrorCategory.ContextTooLong)]
    [InlineData("provider returned 503: upstream timed out", LocalErrorCategory.ProviderError)]
    [InlineData("provider returned 404: no such model", LocalErrorCategory.RequestRefused)]
    [InlineData("connection failed: error sending request", LocalErrorCategory.ConnectionFailed)]
    [InlineData("no model available: authentication failed: x", LocalErrorCategory.Other)]
    public void DaemonErrorsReadInBothLanguagesWithTheRawTextAsDetail(string raw, LocalErrorCategory category)
    {
        Assert.Equal(category, LocalErrorText.Classify(raw));
        foreach (var language in new[] { "en", "zh-Hans" })
        {
            using var _ = L.Use(language);
            var (text, detail) = LocalErrorText.Describe(raw);
            if (category == LocalErrorCategory.Other) { Assert.Equal((raw, null), (text, detail)); continue; }
            Assert.Equal(raw, detail);
            Assert.NotEqual(raw, text);
            Assert.Equal(language == "zh-Hans", text.Any(c => c >= '\u4e00' && c <= '\u9fff'));
        }
    }

    [Fact]
    public void ChineseCulturesPickTheSimplifiedTable()
    {
        Assert.Equal(L.SimplifiedChinese, L.Normalize("zh-Hans-CN"));
        Assert.Equal(L.SimplifiedChinese, L.Normalize("zh-CN"));
        Assert.Equal(L.English, L.Normalize("zh-TW"));
        Assert.Equal(L.English, L.Normalize("zh-Hant"));
        Assert.Equal(L.English, L.Normalize("fr-FR"));
    }

    [Fact]
    public void EveryChineseEntryKeepsItsPlaceholders()
    {
        var table = L.Table(L.SimplifiedChinese);
        Assert.True(table.Count > 200, $"only {table.Count} entries");
        foreach (var (key, value) in table)
        {
            var wanted = Placeholders(key);
            Assert.True(wanted.SetEquals(Placeholders(value)), $"\"{key}\" → \"{value}\"");
            // The translation must format with as many arguments as the key takes.
            var args = Enumerable.Range(0, wanted.Count).Select(i => (object?)$"a{i}").ToArray();
            _ = string.Format(value, args);
        }
    }

    [Fact]
    public void MissingKeysFallBackToEnglish()
    {
        using var _ = L.Use("zh-Hans");
        Assert.Equal("Not a key 7", L.T("Not a key {0}", 7));
    }

    private static HashSet<string> Placeholders(string text) =>
        System.Text.RegularExpressions.Regex.Matches(text.Replace("{{", "").Replace("}}", ""), @"\{\d+\}").Select(m => m.Value).ToHashSet();
}
