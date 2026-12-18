using System.Globalization;
using System.Text;
using D1V.Core.Json;
using D1V.Core.Protocol;

namespace D1V.Core.Composer;

// Port of the text model of ComposerMentions.swift without AppKit. The Swift composer edits an
// NSAttributedString: a mention is one attachment character (U+FFFC) drawn as a chip, and a
// `/command` accepted from the menu is a run with a custom attribute. Here the same draft is a
// plain string plus the positions of its chips and command tokens (UTF-16 offsets), so a view
// can draw it any way it likes and every rule stays testable.

/// <summary>
/// A mention in the composer's text: one placeholder character (U+FFFC) drawn as a chip, so it is
/// selected, moved and deleted as a unit. The message text gets <c>@label</c> in its place.
/// </summary>
/// <param name="Display">What the chip shows: a file's name or a session's title.</param>
public sealed record ComposerChip(LocalMention Mention, string Display)
{
    /// <summary>The character that stands for a chip in <see cref="ComposerText.String"/>.</summary>
    public const char Placeholder = '￼';

    public ComposerChip(LocalMention mention) : this(mention, DefaultDisplay(mention)) { }

    /// <summary>The text that stands for the mention in the message.</summary>
    public string Token => "@" + Mention.Label;

    /// <summary>The icon key of the chip (SF Symbol names, mapped by the view).</summary>
    public string Symbol => SymbolFor(Mention);

    /// <summary>What the chip draws: long names keep their start and end around an ellipsis.</summary>
    public string Label
    {
        get
        {
            var info = new StringInfo(Display);
            if (info.LengthInTextElements <= 40) return Display;
            return info.SubstringByTextElements(0, 18) + "…" + info.SubstringByTextElements(info.LengthInTextElements - 18);
        }
    }

    public static string DefaultDisplay(LocalMention mention)
    {
        if (mention.Kind != LocalMentionKind.File) return mention.Label;
        var path = mention.Value;
        var isFolder = path.EndsWith('/');
        var name = PathText.LastComponent(isFolder ? path[..^1] : path);
        return isFolder ? name + "/" : name;
    }

    public static string SymbolFor(LocalMention mention) => mention.Kind switch
    {
        LocalMentionKind.File => mention.Value.EndsWith('/') ? "folder" : "doc",
        LocalMentionKind.Session => "bubble.left.and.bubble.right",
        _ => "at",
    };
}

/// <summary>A chip and the offset of its placeholder character.</summary>
public readonly record struct ComposerChipRun(int Location, ComposerChip Chip);

/// <summary>
/// A <c>/name</c> token a command accepted from the <c>/</c> menu leaves in the field: drawn in the
/// accent colour and deleted as one unit. Its text is always <c>/</c> + <c>Name</c>.
/// </summary>
public readonly record struct ComposerCommandSpan(int Location, int Length, string Name)
{
    public int End => Location + Length;
    public ComposerTextRange Range => new(Location, Length);
}

/// <summary>What is sent for a draft: the plain text with each chip as <c>@label</c>, and the mentions in order of appearance (each once).</summary>
public sealed record ComposerTextExport(string Text, ValueList<LocalMention> Mentions);

/// <summary>
/// The composer's draft: plain text with mention chips (one <see cref="ComposerChip.Placeholder"/>
/// each) and command tokens. Immutable; edits return a new value.
/// </summary>
public sealed record ComposerText
{
    public static readonly ComposerText Empty = new("", ValueList<ComposerChipRun>.Empty, ValueList<ComposerCommandSpan>.Empty);

    public ComposerText(string @string, ValueList<ComposerChipRun> chips, ValueList<ComposerCommandSpan> commands)
    {
        String = @string;
        Chips = chips;
        Commands = commands;
    }

    /// <summary>The text, a placeholder character for each chip.</summary>
    public string String { get; }
    /// <summary>The chips, in order of their placeholder.</summary>
    public ValueList<ComposerChipRun> Chips { get; }
    /// <summary>The command tokens, in order.</summary>
    public ValueList<ComposerCommandSpan> Commands { get; }

    public int Length => String.Length;
    public bool IsEmpty => String.Length == 0;

    public static ComposerText Plain(string text) => text.Length == 0 ? Empty : new(text, ValueList<ComposerChipRun>.Empty, ValueList<ComposerCommandSpan>.Empty);

    /// <summary>A mention chip followed by a space, ready to insert.</summary>
    public static ComposerText Chip(LocalMention mention, string? display = null) =>
        new(ComposerChip.Placeholder + " ", [new ComposerChipRun(0, new ComposerChip(mention, display ?? ComposerChip.DefaultDisplay(mention)))],
            ValueList<ComposerCommandSpan>.Empty);

    /// <summary><c>/name</c> as a command token, then a plain space.</summary>
    public static ComposerText CommandToken(string name) =>
        new("/" + name + " ", ValueList<ComposerChipRun>.Empty, [new ComposerCommandSpan(0, name.Length + 1, name)]);

