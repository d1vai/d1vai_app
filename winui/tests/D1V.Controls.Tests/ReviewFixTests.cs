using System.Text.RegularExpressions;
using D1V.Controls.Text;
using D1V.Tests.Shared;

namespace D1V.Controls.Tests;

/// <summary>The approval card's rules: unsandboxed calls are approved each time, and a rejection keeps its note.</summary>
public class ApprovalCardRulesTests
{
    [Fact]
    public void UnsandboxedCallsAreNeverGrantedAndSaySo()
    {
        Assert.True(ApprovalCardRules.ShowsAlwaysAllow("src/**", unsandboxed: false));
        Assert.False(ApprovalCardRules.ShowsAlwaysAllow("src/**", unsandboxed: true));
        // No grant_pattern: nothing to allow always.
        Assert.False(ApprovalCardRules.ShowsAlwaysAllow(null, unsandboxed: false));
        Assert.False(ApprovalCardRules.ShowsAlwaysAllow("", unsandboxed: false));
        Assert.True(ApprovalCardRules.ShowsUnsandboxedNote(unsandboxed: true, pending: true));
        Assert.False(ApprovalCardRules.ShowsUnsandboxedNote(unsandboxed: true, pending: false));
        Assert.False(ApprovalCardRules.ShowsUnsandboxedNote(unsandboxed: false, pending: true));
        // An MCP server is allowed for later sessions too.
        Assert.False(ApprovalCardRules.ShowsUnsandboxedNote(unsandboxed: true, pending: true, tool: "mcp"));
    }

    [Fact]
    public void AnMcpServerApprovalSaysAllowNotAllowOnce()
    {
        Assert.Equal("Allow", ApprovalCardRules.AllowButtonKey("mcp"));
        Assert.Equal("AllowOnce", ApprovalCardRules.AllowButtonKey("shell"));
    }

    [Fact]
    public void ARejectionKeepsItsNote()
    {
        Assert.Equal("use the staging bucket", ApprovalCardRules.RejectionNote(rejected: true, "  use the staging bucket \n"));
        Assert.Null(ApprovalCardRules.RejectionNote(rejected: true, "   "));
        Assert.Null(ApprovalCardRules.RejectionNote(rejected: false, "note"));
    }

    [Fact]
    public void TheUnsandboxedNoteReadsAsReviewed()
    {
        string Value(string language) => Regex.Match(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Strings", language, "Resources.resw")),
            """<data name="Unsandboxed"[^>]*>\s*<value>(.*?)</value>""").Groups[1].Value;
        Assert.Equal("Runs without a sandbox — approved each time", Value("en-US"));
        Assert.Equal("在沙盒之外运行——每次都需要批准", Value("zh-Hans"));
    }
}

/// <summary>A huge Markdown block is shown cut, with how much is left out; the text itself is never cut.</summary>
public class MarkdownBlockCapTests
{
    [Fact]
    public void LongBlocksAreCutWithTheCountLeftOut()
    {
        var text = new string('a', 25_000);
        var (shown, omitted) = MarkdownBlockCap.Cut(text);
        Assert.Equal(MarkdownBlockCap.MaxShownLength, shown.Length);
        Assert.Equal(5_000, omitted);
        Assert.Equal(text, shown + text[shown.Length..]); // Copy uses the source text: nothing is lost
        Assert.Equal(("short", 0), MarkdownBlockCap.Cut("short"));
    }

    [Fact]
    public void ACutNeverSplitsASurrogatePair()
    {
        var text = new string('a', MarkdownBlockCap.MaxShownLength - 1) + "😀" + "tail";
        var (shown, omitted) = MarkdownBlockCap.Cut(text);
        Assert.False(char.IsHighSurrogate(shown[^1]));
        Assert.Equal(text.Length, shown.Length + omitted);
    }
}

/// <summary>Every string table of the app has both languages, with the same keys and placeholders.</summary>
public class ResourceParityTests
{
    private static Dictionary<string, string> Read(string path) =>
        Regex.Matches(File.ReadAllText(path), """<data name="([^"]+)"[^>]*>\s*<value>(.*?)</value>""", RegexOptions.Singleline)
            .ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value);

    [SourceFact]
    public void EveryResourceKeyHasEnglishAndChinese()
    {
        var src = Path.Combine(SourceTree.Require(), "src");
        var english = Directory.EnumerateFiles(src, "*.resw", SearchOption.AllDirectories)
            .Where(p => p.Replace('\\', '/').Contains("/Strings/en-US/") && !p.Contains($"{Path.DirectorySeparatorChar}obj{Path.DirectorySeparatorChar}"))
            .ToList();
        Assert.True(english.Count >= 5, $"only {english.Count} English tables found");
        var problems = new List<string>();
        foreach (var en in english)
        {
            var zhPath = en.Replace($"{Path.DirectorySeparatorChar}en-US{Path.DirectorySeparatorChar}", $"{Path.DirectorySeparatorChar}zh-Hans{Path.DirectorySeparatorChar}");
            var name = Path.GetRelativePath(src, en);
            if (!File.Exists(zhPath)) { problems.Add($"{name}: no zh-Hans table"); continue; }
            var a = Read(en);
            var b = Read(zhPath);
            foreach (var key in a.Keys.Except(b.Keys)) problems.Add($"{name}: {key} has no Chinese");
            foreach (var key in b.Keys.Except(a.Keys)) problems.Add($"{name}: {key} has no English");
            foreach (var key in a.Keys.Intersect(b.Keys))
            {
                if (b[key].Trim().Length == 0) problems.Add($"{name}: {key} is empty in Chinese");
                var pa = Regex.Matches(a[key], @"\{\d+[^}]*\}").Select(m => m.Value).Distinct().Order();
                var pb = Regex.Matches(b[key], @"\{\d+[^}]*\}").Select(m => m.Value).Distinct().Order();
                if (!pa.SequenceEqual(pb)) problems.Add($"{name}: {key} placeholders differ");
            }
        }
        Assert.True(problems.Count == 0, string.Join("\n", problems));
    }
}
