using D1V.Core.Protocol;
using D1V.Core.Workbench;

namespace D1V.Core.Tests;

/// <summary>
/// Port of TaskOutputBufferIncrementalTests.swift: <see cref="TaskOutputBuffer"/> keeps its lines
/// and length as reads arrive; this checks it against splitting and trimming the whole text after
/// every read. (Lengths are UTF-16 code units and <c>\r\n</c> ends a line, as in the C# buffer.)
/// </summary>
public class TaskOutputBufferIncrementalTests
{
    private sealed class Reference
    {
        public string Text = "";
        public long? NextOffset;

        public void Append(LocalTasksTailResult result)
        {
            if (NextOffset is { } previous && result.NextOffset < previous) Text = "";
            Text += result.Text;
            if (Text.Length > TaskOutputBuffer.Limit)
            {
                var suffix = Text[^TaskOutputBuffer.Limit..];
                var newline = suffix.IndexOf('\n');
                Text = newline >= 0 ? suffix[(newline + 1)..] : char.IsLowSurrogate(suffix[0]) ? suffix[1..] : suffix;
            }
            NextOffset = result.NextOffset;
        }

        public List<string> Lines
        {
            get
            {
                var all = Text.Split('\n').ToList();
                if (all[^1].Length == 0) all.RemoveAt(all.Count - 1);
                return all.Select(l => l.EndsWith('\r') ? l[..^1] : l).ToList();
            }
        }
    }

    [Fact]
    public void MatchesSplittingTheWholeText()
    {
        var random = new Random(20261218);
        var buffer = new TaskOutputBuffer();
        var reference = new Reference();
        long offset = 0;
        string[] pieces = ["build ok\n", "\n", "partial ", "line\r", "\nnext\n", "é", "́x\n", "", "😀", new string('y', 9_000) + "\n"];
        for (var step = 0; step < 400; step++)
        {
            var chunk = string.Concat(Enumerable.Range(0, random.Next(1, 31)).Select(_ => pieces[random.Next(pieces.Length)]));
            if (step % 97 == 96) offset = 0; // the log was rewritten
            else offset += System.Text.Encoding.UTF8.GetByteCount(chunk);
            var result = new LocalTasksTailResult(chunk, offset);
            buffer.Append(result);
            reference.Append(result);
            Assert.True(reference.Text == buffer.Text, $"step {step}");
            Assert.True(reference.Lines.SequenceEqual(buffer.Lines("")), $"step {step}");
            Assert.Equal(reference.NextOffset, buffer.NextOffset);
        }
        Assert.Equal(reference.Lines.Where(l => l.Contains("build")), buffer.Lines("build"));
    }
}
