using D1V.Controls.Diff;
using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace D1V.Controls;

/// <summary>
/// One tool call: status icon, tool name in mono, its subject, duration and a chevron; expands to
/// the command, diff and output. Collapsed by default.
/// </summary>
public sealed class ToolCallRow : D1VControl
{
    public static readonly DependencyProperty CallProperty = Register<ToolCallRow, IToolCallData?>(nameof(Call));
    public static readonly DependencyProperty IsExpandedProperty = Register<ToolCallRow, bool>(nameof(IsExpanded), false);

    public IToolCallData? Call { get => (IToolCallData?)GetValue(CallProperty); set => SetValue(CallProperty, value); }
    public bool IsExpanded { get => (bool)GetValue(IsExpandedProperty); set => SetValue(IsExpandedProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var call = Call;
        if (call is null) return new Border();
        var title = UI.Row(8,
            new Border { Width = 14, Child = StatusGlyphs.ForToolStatus(call.Status, p) },
            UI.Text(call.Name, D1VTypography.Mono, p.Text, D1VTypography.SemiBold, mono: true));
        var subject = call.Subject is null ? null : UI.Text(call.Subject, D1VTypography.Mono, p.SecondaryText, mono: true);
        if (subject is not null) subject.TextTrimming = TextTrimming.CharacterEllipsis;
        var duration = DurationFormat.Shown(call.Duration) is { } d ? UI.Text(d, D1VTypography.Caption, p.TertiaryText) : null;
        // A refusal says so without expanding the row.
        var note = string.IsNullOrEmpty(call.Note) ? null : UI.Text(call.Note!, D1VTypography.Caption, call.Status == ToolCallStatus.Denied ? p.Waiting : p.Failure);
        if (note is not null)
        {
            note.TextTrimming = TextTrimming.CharacterEllipsis;
            note.MaxWidth = 320;
            ToolTipService.SetToolTip(note, call.Note);
        }
        var header = UI.Columns("auto,*,auto,auto,auto", 8, title, subject, note, duration, UI.Chevron(p, IsExpanded));
        var button = new Button
        {
            Content = header,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(10, 6, 10, 6),
            MinHeight = 34,
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
        };
        UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.Text);
        button.Click += (_, _) => IsExpanded = !IsExpanded;
        var status = call.Status switch
        {
            ToolCallStatus.Running => Strings.Get("Running"),
            ToolCallStatus.Succeeded => Strings.Get("Succeeded"),
            ToolCallStatus.Denied => Strings.Get("Denied"),
            _ => Strings.Get("Failed"),
        };
        AutomationProperties.SetName(button, string.IsNullOrEmpty(call.Note) ? $"{call.Name} {call.Subject}, {status}" : $"{call.Name} {call.Subject}, {call.Note}");
        AutomationProperties.SetItemStatus(button, Strings.Get(IsExpanded ? "Expanded" : "Collapsed"));
        var column = new StackPanel();
        column.Children.Add(button);
        if (IsExpanded)
        {
            var detail = new ToolCallDetail { Call = call, Margin = new Thickness(10, 0, 10, 8) };
            column.Children.Add(detail);
        }
        return new Border
        {
            Child = column,
            Background = p.IsHighContrast ? p.Page : Translucent(p.Fill, 0.6),
            CornerRadius = new CornerRadius(6),
            BorderBrush = p.IsHighContrast ? p.Divider : null,
            BorderThickness = new Thickness(p.IsHighContrast ? 1 : 0),
        };
    }

    internal static SolidColorBrush Translucent(SolidColorBrush brush, double alpha) =>
        new(Windows.UI.Color.FromArgb((byte)(brush.Color.A * alpha), brush.Color.R, brush.Color.G, brush.Color.B));
}

/// <summary>What a tool call did: the command, the diff and the output, each in a box with a copy button.</summary>
public sealed class ToolCallDetail : D1VControl
{
    public static readonly DependencyProperty CallProperty = Register<ToolCallDetail, IToolCallData?>(nameof(Call));

