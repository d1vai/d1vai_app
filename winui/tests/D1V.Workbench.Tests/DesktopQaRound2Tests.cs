using System.Text.RegularExpressions;
using System.Xml.Linq;
using D1V.Core.Protocol;
using D1V.Tests.Shared;
using D1V.Workbench.NewSession;

namespace D1V.Workbench.Tests;

/// <summary>Second Windows desktop QA round: the New Session environment hint.</summary>
public sealed class NewSessionEnvironmentHintTests
{
    private static readonly LocalModelProvider Pai = new() { Name = "D1V" };
    private static readonly LocalModelProvider PaiWithAccountDefault = new() { Name = "D1V", AccountDefault = true };
    private static readonly LocalModelProvider Custom = new() { Id = "fake-coder", Name = "fake-coder", Kind = LocalProviderKind.Profile, BaseUrl = "http://127.0.0.1:9999/v1" };

    [Fact]
    public void Shows_for_a_D1V_model_without_an_environment()
    {
        Assert.True(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.WithoutEnvironment, hasOwnEnvironment: false, Pai));
    }

    [Fact]
    public void Not_for_another_provider()
    {
        // A provider profile or a custom OpenAI-compatible endpoint needs no D1V environment.
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.WithoutEnvironment, hasOwnEnvironment: false, Custom));
    }

    [Fact]
    public void Not_when_nothing_is_missing_or_nothing_is_chosen()
    {
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.WithoutEnvironment, hasOwnEnvironment: false, PaiWithAccountDefault));
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.WithoutEnvironment, hasOwnEnvironment: false, provider: null));
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.WithoutEnvironment, hasOwnEnvironment: true, Pai));
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.CreateNew, hasOwnEnvironment: false, Pai));
        Assert.False(NewSessionModel.NeedsEnvironmentHint(EnvironmentChoice.Folder, hasOwnEnvironment: true, Pai));
        Assert.False(NewSessionModel.NeedsEnvironmentHint(null, hasOwnEnvironment: false, Pai));
    }
}

/// <summary>
/// Source checks for the parts of the second QA round that live in WinUI views and the installer
/// (their decisions are unit-tested in D1V.Platform.Tests on Windows).
/// </summary>
public sealed class DesktopQaRound2SourceTests
{
    private static string Read(params string[] parts) => File.ReadAllText(Path.Combine([SourceTree.Require(), .. parts]));

    [SourceFact]
    public void The_content_column_does_not_hold_the_window_open()
    {
        var xaml = XDocument.Parse(Read("src", "D1V.App", "Shell", "ShellWindow.xaml"));
        XNamespace ns = "http://schemas.microsoft.com/winfx/2006/xaml/presentation";
        var root = xaml.Root!.Element(ns + "Grid")!;
        var columns = root.Element(ns + "Grid.ColumnDefinitions")!.Elements(ns + "ColumnDefinition").ToList();
        Assert.Equal(3, columns.Count);
        foreach (var column in columns)
            Assert.True(column.Attribute("MinWidth") is null || column.Attribute("MinWidth")!.Value == "0", column.ToString());
    }

    [SourceFact]
    public void The_adaptive_layout_reads_the_client_width_not_the_root_grid()
    {
        var code = Read("src", "D1V.App", "Shell", "ShellWindow.xaml.cs");
        var start = code.IndexOf("private void UpdateAdaptiveLayout()", StringComparison.Ordinal);
        Assert.True(start > 0);
        var body = code.Substring(start, code.IndexOf("private ShellColumns DecideColumns()", start, StringComparison.Ordinal) - start);
        Assert.DoesNotContain("Root.ActualWidth", body);
        Assert.Contains("ClientWidth()", body);
        Assert.Contains("WindowLayout.DecideColumns", code);
        // Restore, activation and DPI changes recompute the title bar.
        Assert.Contains("args.DidVisibilityChange", code);
        Assert.Contains("if (foreground) RequestTitleBarUpdate();", code);
        Assert.Contains("xamlRoot.Changed +=", code);
        Assert.Contains("_titleBarGate.Request(", code);
    }

