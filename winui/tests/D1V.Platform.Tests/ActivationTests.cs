using D1V.Platform.Activation;
using D1V.Platform.Shell;
using D1V.Platform.Tray;

namespace D1V.Platform.Tests;

public class ActivationTests
{
    private static ActivationRequest Cmd(params string[] args) => ActivationParser.ParseCommandLine(args).Request;

    [Fact]
    public void EmptyCommandLineIsLaunch() => Assert.IsType<ActivationRequest.Launch>(Cmd());

    [Fact]
    public void SessionArgument() => Assert.Equal(new ActivationRequest.OpenSession("abc-123"), Cmd("--session", "abc-123"));

    [Fact]
    public void SessionInNewWindow() => Assert.Equal(new ActivationRequest.OpenSession("s1", true), Cmd("--session", "s1", "--new-window"));

    [Fact]
    public void BadSessionIdIsInvalid() => Assert.IsType<ActivationRequest.Invalid>(Cmd("--session", "../etc"));

    [Fact]
    public void OpenFolderFromExplorerVerb() =>
        Assert.Equal(new ActivationRequest.NewSession(@"C:\Users\ada\repo"), Cmd("--open-folder", @"C:\Users\ada\repo\"));

    [Fact]
    public void NewSessionWithoutFolder() => Assert.Equal(new ActivationRequest.NewSession(), Cmd("--new-session"));

    [Fact]
    public void BackgroundForStartupTask() => Assert.IsType<ActivationRequest.Background>(Cmd("--background"));

    [Fact]
    public void SettingsWithAndWithoutPage()
    {
        Assert.Equal(new ActivationRequest.OpenSettings("notifications"), Cmd("--settings", "notifications"));
        Assert.Equal(new ActivationRequest.OpenSettings(null), Cmd("--settings", "--demo"));
    }

    [Fact]
    public void LaunchOptions()
    {
        var (request, options) = ActivationParser.ParseCommandLine(["--demo", "--screenshot", @"C:\shots\a.png", "--theme", "dark", "--lang", "zh-Hans"], testMode: true);
        Assert.IsType<ActivationRequest.Launch>(request);
        Assert.True(options.Demo);
        Assert.Equal(@"C:\shots\a.png", options.ScreenshotPath);
        Assert.Equal("dark", options.Theme);
        Assert.Equal("zh-Hans", options.Language);
    }

    [Fact]
    public void UriOnCommandLine() => Assert.Equal(new ActivationRequest.OpenSession("x1"), Cmd("d1v://session/x1"));

    [Theory]
    [InlineData("d1v://session/abc", "abc", false)]
    [InlineData("d1v://open?session=abc&window=new", "abc", true)]
    [InlineData("D1V://SESSION/abc", "abc", false)]
    public void SessionUris(string uri, string id, bool newWindow) =>
        Assert.Equal(new ActivationRequest.OpenSession(id, newWindow), ActivationParser.ParseUri(new Uri(uri)));

    [Fact]
    public void NewSessionUriTakesTheFolderButNeverAPrompt()
    {
        var request = ActivationParser.ParseUri(new Uri("d1v://new?folder=C%3A%5Csrc%5Capp&prompt=fix+the+build"));
        Assert.Equal(new ActivationRequest.NewSession(@"C:\src\app"), request);
    }

    [Theory]
    [InlineData(@"\\server\share\repo")]
    [InlineData("relative\\path")]
    [InlineData(@"C:\a\b:stream")]
    [InlineData(@"C:\a\<b>")]
    [InlineData("C:")]
    public void UnsafeFoldersAreRejected(string folder) => Assert.Null(ActivationParser.NormalizeFolder(folder));

    [Theory]
    [InlineData(@"c:\src\app\", @"C:\src\app")]
    [InlineData("D:/work/./x/../y", @"D:\work\y")]
    [InlineData(@"C:\", @"C:\")]
    [InlineData("\"C:\\quoted dir\"", @"C:\quoted dir")]
    public void FoldersAreNormalised(string input, string expected) => Assert.Equal(expected, ActivationParser.NormalizeFolder(input));

    [Fact]
    public void UnknownHostIsInvalid() => Assert.IsType<ActivationRequest.Invalid>(ActivationParser.ParseUri(new Uri("d1v://format-c")));

    [Fact]
    public void OtherSchemeIsInvalid() => Assert.IsType<ActivationRequest.Invalid>(ActivationParser.ParseUri(new Uri("https://d1v.ai/")));

    [Fact]
    public void SettingsAndTasksUris()
    {
        Assert.Equal(new ActivationRequest.OpenSettings("integrations"), ActivationParser.ParseUri(new Uri("d1v://settings/integrations")));
        Assert.IsType<ActivationRequest.BackgroundTasks>(ActivationParser.ParseUri(new Uri("d1v://tasks")));
    }

    [Fact]
    public void UriBuildersRoundTrip()
    {
        Assert.Equal(new ActivationRequest.OpenSession("s-1", true), ActivationParser.ParseUri(new Uri(ActivationParser.SessionUri("s-1", true))));
        Assert.Equal(new ActivationRequest.NewSession(@"C:\x y"), ActivationParser.ParseUri(new Uri(ActivationParser.NewSessionUri(@"C:\x y"))));
    }

    [Fact]
    public void NotificationActionsRoundTrip()
    {
        var action = new NotificationAction(NotificationVerb.Approve, "s1", "req;7=x");
        Assert.Equal(action, NotificationAction.Parse(action.ToArguments()));
        Assert.True(action.IsBackground);
        Assert.False(new NotificationAction(NotificationVerb.Open, "s1").IsBackground);
    }

    [Fact]
    public void NotificationActionsFromDictionary()
    {
        var parsed = NotificationAction.Parse(new Dictionary<string, string> { ["action"] = "reject", ["session"] = "s2", ["request"] = "r9" });
        Assert.Equal(new NotificationAction(NotificationVerb.Reject, "s2", "r9"), parsed);
    }

    [Theory]
    [InlineData("action=approve;session=s1")] // approve needs a request
    [InlineData("action=delete;session=s1")]
    [InlineData("session=s1")]
    [InlineData("action=open;session=../x")]
    public void BadNotificationArgumentsAreRefused(string arguments) => Assert.Null(NotificationAction.Parse(arguments));
}

public class JumpListTests
{
    [Fact]
    public void RecentSessionsAreNewestFirstAndCapped()
    {
        var now = DateTimeOffset.Now;
        var sessions = Enumerable.Range(0, 12).Select(i => new RecentSession($"s{i}", $"Task {i}", i == 11 ? "🚀" : null, $@"C:\src\p{i}", now.AddMinutes(i))).ToList();
        sessions.Add(new RecentSession("bad id", "ignored", null, @"C:\x", now.AddDays(1)));
        var content = JumpListModel.Build(sessions, "Recent", "New Session", "Background Tasks");
        Assert.Equal(JumpListModel.MaxRecent, content.Recent.Count);
        Assert.Equal("🚀 Task 11", content.Recent[0].Title);
        Assert.Equal("--session \"s11\"", content.Recent[0].Arguments);
        Assert.Equal(@"C:\src\p11", content.Recent[0].Description);
        Assert.Equal(["--new-session", "--background-tasks"], content.Tasks.Select(t => t.Arguments));
    }

    [Fact]
    public void UntitledSessionUsesFolderName()
    {
        var title = JumpListModel.Title(new RecentSession("s", "  ", null, @"C:\src\my-app\", DateTimeOffset.Now));
        Assert.Equal("my-app", title);
    }

    [Fact]
    public void LongTitlesAreTrimmedAndLineBreaksFlattened()
    {
        var title = JumpListModel.Title(new RecentSession("s", "line1\nline2" + new string('x', 300), null, @"C:\a", DateTimeOffset.Now));
        Assert.DoesNotContain('\n', title);
        Assert.Equal(120, title.Length);
    }

    [Fact]
    public void JumpListArgumentsParseBack()
    {
        var content = JumpListModel.Build([new RecentSession("abc", "t", null, @"C:\a", DateTimeOffset.Now)], "R", "N", "B");
        foreach (var entry in content.Recent.Concat(content.Tasks))
        {
            // As Windows splits it: the quotes around the id are not part of the argument.
            var request = ActivationParser.ParseCommandLine(entry.Arguments.Split(' ').Select(a => a.Trim('"')).ToArray()).Request;
            Assert.IsNotType<ActivationRequest.Invalid>(request);
            Assert.IsNotType<ActivationRequest.Launch>(request);
        }
    }
}

public class HotkeyTests
{
    [Theory]
    [InlineData("Ctrl+Alt+D", true, true, false, false, 0x44u)]
    [InlineData("win+shift+space", false, false, true, true, 0x20u)]
    [InlineData("Alt+F12", false, true, false, false, 0x7Bu)]
    [InlineData("Control + Alt + .", true, true, false, false, 0xBEu)]
    public void Parses(string text, bool ctrl, bool alt, bool shift, bool win, uint vk)
    {
        var gesture = HotkeyGesture.Parse(text)!;
        Assert.Equal((ctrl, alt, shift, win, vk), (gesture.Control, gesture.Alt, gesture.Shift, gesture.Win, gesture.VirtualKey));
    }

    [Theory]
    [InlineData("")]
    [InlineData("D")]
    [InlineData("Shift+D")]
    [InlineData("Ctrl+D+E")]
    [InlineData("Ctrl+Banana")]
    public void Refuses(string text) => Assert.Null(HotkeyGesture.Parse(text));

    [Fact]
    public void FormatsCanonically() => Assert.Equal("Ctrl+Alt+D", HotkeyGesture.Parse("alt+ctrl+d")!.ToString());
}