    public IToolCallData? Call { get => (IToolCallData?)GetValue(CallProperty); set => SetValue(CallProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var column = new StackPanel { Spacing = 8 };
        if (Call is not { } call) return column;
        if (!string.IsNullOrEmpty(call.Command)) column.Children.Add(OutputBox(call.Command!, p, "$ ", Strings.Get("Command")));
        if (!string.IsNullOrEmpty(call.Diff)) column.Children.Add(new DiffView { DiffText = call.Diff!, IsCompact = true });
        if (!string.IsNullOrEmpty(call.Output)) column.Children.Add(OutputBox(call.Output!, p, null, Strings.Get("Output")));
        else if (call.Status != ToolCallStatus.Running && string.IsNullOrEmpty(call.Diff) && string.IsNullOrEmpty(call.Command))
            column.Children.Add(UI.Text(Strings.Get("NoOutput"), D1VTypography.Caption, p.TertiaryText));
        return column;
    }

    /// <summary>A mono box with a copy button; long output scrolls inside a height cap.</summary>
    internal static FrameworkElement OutputBox(string text, D1VPalette p, string? prefix, string name)
    {
        var block = new TextBlock
        {
            Text = (prefix ?? "") + text.TrimEnd('\n'),
            FontFamily = D1VTypography.Code,
            FontSize = D1VTypography.Mono,
            Foreground = p.Text,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
            Padding = new Thickness(10, 8, 34, 8),
            LineHeight = Math.Round(D1VTypography.Mono * 1.5),
        };
        var scroller = new ScrollViewer { Content = block, MaxHeight = 280, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, IsTabStop = false };
        AutomationProperties.SetName(scroller, name);
        var icon = UI.Icon(Glyph.Copy, 12, p.SecondaryText);
        var copy = UI.Ghost(icon, p, minHeight: 28);
        copy.Width = 28;
        copy.Padding = new Thickness(0);
        copy.HorizontalAlignment = HorizontalAlignment.Right;
        copy.VerticalAlignment = VerticalAlignment.Top;
        copy.Margin = new Thickness(0, 4, 4, 0);
        ActionTooltip.Attach(copy, Strings.Get("Copy"));
        copy.Click += (_, _) => AsyncHandler.Run(async () =>
        {
            UI.CopyText(text);
            icon.Glyph = Glyph.Check;
            await Task.Delay(1500);
            icon.Glyph = Glyph.Copy;
        });
        var grid = new Grid();
        grid.Children.Add(scroller);
        grid.Children.Add(copy);
        return new Border
        {
            Child = grid,
            Background = p.IsHighContrast ? p.Page : ToolCallRow.Translucent(p.Fill, 0.6),
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
        };
    }
}

/// <summary>
/// Consecutive quiet steps as one line, "Read 5 files, ran 2 searches, and thought ›",
/// collapsed by default. While running: the live dots, the step in progress and its ticking time.
/// Expanded: a bordered card with one row per step, each expanding to its detail. The collapsed row counts failures.
/// </summary>
public sealed class StepGroupView : D1VControl
{
    public static readonly DependencyProperty GroupProperty = Register<StepGroupView, IStepGroupData?>(nameof(Group));
    public static readonly DependencyProperty IsExpandedProperty = Register<StepGroupView, bool>(nameof(IsExpanded), false);

    private readonly HashSet<int> _expandedSteps = new();
    /// <summary>Kept across rebuilds, so the running line's texts change at their own pace.</summary>
    private readonly LiveLine _live = new();
    private Button? _button;

    /// <summary>A task step's "Show Task" was pressed.</summary>
    public event Action<string>? TaskRequested;

    /// <summary>The element is used for another group.</summary>
    public void ResetLive() => _live.Reset();