    public static ComposerText operator +(ComposerText a, ComposerText b)
    {
        if (b.IsEmpty) return a;
        if (a.IsEmpty) return b;
        var offset = a.Length;
        return new(a.String + b.String,
            a.Chips.Concat(b.Chips.Select(c => c with { Location = c.Location + offset })).ToValueList(),
            a.Commands.Concat(b.Commands.Select(c => c with { Location = c.Location + offset })).ToValueList());
    }

    /// <summary>The chip whose placeholder is at <paramref name="index"/>, if any.</summary>
    public ComposerChip? ChipAt(int index)
    {
        foreach (var run in Chips)
            if (run.Location == index) return run.Chip;
        return null;
    }

    /// <summary>
    /// The text with <paramref name="range"/> replaced by <paramref name="replacement"/>. Chips inside the
    /// range go; a command token the edit touches inside loses its token look (it no longer reads
    /// <c>/name</c>); text inserted right after a token is plain text, never more of the token.
    /// </summary>
    public ComposerText Replacing(ComposerTextRange range, ComposerText replacement)
    {
        if (range.Location < 0 || range.End > Length) throw new ArgumentOutOfRangeException(nameof(range));
        var delta = replacement.Length - range.Length;
        var chips = new List<ComposerChipRun>();
        foreach (var run in Chips)
            if (run.Location < range.Location) chips.Add(run);
        foreach (var run in replacement.Chips) chips.Add(run with { Location = run.Location + range.Location });
        foreach (var run in Chips)
            if (run.Location >= range.End) chips.Add(run with { Location = run.Location + delta });

        var commands = new List<ComposerCommandSpan>();
        foreach (var span in Commands)
        {
            // Wholly before the edit (text typed right after a token stays plain): kept.
            if (span.End <= range.Location) commands.Add(span);
            // Wholly after it: moved.
            else if (span.Location >= range.End) commands.Add(span with { Location = span.Location + delta });
            // Edited inside: no longer reads `/name`, so it is plain text now.
        }
        foreach (var span in replacement.Commands) commands.Add(span with { Location = span.Location + range.Location });

        var text = String[..range.Location] + replacement.String + String[range.End..];
        return new ComposerText(text, chips.OrderBy(c => c.Location).ToValueList(), commands.OrderBy(c => c.Location).ToValueList()).Validated();
    }

    /// <summary>The text with <paramref name="range"/> replaced by plain text.</summary>
    public ComposerText Replacing(ComposerTextRange range, string replacement) => Replacing(range, Plain(replacement));

    /// <summary>
    /// Drops what no longer holds: chips whose placeholder is gone, and command tokens whose
    /// runs no longer read <c>/name</c> (ComposerCommandToken.validate).
    /// </summary>
    public ComposerText Validated()
    {
        var chipsOk = Chips.All(c => c.Location >= 0 && c.Location < Length && String[c.Location] == ComposerChip.Placeholder);
        var commandsOk = Commands.All(IsIntact);
        if (chipsOk && commandsOk) return this;
        return new ComposerText(String,
            Chips.Where(c => c.Location >= 0 && c.Location < Length && String[c.Location] == ComposerChip.Placeholder).ToValueList(),
            Commands.Where(IsIntact).ToValueList());
    }

    private bool IsIntact(ComposerCommandSpan span) =>
        span.Location >= 0 && span.End <= Length && string.CompareOrdinal(String, span.Location, "/" + span.Name, 0, span.Length) == 0
        && span.Length == span.Name.Length + 1;

    /// <summary>The command token that ends at <paramref name="location"/>, if any (Backspace there removes it whole).</summary>
    public ComposerTextRange? CommandRange(int endingAt)
    {
        if (endingAt <= 0 || endingAt > Length) return null;
        foreach (var span in Commands)
            if (span.End == endingAt) return span.Range;
        return null;
    }

    /// <summary>The command names marked in the text, in order (tests, accessibility).</summary>
    public IReadOnlyList<string> CommandNames => Commands.Select(c => c.Name).ToList();

    /// <summary>
    /// The plain text, with each mention chip written as <c>@label</c>, and the mentions in order
    /// of appearance (each once). A stray placeholder that is not a chip (pasted rich text) is dropped.
    /// </summary>
    public ComposerTextExport Export(ComposerTextRange? range = null)
    {
        var r = range ?? new ComposerTextRange(0, Length);
        var output = new StringBuilder(r.Length);
        var mentions = new List<LocalMention>();
        for (var i = r.Location; i < r.End; i++)
        {
            var c = String[i];
            if (c != ComposerChip.Placeholder)
            {
                output.Append(c);
                continue;
            }
            if (ChipAt(i) is { } chip)
            {
                output.Append(chip.Token);
                if (!mentions.Contains(chip.Mention)) mentions.Add(chip.Mention);
            }
        }
        return new ComposerTextExport(output.ToString(), mentions.ToValueList());
    }

    public override string ToString() => String;
}
