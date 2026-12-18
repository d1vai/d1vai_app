namespace D1V.Controls.Markdown;

/// <summary>
/// Type scale and spacing of rendered Markdown (the Mac app's <c>MarkdownStyle.workbench</c>): body
/// 15, code 13, headings 22/19/17, line height 1.45×. Colours come from the palette of the theme.
/// </summary>
public sealed record MarkdownStyle(double BodySize = 15)
{
    public static MarkdownStyle Workbench { get; } = new();
    /// <summary>Smaller text for captions and side chats.</summary>
    public static MarkdownStyle Compact { get; } = new(13);

    public double CodeSize => Math.Round(BodySize * 0.88);
    public double InlineCodeSize => Math.Round(BodySize * 0.9);
    public double LineHeight => Math.Round(BodySize * 1.45);
    /// <summary>Space between blocks (paragraphs, code blocks, tables).</summary>
    public double BlockSpacing => Math.Round(BodySize * 0.8);
    /// <summary>Space between the items of a tight list.</summary>
    public double ItemSpacing => Math.Round(BodySize * 0.3);
    public double CornerRadius => 8;

    public double HeadingSize(int level) => level switch
    {
        1 => Math.Round(BodySize * 1.45),
        2 => Math.Round(BodySize * 1.25),
        3 => Math.Round(BodySize * 1.1),
        _ => BodySize,
    };

    /// <summary>Extra space above a heading that follows other content (on top of the block spacing).</summary>
    public double HeadingSpacing(int level) => Math.Round(BodySize * (level <= 2 ? 1.5 : 1.15)) - BlockSpacing;
}
