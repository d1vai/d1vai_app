global using D1V.Controls.Theme;
using D1V.Controls.Diff;
using D1V.Controls.Markdown;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls.Gallery;

/// <summary>A gallery page: id (file name of its screenshot), title and a factory.</summary>
internal sealed record GalleryPage(string Id, string Title, string Glyph, Func<GalleryPageContext, FrameworkElement> Build, bool Scrolls = true);

/// <summary>What a page may hand back for screenshots: popups to render separately, and a hook after layout.</summary>
internal sealed class GalleryPageContext
{
    public List<(string Suffix, Func<UIElement?> Element)> Extras { get; } = new();
    public Func<Task>? AfterLayout { get; set; }
}

internal static class Pages
{
    public static readonly IReadOnlyList<GalleryPage> All =
    [
        new("markdown", "Markdown", Glyph.Page, MarkdownPage),
        new("streaming", "Streaming", Glyph.Play, StreamingPage),
        new("diff", "Diff", Glyph.Code, DiffPage),
        new("messages", "Messages", Glyph.Message, MessagesPage),
        new("steps", "Tools and steps", Glyph.Wrench, StepsPage),
        new("cards", "Approval, wrap-up, markers", Glyph.Permissions, CardsPage),
        new("panel", "Side panel", Glyph.Apps, PanelPage),
    ];

    /// <summary>The reading width of the transcript (ConversationTranscriptView.ContentWidth in D1V.Workbench).</summary>
    public const double ContentWidth = 760;

    private static D1VPalette P(FrameworkElement e) => D1VPalette.For(e);

    private static TextBlock Heading(string text) => new()
    {
        Text = text,
        FontSize = 12,
        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        Opacity = 0.65,
        Margin = new Thickness(0, 18, 0, 6),
    };

    private static StackPanel Column(params UIElement[] children)
    {
        var column = new StackPanel { Spacing = 10, MaxWidth = ContentWidth, HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var child in children) column.Children.Add(child);
        return column;
    }

    private static FrameworkElement MarkdownPage(GalleryPageContext context) =>
        Column(Heading("MarkdownView: every block kind, selectable across blocks"), new MarkdownView { Text = Demo.MarkdownShowcase },
               Heading("CodeBlockView on its own (unclosed fence while streaming)"),
               new CodeBlockView { Code = "fn main() {\n    println!(\"bloom deploy\");", CodeLanguage = "rust", IsClosed = false });

