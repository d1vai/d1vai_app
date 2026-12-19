using System.Text.RegularExpressions;
using D1V.Controls.Text;
using D1V.Tests.Shared;

namespace D1V.Controls.Tests;

/// <summary>
/// Desktop QA, second pass: ~30 s after the daemon was killed mid-turn the app died with
/// 0xc000027b (COMException 0x800F1000, "element is already the child of another element"):
/// the interrupted notice's marker put its text block into a two-column grid and then, because it
/// had a Retry action, into a second grid too. Each element now goes into exactly one container.
/// </summary>
public class ElementReuseTests
{
    [Theory]
    [InlineData(false, false, "auto,*")]
    [InlineData(false, true, "auto,*,auto")]
    [InlineData(true, false, "auto,*,auto")]
    [InlineData(true, true, "auto,*,auto,auto")]
    public void TheMarkerHasOneColumnPerElement(bool details, bool action, string columns)
    {
        Assert.Equal(columns, TranscriptMarkerLayout.Columns(details, action));
        var (glyph, text, detailSlot, actionSlot) = TranscriptMarkerLayout.Slots(details, action);
        var used = new[] { glyph, text, detailSlot, actionSlot }.Where(s => s >= 0).ToList();
        // Distinct slots, one per element, and as many as the grid has columns.
        Assert.Equal(used.Count, used.Distinct().Count());
        Assert.Equal(columns.Split(',').Length, used.Count);
        Assert.Equal(details, detailSlot >= 0);
        Assert.Equal(action, actionSlot >= 0);
    }

    private static string MarkerBuild()
    {
        var source = File.ReadAllText(Path.Combine(SourceTree.Require(), "src", "D1V.Controls", "Transcript", "Cards.cs")).ReplaceLineEndings("\n");
        var start = source.IndexOf("public sealed class TranscriptMarker", StringComparison.Ordinal);
        var build = source.IndexOf("protected override UIElement Build()", start, StringComparison.Ordinal);
        var next = source.IndexOf("\n    }\n", build, StringComparison.Ordinal);
        return source[build..next];
    }

    [SourceFact]
    public void TheMarkersTextBlockGoesIntoOneContainer()
    {
        var build = MarkerBuild();
        var containers = Regex.Matches(build, @"UI\.(?:Row|Column|Columns)\((?<args>[^;]*)\);");
        var holding = containers.Count(m => Regex.IsMatch(m.Groups["args"].Value, @"\btextBlock\b"));
        Assert.Equal(1, holding);
        Assert.DoesNotMatch(@"Children\.Add\(\s*textBlock\b", build);
    }

    [SourceFact]
    public void TheLayoutHelpersRefuseAnElementThatAlreadyHasAParent()
    {
        var source = File.ReadAllText(Path.Combine(SourceTree.Require(), "src", "D1V.Controls", "Infrastructure", "UI.cs")).ReplaceLineEndings("\n");
        // Row, Column and Columns add their children through Adopt, which names the element and both parents.
        Assert.Contains("public static void Adopt(Panel panel, UIElement child)", source);
        foreach (var helper in new[] { "Row", "Column", "Columns" })
        {
            var at = Regex.Match(source, $@"public static \w+ {helper}\(");
            Assert.True(at.Success, helper);
            var body = source[at.Index..source.IndexOf("\n    }\n", at.Index, StringComparison.Ordinal)];
            Assert.Contains("Adopt(", body);
            Assert.DoesNotContain(".Children.Add(", body);
        }
    }

    [SourceFact]
    public void ABuildThatThrowsShowsAFallbackInsteadOfEndingTheApp()
    {
        var source = File.ReadAllText(Path.Combine(SourceTree.Require(), "src", "D1V.Controls", "Infrastructure", "D1VControl.cs")).ReplaceLineEndings("\n");
        var rebuild = source[source.IndexOf("public void Rebuild()", StringComparison.Ordinal)..];
        rebuild = rebuild[..rebuild.IndexOf("\n    }\n", StringComparison.Ordinal)];
        Assert.Contains("catch (Exception", rebuild);
        Assert.Contains("Fallback()", rebuild);
        Assert.Contains("AsyncHandler.Report", rebuild);
    }

    [Theory]
    [InlineData("ShowDetails", "Details", "详情")]
    [InlineData("HideDetails", "Hide details", "收起详情")]
    [InlineData("PartialAnswer", "Partial answer: the turn stopped before it finished", "部分回答：本轮在完成前停止")]
    [InlineData("RenderFailed", "This part of the conversation could not be shown.", "对话的这一部分无法显示。")]
    public void TheNewStringsExistInBothLanguages(string key, string english, string chinese)
    {
        string Value(string language) => Regex.Match(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Strings", language, "Resources.resw")),
            $"""<data name="{key}"[^>]*>\s*<value>(.*?)</value>""").Groups[1].Value;
        Assert.Equal(english, Value("en-US"));
        Assert.Equal(chinese, Value("zh-Hans"));
    }
}
