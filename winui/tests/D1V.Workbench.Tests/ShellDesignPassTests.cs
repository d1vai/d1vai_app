using D1V.Core.Workbench;
using D1V.Tests.Shared;
using D1V.Workbench.Inspector;

namespace D1V.Workbench.Tests;

/// <summary>Each session's side panel is closed until that session opens it, and remembers it.</summary>
public sealed class InspectorPanelModeTests
{
    private readonly InMemorySettingsStore _settings = new();

    [Fact]
    public void A_session_starts_with_its_panel_closed()
    {
        var modes = new InspectorModeStore(_settings);
        Assert.Equal(InspectorMode.Hidden, modes.ModeFor("ses_a"));
    }

    [Fact]
    public void Each_session_keeps_its_own_mode_across_launches()
    {
        var modes = new InspectorModeStore(_settings);
        Assert.True(modes.SetMode(InspectorMode.Split, "ses_a"));
        Assert.True(modes.SetMode(InspectorMode.Expanded, "ses_b"));
        Assert.False(modes.SetMode(InspectorMode.Split, "ses_a"));
        var relaunched = new InspectorModeStore(_settings);
        Assert.Equal(InspectorMode.Split, relaunched.ModeFor("ses_a"));
        Assert.Equal(InspectorMode.Expanded, relaunched.ModeFor("ses_b"));
        Assert.Equal(InspectorMode.Hidden, relaunched.ModeFor("ses_c"));
        relaunched.SetMode(InspectorMode.Hidden, "ses_a");
        relaunched.SetMode(InspectorMode.Hidden, "ses_b");
        Assert.Null(_settings.Get(InspectorModeStore.Key));
    }

    [Fact]
    public void The_oldest_open_panel_is_forgotten_past_the_limit()
    {
        var modes = new InspectorModeStore(_settings);
        for (var i = 0; i <= InspectorModeStore.Limit; i++) modes.SetMode(InspectorMode.Split, "ses_" + i);
        Assert.Equal(InspectorMode.Hidden, modes.ModeFor("ses_0"));
        Assert.Equal(InspectorMode.Split, modes.ModeFor("ses_1"));
    }

    [Theory]
    // Window without its sidebar, expected panel width (nobody dragged it).
    [InlineData(1080, 486)]
    [InlineData(1000, 450)]
    [InlineData(820, 369)]
    [InlineData(1800, 560)]
    public void The_automatic_panel_width_follows_the_window(double available, double width)
    {
        var (panel, fits) = InspectorSizing.Beside(available, InspectorSizing.AutomaticWidth);
        Assert.True(fits);
        Assert.Equal(width, panel);
        Assert.True(available - panel >= InspectorSizing.MinReadingWidth);
    }

    [Fact]
    public void A_dragged_width_never_squeezes_the_conversation_below_its_reading_width()
    {
        Assert.Equal((560, true), InspectorSizing.Beside(1000, 720));
        Assert.Equal((320, true), InspectorSizing.Beside(760, 720));
        Assert.Equal((0, false), InspectorSizing.Beside(759, 720));
    }

    [Fact]
    public void Over_a_narrow_window_the_panel_leaves_a_strip_of_the_conversation()
    {
        Assert.Equal(360, InspectorSizing.Over(640, InspectorSizing.AutomaticWidth));
        Assert.Equal(320, InspectorSizing.Over(360, InspectorSizing.AutomaticWidth));
        Assert.Equal(0, InspectorSizing.Over(0, 500));
    }
}

/// <summary>Source checks for the parts that live in WinUI views.</summary>
public sealed class ShellDesignPassSourceTests
{
    private static string Read(params string[] parts) => File.ReadAllText(Path.Combine([SourceTree.Require(), .. parts]));

    [SourceFact]
    public void The_title_bar_has_no_caption_look_alikes()
    {
        var xaml = Read("src", "D1V.App", "Shell", "ShellWindow.xaml");
        Assert.DoesNotContain("InterruptButton", xaml);
        Assert.DoesNotContain("PanelHeader", xaml);
        var header = Read("src", "D1V.Workbench", "Inspector", "InspectorPreviews.cs");
        Assert.DoesNotContain("\\uE921", header);
    }

    [SourceFact]
    public void New_shell_strings_exist_in_both_languages()
    {
        string[] app = ["PanelToggle_Show", "PanelToggle_Hide", "FolderButton_ToolTip", "EmojiButton_ToolTip", "Cloud_OpensInBrowser",
            "Cloud_Offline", "OpenFolder_Name", "Sessions_Shortcuts", "Menu_Help", "Menu_PlanUsage", "Menu_Reload"];
        foreach (var language in new[] { "en-US", "zh-Hans" })
        {
            var names = Read("src", "D1V.App", "Strings", language, "Resources.resw");
            foreach (var key in app) Assert.Contains($"name=\"{key}\"", names);
            var views = Read("src", "D1V.Workbench", "Strings", language, "Views.resw");
            foreach (var key in new[] { "Agent_ShowLog", "Common_OK" }) Assert.Contains($"name=\"{key}\"", views);
        }
    }

    [SourceFact]
    public void The_disconnected_agent_is_shown_above_the_content()
    {
        Assert.Contains("new AgentStatusView(", Read("src", "D1V.App", "Shell", "ShellWindow.xaml.cs"));
    }

    [SourceFact]
    public void Branch_and_background_task_count_do_not_share_a_glyph()
    {
        Assert.DoesNotContain("Glyph.Branch", Read("src", "D1V.Workbench", "Sidebar", "SessionListView.cs"));
        Assert.DoesNotContain("uE8AB", Read("src", "D1V.App", "Shell", "ShellWindow.xaml.cs"));
        Assert.Contains("x:Name=\"BranchGlyph\"", Read("src", "D1V.App", "Shell", "ShellWindow.xaml"));
        foreach (var language in new[] { "en-US", "zh-Hans" })
        {
            var views = Read("src", "D1V.Workbench", "Strings", language, "Views.resw");
            Assert.Matches("Sidebar_BackgroundTasksRunning[^\n]*\\{0\\}", views);
        }
    }

    [SourceFact]
    public void The_splitter_takes_no_focus_it_was_not_given()
    {
        var source = Read("src", "D1V.App", "Shell", "SplitterHandle.cs");
        Assert.Contains("UseSystemFocusVisuals = false", source);
        Assert.Contains("FocusState.Programmatic) e.TryCancel()", source);
    }

    [SourceFact]
    public void Narrow_title_bars_keep_the_state_dot()
    {
        var source = Read("src", "D1V.App", "Shell", "ShellWindow.xaml.cs");
        Assert.Contains("ShowStateWords(false)", source);
    }
}