    public IStepGroupData? Group { get => (IStepGroupData?)GetValue(GroupProperty); set => SetValue(GroupProperty, value); }
    public bool IsExpanded { get => (bool)GetValue(IsExpandedProperty); set => SetValue(IsExpandedProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var group = Group;
        var column = new StackPanel { Spacing = 6 };
        if (group is null) return column;
        var running = group.IsRunning;
        var label = running ? group.LiveLabel ?? group.Summary : group.Summary;

        var line = new TextBlock
        {
            FontFamily = D1VTypography.Text,
            FontSize = D1VTypography.Step,
            TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = TextWrapping.NoWrap,
            VerticalAlignment = VerticalAlignment.Center,
        };
        line.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = label, Foreground = p.SecondaryText });
        var suffix = group.FailureSummary is { Length: > 0 } failure ? $" ({failure})" : "";
        var duration = running ? null : DurationFormat.Shown(group.Duration);
        var row = new Grid { ColumnSpacing = 6 };
        void Add(FrameworkElement child, GridUnitType width = GridUnitType.Auto)
        {
            Grid.SetColumn(child, row.ColumnDefinitions.Count);
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, width) });
            row.Children.Add(child);
        }
        if (!running)
        {
            Add(line, GridUnitType.Star);
            if (suffix.Length > 0) Add(UI.Text(suffix.TrimStart(), D1VTypography.Step, p.SecondaryText));
            Add(UI.Chevron(p, IsExpanded));
        }
        // The line's element moves from the old button to the new one.
        if (_button is not null) _button.Content = null;
        if (running)
        {
            var thought = group.Thought;
            var headline = group.Headline;
            _live.Show(label, group.FailureSummary, group.StartedAt, IsExpanded,
                IsExpanded || thought is null || headline is null ? null : () => headline(thought()));
        }

        var button = _button = new Button
        {
            Content = running ? _live : row,
            Height = 30,
            Padding = new Thickness(4, 3, 6, 3),
            Margin = new Thickness(-4, 0, 0, 0),
            MinHeight = 30,
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.SecondaryText);
        button.Click += (_, _) => IsExpanded = !IsExpanded;
        var timing = duration is null ? "" : " · " + duration;
        AutomationProperties.SetName(button, label + suffix + timing);
        AutomationProperties.SetItemStatus(button, Strings.Get(IsExpanded ? "Expanded" : "Collapsed"));
        ToolTipService.SetToolTip(button, group.Summary + suffix + timing);
        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(button);
        if (group.ImageReadPath is { } path && Uri.TryCreate(path, UriKind.Absolute, out var uri) && uri.IsFile && !uri.IsUnc)
        {
            var image = new Image { Width = 24, Height = 24, Stretch = Stretch.Uniform };
            var frame = new Border { Child = image, CornerRadius = new CornerRadius(5), BorderBrush = p.Divider,
                BorderThickness = new Thickness(1), Opacity = 0 };
            image.ImageOpened += (_, _) => frame.Opacity = 1;
            image.ImageFailed += (_, _) => frame.Visibility = Visibility.Collapsed;
            image.Source = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage
            {
                DecodePixelWidth = 96, CreateOptions = Microsoft.UI.Xaml.Media.Imaging.BitmapCreateOptions.IgnoreImageCache,
                UriSource = uri,
            };
            AutomationProperties.SetName(frame, System.IO.Path.GetFileName(path));
            ToolTipService.SetToolTip(frame, path);
            Grid.SetColumn(frame, 1);
            header.Children.Add(frame);
        }
        column.Children.Add(header);
        if (IsExpanded)
        {
            column.Children.Add(StepCard(group.Steps, p));
            if (running && group.Thought is { } streaming) column.Children.Add(new LiveThoughtBox { Thought = streaming });
        }
        return column;
    }

    private FrameworkElement StepCard(IReadOnlyList<IStepData> steps, D1VPalette p)
    {
        var stack = new StackPanel();
        for (var i = 0; i < steps.Count; i++)
        {
            if (i > 0) stack.Children.Add(UI.Divider(p.Divider));
            stack.Children.Add(StepRow(steps[i], p));
        }
        return new Border
        {
            Child = stack,
            Background = p.Surface,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
        };
    }

    private FrameworkElement StepRow(IStepData step, D1VPalette p)
    {
        var key = System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(step);
        var expanded = _expandedSteps.Contains(key);
        FrameworkElement icon = step.IsRunning ? StatusGlyphs.Spinner(p)
            : step.HasFailed ? UI.Icon(step.IsDenied ? Glyph.Permissions : Glyph.Close, 10, step.IsDenied ? p.Waiting : p.Failure)
            : UI.Icon(StatusGlyphs.StepGlyph(step.Kind), D1VTypography.RowIcon, p.TertiaryText);
        var title = UI.Text(step.Title, D1VTypography.Caption, step.HasFailed ? p.Failure : p.Text);
        var duration = DurationFormat.Shown(step.Duration) is { } d ? UI.Text(d, D1VTypography.Caption, p.TertiaryText) : null;
        var header = UI.Columns("14,*,auto,auto", 8, new Border { Child = icon, Width = 14 }, title, duration, UI.Chevron(p, expanded));
        var button = new Button
        {
            Content = header,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(10, 7, 10, 7),
            MinHeight = 34,
            CornerRadius = new CornerRadius(0),
            BorderThickness = new Thickness(0),
        };
        UI.StyleButton(button, p.Transparent, p.Hover, p.Pressed, p.Text);
        button.Click += (_, _) =>
        {
            if (!_expandedSteps.Add(key)) _expandedSteps.Remove(key);
            Rebuild();
        };
        AutomationProperties.SetName(button, step.Title);
        AutomationProperties.SetItemStatus(button, Strings.Get(expanded ? "Expanded" : "Collapsed"));
        if (step.Call?.Subject is { } subject) ToolTipService.SetToolTip(button, subject);
        var column = new StackPanel();
        column.Children.Add(button);
        if (expanded)
        {
            FrameworkElement detail = step.Call is { } call
                ? new ToolCallDetail { Call = call }
                : UI.Text(step.Detail ?? "", D1VTypography.Caption, step.Kind == StepKind.Thought ? p.SecondaryText : p.Text, wrap: true, selectable: true);
            if (step is StepData { TaskId: { } task })
            {
                var show = UI.Ghost(UI.Text(Strings.Get("ShowTask"), D1VTypography.Caption, p.Link), p, (_, _) => TaskRequested?.Invoke(task), minHeight: 28);
                var withButton = new StackPanel { Spacing = 4 };
                withButton.Children.Add(detail);
                withButton.Children.Add(show);
                detail = withButton;
            }
            detail.Margin = new Thickness(32, 0, 10, 10);
            column.Children.Add(detail);
        }
        return column;
    }
}

