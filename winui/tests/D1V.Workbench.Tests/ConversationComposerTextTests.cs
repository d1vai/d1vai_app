using D1V.Core.Composer;
using D1V.Core.Protocol;
using D1V.Workbench.Composer;
using D1V.Workbench.Conversation;

namespace D1V.Workbench.Tests;

/// <summary>The plain text box's view of Core's draft with mention chips, and the slot diff of the list.</summary>
public sealed class ConversationComposerTextTests
{
    private static ComposerText Draft() =>
        ComposerText.Plain("look at ") + ComposerText.Chip(LocalMention.File("src/parser.ts")) + ComposerText.Plain("please");

    [Fact]
    public void ChipsReadAsTheirTokens()
    {
        var p = ComposerTextProjection.Of(Draft());
        Assert.Equal("look at @src/parser.ts please", p.View);
        Assert.Equal(8, p.ViewIndex(8));
        Assert.Equal(8 + "@src/parser.ts".Length, p.ViewIndex(9));
        Assert.Equal(8, p.ModelIndexFloor(12)); // inside the token: the chip's start
        Assert.Equal(9, p.ModelIndexCeiling(12)); // and after it
    }

    [Fact]
    public void TypingOutsideATokenIsAPlainEdit()
    {
        var p = ComposerTextProjection.Of(Draft());
        var edit = p.EditFor("look at @src/parser.ts please!")!.Value;
        Assert.Equal(new ComposerTextRange(p.Model.Length, 0), edit.Range);
        Assert.Equal("!", edit.Replacement);
        var after = p.Model.Replacing(edit.Range, edit.Replacement);
        Assert.Single(after.Chips);
    }

    [Fact]
    public void BackspaceIntoATokenTakesTheWholeChip()
    {
        var p = ComposerTextProjection.Of(Draft());
        var edit = p.EditFor("look at @src/parser.t please")!.Value;
        Assert.Equal(new ComposerTextRange(8, 1), edit.Range);
        var after = p.Model.Replacing(edit.Range, edit.Replacement);
        Assert.Empty(after.Chips);
        Assert.Equal("look at  please", ComposerTextProjection.Of(after).View);
    }

    [Fact]
    public void SelectionMapsToTheModel()
    {
        var p = ComposerTextProjection.Of(Draft());
        Assert.Equal(ComposerTextRange.Caret(9), p.ModelSelection(p.View.Length - "please".Length - 1, 0));
        Assert.Equal(new ComposerTextRange(8, 1), p.ModelSelection(10, 3));
    }

    [Fact]
    public void DiffInsertsRemovesAndUpdatesInPlace()
    {
        var slots = new System.Collections.ObjectModel.ObservableCollection<RowSlot>();
        RowDiff.Apply(slots, [new LiveStatusRow("a", 1), new LiveStatusRow("b", 1), new LiveStatusRow("c", 1)]);
        var b = slots[1];
        var changes = 0;
        b.Changed += (_, _) => changes++;
        var result = RowDiff.Apply(slots, [new LiveStatusRow("a", 1), new LiveStatusRow("b", 2), new LiveStatusRow("d", 1)]);
        Assert.Equal(new RowDiff.Result(1, 1, 1), result);
        Assert.Same(b, slots[1]);
        Assert.Equal(1, changes);
        Assert.Equal(["a", "b", "d"], slots.Select(s => s.Key));
        // Only the tail.
        RowDiff.Apply(slots, [new LiveStatusRow("e", 1)], start: 2);
        Assert.Equal(["a", "b", "e"], slots.Select(s => s.Key));
    }
}
