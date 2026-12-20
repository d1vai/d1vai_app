using D1V.Workbench.Inspector;

public sealed class ReviewUndoTests
{
    [Fact]
    public void ChecksEveryEditBeforeWriting()
    {
        var root = Directory.CreateTempSubdirectory();
        try
        {
            var file = Path.Combine(root.FullName, "a");
            const string first = "--- a/a\n+++ b/a\n@@ -1 +1 @@\n-old\r\n+middle\r\n";
            const string last = "--- a/a\n+++ b/a\n@@ -1 +1 @@\n-middle\r\n+new\r\n";
            File.WriteAllText(file, "new\r\nuntouched");
            Assert.Throws<InvalidDataException>(() => ReviewUndo.Apply(root.FullName, "a", [last, last]));
            Assert.Equal("new\r\nuntouched", File.ReadAllText(file));
            ReviewUndo.Apply(root.FullName, "a", [last, first]);
            Assert.Equal("old\r\nuntouched", File.ReadAllText(file));
            Assert.Throws<InvalidDataException>(() => ReviewUndo.Apply(root.FullName, "../a", [first]));
        }
        finally { root.Delete(true); }
    }
}