/// <summary>
/// A turn's plan as a bordered card titled "Steps": a check and the time taken for done steps, a
/// live ring and ticking time for the step in progress, a dashed circle for pending ones.
/// </summary>
public sealed class PlanCard : D1VControl
{
    public static readonly DependencyProperty StepsProperty = Register<PlanCard, IReadOnlyList<PlanStep>?>(nameof(Steps));
    public static readonly DependencyProperty IsLiveProperty = Register<PlanCard, bool>(nameof(IsLive), false);

    public IReadOnlyList<PlanStep>? Steps { get => (IReadOnlyList<PlanStep>?)GetValue(StepsProperty); set => SetValue(StepsProperty, value); }
    /// <summary>The turn is still running: the step in progress pulses and ticks.</summary>
    public bool IsLive { get => (bool)GetValue(IsLiveProperty); set => SetValue(IsLiveProperty, value); }

    protected override UIElement Build()
    {
        var p = Palette;
        var steps = Steps ?? Array.Empty<PlanStep>();
        var column = new StackPanel { Padding = new Thickness(0, 0, 0, 7) };
        var title = UI.Text(Strings.Get("Steps"), D1VTypography.SectionLabel, p.SecondaryText, D1VTypography.Medium);
        title.Margin = new Thickness(14, 11, 14, 5);
        AutomationProperties.SetAccessibilityView(title, AccessibilityView.Raw);
        column.Children.Add(title);
        foreach (var step in steps)
        {
            var text = UI.Text(step.Title, D1VTypography.Step, step.State == PlanStepState.Done ? p.SecondaryText : p.Text, wrap: true);
            FrameworkElement? time = null;
            if (step.State == PlanStepState.Done && DurationFormat.Shown(step.Duration) is { } d)
                time = UI.Text(d, D1VTypography.Caption, p.TertiaryText);
            else if (step.State == PlanStepState.InProgress && step.StartedAt is { } start)
                time = IsLive ? new ElapsedLabel { Since = start, FontSizeOverride = D1VTypography.Caption }
                              : DurationFormat.Shown(step.Duration) is { } fixedTime ? UI.Text(fixedTime, D1VTypography.Caption, p.TertiaryText) : null;
            var mark = StatusGlyphs.PlanState(step.State, p, IsLive);
            mark.VerticalAlignment = VerticalAlignment.Top;
            mark.Margin = new Thickness(0, 2, 0, 0);
            var row = UI.Columns("16,*,auto", 10, mark, text, time);
            row.Padding = new Thickness(14, 5, 14, 5);
            var state = Strings.Get(step.State switch
            {
                PlanStepState.Done => "Done",
                PlanStepState.InProgress => "InProgress",
                _ => "NotStarted",
            });
            AutomationProperties.SetName(row, $"{step.Title}, {state}");
            column.Children.Add(row);
        }
        var done = steps.Count(s => s.State == PlanStepState.Done);
        var card = new Border
        {
            Child = column,
            Background = p.Surface,
            BorderBrush = p.Divider,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
        };
        AutomationProperties.SetName(card, Strings.Get("Steps"));
        AutomationProperties.SetHelpText(card, Strings.Format("StepsDone", done, steps.Count));
        return card;
    }
}