    private static FrameworkElement StreamingPage(GalleryPageContext context)
    {
        var view = new StreamingMarkdownView();
        var deltas = Demo.StreamedDeltas(400);
        var status = new TextBlock { FontSize = 12, Opacity = 0.7 };
        var play = new Button { Content = "Stream 400 deltas" };
        play.Click += async (_, _) =>
        {
            view.Text = "";
            play.IsEnabled = false;
            var watch = System.Diagnostics.Stopwatch.StartNew();
            foreach (var delta in deltas)
            {
                view.Append(delta);
                await Task.Delay(8);
            }
            play.IsEnabled = true;
            status.Text = $"{deltas.Count} deltas in {watch.ElapsedMilliseconds} ms (paced 8 ms); {view.ElementsCreated} block elements created";
        };
        // Screenshots show a stream stopped halfway: settled blocks plus an open tail.
        foreach (var delta in deltas.Take(deltas.Count / 8)) view.Append(delta);
        view.Flush();
        return Column(Heading("StreamingMarkdownView: settled blocks never rebuild, only the tail"), new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { play, status } }, view);
    }

    private static FrameworkElement DiffPage(GalleryPageContext context)
    {
        var large = Demo.LargeDiff(400);
        return Column(
            Heading("DiffView: line numbers, +/− colours, changed words, copy"),
            new DiffView { DiffText = Demo.PayButtonsDiff, Title = "src/lib/components/PayButtons.svelte" },
            Heading("Compact (approval card)"),
            new DiffView { DiffText = Demo.DocsDiff, IsCompact = true },
            Heading("Large: 400 hunks, virtualized rows, horizontal scroll"),
            new DiffView { DiffText = large, Title = "src/generated/catalog.ts", MaxViewHeight = 360 });
    }

    private static FrameworkElement MessagesPage(GalleryPageContext context)
    {
        var tooltipTarget = new UserMessageBubble { Text = "Rewind to here and try the Payment Request Button instead.", Timestamp = Demo.Now - TimeSpan.FromHours(3) };
        var editing = new UserMessageBubble { Text = "Add Apple Pay to the checkout page and make sure the tests still pass.", Timestamp = Demo.Now - TimeSpan.FromMinutes(40) };
        editing.Loaded += (_, _) => { if (!editing.IsEditing) editing.BeginEdit(); };
        var answer = new MarkdownView { Text = Demo.BloomAnswer };
        context.AfterLayout = async () =>
        {
            // Show one tooltip so the screenshot includes it (rendered separately: popups are not part of the page).
            var rewind = UI.Descendants<Button>(tooltipTarget).Skip(1).FirstOrDefault();
            if (rewind is not null) ActionTooltip.ShowNow(rewind);
            await Task.Delay(250);
        };
        context.Extras.Add(("tooltip", () => ActionTooltip.OpenBubble));
        return Column(
            Heading("UserMessageBubble with attachments and a caption"),
            new UserMessageBubble { Text = "Here's the checkout on a phone. The Pay button is cut off.", Attachments = Demo.Attachments, Caption = Strings.Get("FromPhoneOrWeb"), Timestamp = Demo.Now - TimeSpan.FromMinutes(5) },
            Heading("Action bar (hover reveals it; pinned here) and its tooltip"),
            PinBars(tooltipTarget),
            Heading("While the agent works: fork, rewind and edit are disabled"),
            PinBars(new UserMessageBubble { Text = "The release build takes six minutes. Make it faster.", IsAgentWorking = true, Timestamp = Demo.Now - TimeSpan.FromSeconds(95) }),
            Heading("Inline editor"),
            editing,
            Heading("Assistant answer (Markdown)"),
            answer,
            Heading("Pending messages: queued and sending"),
            new PendingMessageBubble { Text = "Also check the links in the API reference.", Delivery = PendingDelivery.Queue },
            new PendingMessageBubble { Text = "Use the Payment Request Button, not a custom one.", Delivery = PendingDelivery.Steer, Attachments = Demo.Attachments.Take(1).ToList() });
    }

    private static FrameworkElement PinBars(FrameworkElement owner)
    {
        owner.Loaded += (_, _) => { foreach (var bar in UI.Descendants<TurnActionBar>(owner)) bar.IsPinned = true; };
        return owner;
    }

    private static FrameworkElement StepsPage(GalleryPageContext context) => Column(
        Heading("ToolCallRow: collapsed, running, failed, denied"),
        new ToolCallRow { Call = new ToolCallData("read_file", "src/routes/checkout/+page.svelte", ToolCallStatus.Succeeded, TimeSpan.FromSeconds(0.4), Output: "142 lines") },
        new ToolCallRow { Call = new ToolCallData("shell", "cargo build --release --timings", ToolCallStatus.Running, Command: "cargo build --release --timings") },
        new ToolCallRow { Call = new ToolCallData("shell", "cargo metadata --no-deps", ToolCallStatus.Failed, TimeSpan.FromSeconds(1), Command: "cargo metadata --no-deps --format-version 1", Output: Demo.MetadataError) },
        new ToolCallRow { Call = new ToolCallData("edit_file", "src/lib/components/PayButtons.svelte", ToolCallStatus.Denied) },
        Heading("Expanded: command, diff and output"),
        new ToolCallRow { IsExpanded = true, Call = new ToolCallData("edit_file", "docs/guide/install.md", ToolCallStatus.Succeeded, TimeSpan.FromSeconds(1), Diff: Demo.DocsDiff) },
        new ToolCallRow { IsExpanded = true, Call = new ToolCallData("shell", "pnpm build", ToolCallStatus.Succeeded, TimeSpan.FromSeconds(41), "pnpm build", "vite v5.4.2 building SSR bundle for production...\n\u2713 412 modules transformed.\n\u2713 built in 41.02s") },
        Heading("StepGroupView: collapsed (failed step stays visible), running, expanded"),
        new StepGroupView { Group = Demo.ReadsAndSearches() },
        new StepGroupView { Group = Demo.RunningGroup() },
        new StepGroupView { Group = Demo.ReadsAndSearches(), IsExpanded = true },
        Heading("PlanCard: live and finished"),
        new PlanCard { Steps = Demo.Plan(true), IsLive = true },
        new PlanCard { Steps = Demo.Plan(false).Select(s => s with { State = PlanStepState.Done, Duration = s.Duration ?? TimeSpan.FromMinutes(4) }).ToList() });

    private static FrameworkElement CardsPage(GalleryPageContext context)
    {
        var withNote = new ApprovalCard { Approval = Demo.Approval() };
        context.AfterLayout = async () =>
        {
            // Open the note field of the second card, as a click on "Reject with Note…" would.
            var button = UI.Descendants<Button>(withNote).FirstOrDefault(b => b.Content is StackPanel s && UI.Descendants<TextBlock>(s).Any(t => t.Text == Strings.Get("RejectWithNoteEllipsis")));
            if (button is not null)
            {
                var peer = new Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer(button);
                peer.Invoke();
            }
            await Task.Delay(300);
        };
        var live = new LiveStatusLine { Label = "Running cargo build --release --timings", Since = Demo.Now - TimeSpan.FromSeconds(95) };
        return Column(
            Heading("ApprovalCard: pending"),
            new ApprovalCard { Approval = Demo.Approval() },
            Heading("Reject with a note"),
            withNote,
            Heading("Decided"),
            new ApprovalCard { Approval = Demo.Approval(ApprovalDecision.AllowAlways) with { Diff = null } },
            Heading("WrapUpBox"),
            new WrapUpBox { WrapUp = Demo.WrapUp },
            Heading("Markers"),
            new TranscriptMarker { Kind = MarkerKind.Compaction, Detail = "Set up Astro Starlight under docs/, with the guide and API sections." },
            new TranscriptMarker { Kind = MarkerKind.ForkOrigin, Text = "Forked from Apple Pay in checkout", Detail = "worktree payments-map" },
            new TranscriptMarker { Kind = MarkerKind.Error, Text = "The agent stopped: the model returned an error.", Detail = "529 overloaded_error: Overloaded" },
            new TranscriptMarker { Kind = MarkerKind.Idle },
            Heading("LiveStatusLine (animated dots; static when animations are off)"),
            live);
    }

    private static FrameworkElement PanelPage(GalleryPageContext context)
    {
        var tabs = new
        {
            Tabs = (IReadOnlyList<InspectorTab>)new List<InspectorTab>
            {
                new("changes", Strings.Get("Changes"), Glyph.Branch, IsClosable: false),
                new("files", Strings.Get("Files"), Glyph.Folder),
                new("preview", "PayButtons.svelte", Glyph.Code),
                new("tasks", Strings.Get("Tasks"), Glyph.Terminal),
                new("web", "localhost:3000", Glyph.Globe),
            },
            AddableTabs = (IReadOnlyList<InspectorTab>)new List<InspectorTab> { new("terminal", Strings.Get("Terminal"), Glyph.Terminal), new("browser", Strings.Get("Preview"), Glyph.Globe) },
        };

        Border Pane(string title, FrameworkElement content, bool scroll = true) => new()
        {
            BorderBrush = new SolidColorBrush(Microsoft.UI.Colors.Gray) { Opacity = 0.3 },
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Child = new Grid
            {
                RowDefinitions = { new RowDefinition { Height = GridLength.Auto }, new RowDefinition() },
                Children = { Heading(title), (scroll ? new ScrollViewer { Content = content } : content).At(1) },
            },
            Padding = new Thickness(8, 0, 8, 8),
        };
        InspectorTabStrip Strip(double width)
        {
            var strip = new InspectorTabStrip { Tabs = tabs.Tabs, SelectedId = "preview", AddableTabs = tabs.AddableTabs, Width = width, HorizontalAlignment = double.IsNaN(width) ? HorizontalAlignment.Stretch : HorizontalAlignment.Left };
            strip.TabSelected += (_, e) => strip.SelectedId = e.Text;
            strip.TabClosed += (_, e) => strip.Tabs = strip.Tabs!.Where(t => t.Id != e.Text).ToList();
            return strip;
        }
        var grid = new Grid { ColumnSpacing = 12, RowSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(440) });
        var strips = new StackPanel { Spacing = 8, Children = { Heading("InspectorTabStrip: closable tabs, + flyout; narrow strips list the rest under the count"), Strip(double.NaN), Strip(330) } };
        Grid.SetColumnSpan(strips, 2);
        grid.Children.Add(strips);
        grid.Children.Add(Pane("FilePreview", new FilePreview { Path = "src/lib/components/PayButtons.svelte", ContentText = Demo.PreviewSource }, scroll: false).At(1, 0));
        return grid;
    }

}
