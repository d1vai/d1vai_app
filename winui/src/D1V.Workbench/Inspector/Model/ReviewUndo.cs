using System.Text;
using System.Text.RegularExpressions;

namespace D1V.Workbench.Inspector;

public static class ReviewUndo
{
    private static readonly UTF8Encoding Utf8 = new(false, true);

    // Validate every edit before replacing a file. Never patch a different location by guessing.
    public static void Apply(string cwd, string path, IReadOnlyList<string> newestFirst)
    {
        var root = Path.GetFullPath(cwd);
        var file = Path.GetFullPath(path, root);
        var relative = Path.GetRelativePath(root, file);
        if (Path.IsPathRooted(relative) || relative.Contains(':') || relative.Split(Path.DirectorySeparatorChar).Contains(".."))
            throw new InvalidDataException();
        var current = root;
        foreach (var part in relative.Split(Path.DirectorySeparatorChar))
        {
            current = Path.Combine(current, part);
            if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException();
        }
        if (new FileInfo(file).Length > 8_388_608) throw new InvalidDataException();
        var bytes = File.ReadAllBytes(file);
        var original = Utf8.GetString(bytes);
        if (original.Contains('\0')) throw new InvalidDataException();
        var bom = original.StartsWith('\uFEFF') ? "\uFEFF" : "";
        var text = original[bom.Length..];
        foreach (var diff in newestFirst) text = Reverse(path, text, diff);
        if (bom + text == original) throw new InvalidDataException();
        var temp = Path.Combine(Path.GetDirectoryName(file)!, Path.GetRandomFileName());
        try
        {
            File.WriteAllText(temp, bom + text, Utf8);
            if (!File.ReadAllBytes(file).AsSpan().SequenceEqual(bytes)) throw new InvalidDataException();
            File.Replace(temp, file, null);
        }
        finally { File.Delete(temp); }
    }

    private static string Reverse(string path, string text, string diff)
    {
        var rows = diff.Split('\n');
        if (rows.Length < 4 || rows[0] != "--- a/" + path || rows[1] != "+++ b/" + path) throw new InvalidDataException();
        var lines = text.Split('\n').Select(s => s + "\n").ToList();
        if (text.EndsWith('\n') || text.Length == 0) lines.RemoveAt(lines.Count - 1);
        else lines[^1] = lines[^1][..^1];
        var patches = new List<(int Start, List<string> Before, List<string> After)>();
        int i = 2, end = rows.Length - (diff.EndsWith('\n') ? 1 : 0);
        while (i < end)
        {
            var match = Regex.Match(rows[i++], @"^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@");
            if (!match.Success) throw new InvalidDataException();
            int Count(int g) => match.Groups[g].Success ? int.Parse(match.Groups[g].Value) : 1;
            var start = int.Parse(match.Groups[2].Value) - (Count(3) == 0 ? 0 : 1);
            List<string> before = [], after = [];
            while (i < end && !rows[i].StartsWith("@@ ", StringComparison.Ordinal))
            {
                var raw = rows[i++];
                if (raw.Length == 0 || !" +-".Contains(raw[0])) throw new InvalidDataException();
                var noNewline = i < end && rows[i] == @"\ No newline at end of file";
                if (noNewline) i++;
                var value = raw[1..] + (noNewline ? "" : "\n");
                if (raw[0] != '+') before.Add(value);
                if (raw[0] != '-') after.Add(value);
            }
            if (before.Count != Count(1) || after.Count != Count(3)) throw new InvalidDataException();
            patches.Add((start, before, after));
        }
        int limit = lines.Count;
        foreach (var (start, before, after) in patches.AsEnumerable().Reverse())
        {
            if (start < 0 || start > limit - after.Count || (after.Count == 0 && lines.Count != 0)
                || !lines.GetRange(start, after.Count).SequenceEqual(after)) throw new InvalidDataException();
            lines.RemoveRange(start, after.Count);
            lines.InsertRange(start, before);
            limit = start;
        }
        return string.Concat(lines);
    }
}
