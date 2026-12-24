namespace D1V.Workbench.Tasks;

/// <summary>Which quiet columns a task row has room for. The widths are fixed so the values line up from row to row and do not move as they change.</summary>
public readonly record struct TaskRowColumns(double Ports, double Resources, double Status, bool PortsInline)
{
    public const double PortsWidth = 112, ResourcesWidth = 116, StatusWidth = 92;

    /// <summary>The columns of a row <paramref name="width"/> wide on the Background Tasks page.</summary>
    public static TaskRowColumns For(double width) =>
        width >= 600 ? new(PortsWidth, ResourcesWidth, StatusWidth, false)
        : width >= 460 ? new(PortsWidth, 0, StatusWidth, false)
        : new(0, 0, StatusWidth, true);
}

/// <summary>Where the selected task's detail goes: beside the list, or over the whole board in a narrow window.</summary>
public readonly record struct TaskDetailPlacement(bool FullPage, double Width)
{
    public const double SideBySideFrom = 820;

    public static TaskDetailPlacement For(double boardWidth) =>
        boardWidth < SideBySideFrom ? new(true, double.NaN) : new(false, Math.Clamp(Math.Round(boardWidth * 0.4), 340, 480));
}

/// <summary>A scrolling log follows new output only while the reader is at its end.</summary>
public static class OutputFollow
{
    public static bool IsAtEnd(double offset, double scrollable) => scrollable - offset <= 8;
}

/// <summary>What the output box says when there is no text in it; the key of a view string, or null when there is text.</summary>
public static class OutputPlaceholder
{
    public static string? Key(bool loaded, bool hasText, bool ended) =>
        hasText ? null : !loaded ? "Tasks_LoadingOutput" : ended ? "Tasks_NoOutputEnded" : "Tasks_NoOutput";
}

/// <summary>
/// A wrapping row: items flow left to right and start a new line when they do not fit. With
/// <paramref name="lastAtEnd"/> the last item sits at the right edge while it shares the first line.
/// </summary>
public static class FlowLayout
{
    public static (IReadOnlyList<(double X, double Y)> Positions, double Width, double Height) Arrange(
        IReadOnlyList<(double Width, double Height)> sizes, double width, double gap, double lineGap, bool lastAtEnd)
    {
        var positions = new (double X, double Y)[sizes.Count];
        double x = 0, y = 0, line = 0, widest = 0;
        var lineStart = 0;
        void CentreLine(int end)
        {
            for (var i = lineStart; i < end; i++) positions[i].Y += Math.Floor((line - sizes[i].Height) / 2);
        }
        for (var i = 0; i < sizes.Count; i++)
        {
            var (w, h) = sizes[i];
            if (x > 0 && x + w > width)
            {
                CentreLine(i);
                y += line + lineGap;
                x = 0;
                line = 0;
                lineStart = i;
            }
            positions[i] = (x, y);
            widest = Math.Max(widest, x + w);
            x += w + gap;
            line = Math.Max(line, h);
        }
        CentreLine(sizes.Count);
        var last = sizes.Count - 1;
        if (lastAtEnd && last >= 0 && !double.IsInfinity(width) && positions[last].Y < sizes[0].Height)
            positions[last].X = Math.Max(positions[last].X, width - sizes[last].Width);
        return (positions, widest, y + line);
    }
}

/// <summary>The clock of the scheduled-task form, written the way the schedule list writes times.</summary>
public static class ScheduleClock
{
    public static string Identifier(bool chinese) => chinese ? "24HourClock" : "12HourClock";

    public static string Text(TimeSpan time, bool chinese) =>
        DateTime.Today.Add(time).ToString(chinese ? "HH:mm" : "h:mm tt", System.Globalization.CultureInfo.GetCultureInfo(chinese ? "zh-CN" : "en-US"));
}
