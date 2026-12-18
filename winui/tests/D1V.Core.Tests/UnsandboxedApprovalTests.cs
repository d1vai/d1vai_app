using System.Text;
using System.Text.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Tests;

/// <summary>The daemon marks approvals that run without a sandbox (Windows shell commands); the flag is additive.</summary>
public class UnsandboxedApprovalTests
{
    [Fact]
    public void ReadsAndWritesTheFlag()
    {
        using var marked = JsonDocument.Parse("""{"id":"a1","call_id":"c1","tool":"shell","summary":"Run dir","subject":"dir","unsandboxed":true}""");
        var approval = LocalApproval.Read(marked.RootElement);
        Assert.True(approval.Unsandboxed);
        Assert.Null(approval.GrantPattern);
        Assert.Contains("\"unsandboxed\":true", Write(approval));

        using var plain = JsonDocument.Parse("""{"id":"a2","call_id":"c2","tool":"write","summary":"Edit","subject":"a.txt","grant_pattern":"a.txt"}""");
        var older = LocalApproval.Read(plain.RootElement);
        Assert.False(older.Unsandboxed);
        Assert.DoesNotContain("unsandboxed", Write(older));
    }

    private static string Write(LocalApproval approval)
    {
        using var stream = new MemoryStream();
        using (var writer = new Utf8JsonWriter(stream)) approval.Write(writer);
        return Encoding.UTF8.GetString(stream.ToArray());
    }
}