    [SourceFact]
    public void A_background_start_is_not_routed()
    {
        var code = Read("src", "D1V.App", "App.xaml.cs");
        Assert.Contains("StartupPlan.For(_initialRequest", code);
        Assert.DoesNotContain("main.Minimize()", code);
        Assert.Contains("if (plan.RouteRequest) Route(_initialRequest);", code);
    }

    [SourceFact]
    public void Controls_without_a_text_of_their_own_are_named()
    {
        var tasks = Read("src", "D1V.Workbench", "Tasks", "TaskViews.cs");
        Assert.Contains("AutomationProperties.SetName(_portsFilter,", tasks);
        var settings = Read("src", "D1V.App", "Settings", "SettingsWindow.cs");
        Assert.Contains("SetName(hotkey, Loc.Get(\"Hotkey_InputName\"))", settings);
        Assert.Contains("SetName(hotkeyToggle, Loc.Get(\"Hotkey_EnabledName\"))", settings);
    }

    [SourceFact]
    public void New_app_strings_exist_in_both_languages()
    {
        string[] keys = ["Hotkey_InputName", "Hotkey_EnabledName", "Notifications_IsolatedTitle", "Notifications_Isolated", "PanelToggle_ToolTip", "PanelToggle_NoRoom"];
        foreach (var language in new[] { "en-US", "zh-Hans" })
        {
            var names = XDocument.Parse(Read("src", "D1V.App", "Strings", language, "Resources.resw")).Root!
                .Elements("data").Where(d => !string.IsNullOrWhiteSpace(d.Element("value")?.Value)).Select(d => (string)d.Attribute("name")!).ToHashSet();
            foreach (var key in keys) Assert.True(names.Contains(key), $"{language}: {key}");
        }
    }

    [SourceFact]
    public void The_installer_speaks_Simplified_Chinese_with_every_custom_message()
    {
        var iss = Read("installer", "D1V.iss");
        Assert.Contains("Name: \"chinesesimplified\"; MessagesFile: \"Languages\\ChineseSimplified.isl\"", iss);
        Assert.True(File.Exists(Path.Combine(SourceTree.Require(), "installer", "Languages", "ChineseSimplified.isl")));
        Assert.True(File.Exists(Path.Combine(SourceTree.Require(), "installer", "Languages", "InnoSetup-License.txt")));
        var english = Regex.Matches(iss, @"^english\.(\w+)=", RegexOptions.Multiline).Select(m => m.Groups[1].Value).ToList();
        var chinese = Regex.Matches(iss, @"^chinesesimplified\.(\w+)=", RegexOptions.Multiline).Select(m => m.Groups[1].Value).ToHashSet();
        Assert.NotEmpty(english);
        foreach (var name in english) Assert.Contains(name, chinese);
    }

    [SourceFact]
    public void The_uninstaller_removes_the_toast_registration()
    {
        var iss = Read("installer", "D1V.iss");
        Assert.Contains("'--integrations remove'", iss);
        Assert.Contains("RemoveToastRegistration('{#AppUserModelId}', False);", iss);
        Assert.Contains("RemoveToastRegistration(PathDerivedAppUserModelId, True);", iss);
        // User data is never deleted by the uninstaller.
        Assert.DoesNotContain("[UninstallDelete]", iss);
        var headless = Read("src", "D1V.App", "Services", "HeadlessCommands.cs");
        var explicitId = headless.IndexOf("SetExplicitAppUserModelId", StringComparison.Ordinal);
        var unregister = headless.IndexOf("UnregisterAll()", StringComparison.Ordinal);
        Assert.True(explicitId > 0 && explicitId < unregister, "D1V's AppUserModelID must be set before UnregisterAll");
        Assert.Contains("RemoveNotificationRegistrations(registry, exe,", headless);
    }
}
