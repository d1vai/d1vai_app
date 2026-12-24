using D1V.Tests.Shared;
using D1V.Workbench.Tasks;

namespace D1V.Workbench.Tests;

/// <summary>The layout rules of the Tasks and Scheduled views.</summary>
public sealed class TasksDesignTests
{
    [Theory]
    [InlineData(900, 112, 116, false)]
    [InlineData(520, 112, 0, false)]
    [InlineData(400, 0, 0, true)]
    public void Row_columns_give_way_as_the_row_narrows(double width, double ports, double resources, bool inline)
    {
        var columns = TaskRowColumns.For(width);
        Assert.Equal((ports, resources, inline), (columns.Ports, columns.Resources, columns.PortsInline));
    }

    [Fact]
    public void The_detail_covers_the_board_in_a_narrow_window()
    {
        // About the board's width in windows 560, 900 and 1280 wide.
        Assert.True(TaskDetailPlacement.For(540).FullPage);
        Assert.True(TaskDetailPlacement.For(640).FullPage);
        var side = TaskDetailPlacement.For(1000);
        Assert.False(side.FullPage);
        Assert.Equal(400, side.Width);
        Assert.Equal(340, TaskDetailPlacement.For(820).Width);
        Assert.Equal(480, TaskDetailPlacement.For(2000).Width);
    }

    [Fact]
    public void Output_is_followed_only_from_its_end()
    {
        Assert.True(OutputFollow.IsAtEnd(0, 0));
        Assert.True(OutputFollow.IsAtEnd(995, 1000));
        Assert.False(OutputFollow.IsAtEnd(500, 1000));
    }

    [Fact]
    public void The_output_box_says_why_it_is_empty()
    {
        Assert.Equal("Tasks_LoadingOutput", OutputPlaceholder.Key(loaded: false, hasText: false, ended: false));
        Assert.Equal("Tasks_NoOutput", OutputPlaceholder.Key(true, false, false));
        Assert.Equal("Tasks_NoOutputEnded", OutputPlaceholder.Key(true, false, true));
        Assert.Null(OutputPlaceholder.Key(true, true, true));
    }

    [Fact]
    public void The_last_filter_group_is_at_the_right_until_it_wraps()
    {
        (double, double)[] sizes = [(100, 32), (100, 32), (200, 32)];
        var wide = FlowLayout.Arrange(sizes, 600, 8, 8, lastAtEnd: true);
        Assert.Equal((400, 0), wide.Positions[2]);
        Assert.Equal(32, wide.Height);
        var narrow = FlowLayout.Arrange(sizes, 300, 8, 8, lastAtEnd: true);
        Assert.Equal((0, 40), narrow.Positions[2]);
        Assert.Equal(72, narrow.Height);
        Assert.All(narrow.Positions.Select((p, i) => p.X + sizes[i].Item1), right => Assert.True(right <= 300));
    }

    [Fact]
    public void The_schedule_time_says_morning_or_uses_24_hours()
    {
        Assert.Equal("9:00 AM", ScheduleClock.Text(new TimeSpan(9, 0, 0), chinese: false));
        Assert.Equal("21:05", ScheduleClock.Text(new TimeSpan(21, 5, 0), chinese: true));
        Assert.Equal("12HourClock", ScheduleClock.Identifier(false));
        Assert.Equal("24HourClock", ScheduleClock.Identifier(true));
    }

    [SourceFact]
    public void The_task_views_use_the_solid_stop_and_no_outline_one()
    {
        foreach (var file in SourceTree.CSharpFiles(Path.Combine("src", "D1V.Workbench", "Tasks")))
        {
            var code = File.ReadAllText(file);
            Assert.DoesNotContain("Glyph.Stop,", code.Replace("TaskGlyph.Stop", "", StringComparison.Ordinal));
            Assert.DoesNotContain("glyph: Glyph.Stop", code);
        }
    }
}
