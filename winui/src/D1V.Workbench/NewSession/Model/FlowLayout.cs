namespace D1V.Workbench.NewSession;

/// <summary>Items left to right, wrapping to the next line when the width runs out.</summary>
public static class FlowLayout
{
    public readonly record struct Slot(double X, double Y, double Width, double Height);

    public static (IReadOnlyList<Slot> Slots, double Width, double Height) Arrange(
        IReadOnlyList<(double Width, double Height)> items, double available, double spacing, double lineSpacing)
    {
        var slots = new Slot[items.Count];
        double x = 0, y = 0, line = 0, widest = 0;
        var start = 0;
        for (var i = 0; i < items.Count; i++)
        {
            var (width, height) = items[i];
            width = Math.Min(width, available);
            // A collapsed item takes no room and no spacing.
            if (width <= 0) { slots[i] = new(x, y, 0, 0); continue; }
            if (x > 0 && x + width > available)
            {
                Center(start, i, line);
                y += line + lineSpacing;
                x = 0;
                line = 0;
                start = i;
            }
            slots[i] = new(x, y, width, height);
            widest = Math.Max(widest, x + width);
            x += width + spacing;
            line = Math.Max(line, height);
        }
        Center(start, items.Count, line);
        return (slots, widest, y + line);

        // Items of one line share its vertical centre.
        void Center(int from, int to, double height)
        {
            for (var j = from; j < to; j++)
                if (slots[j].Height > 0) slots[j] = slots[j] with { Y = slots[j].Y + (height - slots[j].Height) / 2 };
        }
    }
}
