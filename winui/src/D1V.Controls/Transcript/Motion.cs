using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace D1V.Controls;

/// <summary>
/// The small animated mark in front of the step in progress: three dots that brighten in turn
/// (the Mac app's variable-colour ellipsis). The animation runs on the composition thread, so it
/// keeps going while the UI thread lays out streaming text, and it stops (dots stay lit) when the
/// user turned animations off.
/// </summary>
public sealed class LiveActivityIndicator : UserControl
{
    private readonly Ellipse[] _dots = new Ellipse[3];

    public LiveActivityIndicator()
    {
        IsTabStop = false;
        AutomationProperties.SetAccessibilityView(this, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2.5, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < 3; i++)
        {
            _dots[i] = new Ellipse { Width = 4, Height = 4 };
            row.Children.Add(_dots[i]);
        }
        Content = new Border { Child = row, Width = 18, Height = 14, VerticalAlignment = VerticalAlignment.Center };
        Loaded += (_, _) => Start();
        Unloaded += (_, _) => Stop();
        ActualThemeChanged += (_, _) => Paint();
        Paint();
    }

    private void Paint()
    {
        var brush = D1VPalette.For(ActualTheme).Waiting;
        foreach (var dot in _dots) dot.Fill = brush;
    }

    private void Start()
    {
        if (!SystemTheme.AnimationsEnabled) return;
        for (var i = 0; i < _dots.Length; i++)
        {
            var visual = ElementCompositionPreview.GetElementVisual(_dots[i]);
            var compositor = visual.Compositor;
            var animation = compositor.CreateScalarKeyFrameAnimation();
            animation.InsertKeyFrame(0f, 0.3f);
            animation.InsertKeyFrame(0.25f, 1f);
            animation.InsertKeyFrame(0.6f, 0.3f);
            animation.InsertKeyFrame(1f, 0.3f);
            animation.Duration = TimeSpan.FromMilliseconds(1200);
            animation.DelayTime = TimeSpan.FromMilliseconds(i * 180);
            animation.DelayBehavior = AnimationDelayBehavior.SetInitialValueBeforeDelay;
            animation.IterationBehavior = AnimationIterationBehavior.Forever;
            visual.StartAnimation("Opacity", animation);
        }
    }

    private void Stop()
    {
        foreach (var dot in _dots)
        {
            var visual = ElementCompositionPreview.GetElementVisual(dot);
            visual.StopAnimation("Opacity");
            visual.Opacity = 1;
        }
    }
}

/// <summary>
/// Time since <see cref="Since"/>, ticking once a second ("42s", "3m 05s"); with <see cref="Until"/>,
/// a fixed duration. Only this label is touched each second, not the rows around it. The timer is
/// shared by every label on the thread and stops when none is loaded.
/// </summary>
public sealed class ElapsedLabel : UserControl
{
    private static readonly List<WeakReference<ElapsedLabel>> Live = new();
    private static DispatcherTimer? _timer;
    private readonly TextBlock _text;
    private DateTimeOffset? _since;
    private DateTimeOffset? _until;

    /// <summary>Clock used for "now" (tests and the gallery freeze it).</summary>
    public static Func<DateTimeOffset> Now { get; set; } = () => DateTimeOffset.Now;

    public ElapsedLabel()
    {
        IsTabStop = false;
        _text = new TextBlock
        {
            FontSize = D1VTypography.Step,
            FontFamily = D1VTypography.Text,
            VerticalAlignment = VerticalAlignment.Center,
        };
        // Tabular digits so the label does not jitter while ticking.
        Microsoft.UI.Xaml.Documents.Typography.SetNumeralAlignment(_text, FontNumeralAlignment.Tabular);
        Content = _text;
        Loaded += (_, _) => { Register(this); Update(); };
        Unloaded += (_, _) => Unregister(this);
        ActualThemeChanged += (_, _) => _text.Foreground = D1VPalette.For(ActualTheme).TertiaryText;
        _text.Foreground = D1VPalette.For(ActualTheme).TertiaryText;
    }

    public DateTimeOffset? Since
    {
        get => _since;
        set { _since = value; Update(); }
    }

    public DateTimeOffset? Until
    {
        get => _until;
        set { _until = value; Update(); }
    }

    public double FontSizeOverride
    {
        get => _text.FontSize;
        set => _text.FontSize = value;
    }

    private void Update()
    {
        if (_since is not { } since)
        {
            _text.Text = "";
            return;
        }
        _text.Text = DurationFormat.Compact((_until ?? Now()) - since);
    }

    private static void Register(ElapsedLabel label)
    {
        Live.Add(new WeakReference<ElapsedLabel>(label));
        if (_timer is null)
        {
            _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
            _timer.Tick += (_, _) =>
            {
                for (var i = Live.Count - 1; i >= 0; i--)
                {
                    if (Live[i].TryGetTarget(out var target)) target.Update();
                    else Live.RemoveAt(i);
                }
                if (Live.Count == 0) _timer?.Stop();
            };
        }
        if (!_timer.IsEnabled) _timer.Start();
    }

    private static void Unregister(ElapsedLabel label)
    {
        Live.RemoveAll(w => !w.TryGetTarget(out var t) || t == label);
        if (Live.Count == 0) _timer?.Stop();
    }
}

/// <summary>Status glyphs shared by tool rows, step rows and plan cards.</summary>
internal static class StatusGlyphs
{
    /// <summary>A small indeterminate ring for a running call.</summary>
    public static FrameworkElement Spinner(D1VPalette p, Brush? brush = null, double size = 12)
    {
        var ring = new ProgressRing
        {
            IsActive = SystemTheme.AnimationsEnabled,
            Width = size,
            Height = size,
            MinWidth = size,
            MinHeight = size,
            Foreground = brush ?? p.SecondaryText,
            VerticalAlignment = VerticalAlignment.Center,
            IsIndeterminate = true,
        };
        AutomationProperties.SetName(ring, Strings.Get("Running"));
        if (!SystemTheme.AnimationsEnabled)
            return UI.Icon(Glyph.Clock, size - 1, brush ?? p.SecondaryText);
        return ring;
    }

    public static FrameworkElement ForToolStatus(ToolCallStatus status, D1VPalette p) => status switch
    {
        ToolCallStatus.Running => Spinner(p),
        ToolCallStatus.Succeeded => UI.Icon(Glyph.Check, 11, p.Success),
        ToolCallStatus.Denied => UI.Icon(Glyph.Permissions, 11, p.Waiting),
        _ => UI.Icon(Glyph.Close, 10, p.Failure),
    };

    public static string StepGlyph(StepKind kind) => kind switch
    {
        StepKind.Message => Glyph.Message,
        StepKind.Task => Glyph.Clock,
        StepKind.Read => Glyph.Document,
        StepKind.Search => Glyph.Search,
        StepKind.Command => Glyph.Terminal,
        StepKind.Browse => Glyph.Globe,
        StepKind.Computer => Glyph.Apps,
        StepKind.Todo => Glyph.List,
        StepKind.Thought => Glyph.Lightbulb,
        _ => Glyph.Wrench,
    };

    /// <summary>Plan step marks drawn as shapes: done ✓ in a circle, in progress a ring with a dot, pending a dashed circle.</summary>
    public static FrameworkElement PlanState(PlanStepState state, D1VPalette p, bool live)
    {
        const double size = 15;
        var grid = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center };
        switch (state)
        {
            case PlanStepState.Done:
                grid.Children.Add(new Ellipse { Stroke = p.SecondaryText, StrokeThickness = 1.2 });
                grid.Children.Add(new FontIcon { Glyph = Glyph.Check, FontFamily = D1VTypography.Icons, FontSize = 8, Foreground = p.SecondaryText, IsTextScaleFactorEnabled = false });
                break;
            case PlanStepState.InProgress:
                grid.Children.Add(new Ellipse { Stroke = p.Running, StrokeThickness = 1.6 });
                var dot = new Ellipse { Fill = p.Running, Width = 6, Height = 6 };
                grid.Children.Add(dot);
                if (live && SystemTheme.AnimationsEnabled)
                {
                    dot.Loaded += (_, _) =>
                    {
                        var visual = ElementCompositionPreview.GetElementVisual(dot);
                        var pulse = visual.Compositor.CreateScalarKeyFrameAnimation();
                        pulse.InsertKeyFrame(0, 1);
                        pulse.InsertKeyFrame(0.5f, 0.35f);
                        pulse.InsertKeyFrame(1, 1);
                        pulse.Duration = TimeSpan.FromMilliseconds(1400);
                        pulse.IterationBehavior = AnimationIterationBehavior.Forever;
                        visual.StartAnimation("Opacity", pulse);
                    };
                }
                break;
            default:
                grid.Children.Add(new Ellipse { Stroke = p.TertiaryText, StrokeThickness = 1.2, StrokeDashArray = new DoubleCollection { 2, 2 } });
                break;
        }
        return grid;
    }

    /// <summary>A Y-shaped fork icon (no Segoe glyph matches the Mac's).</summary>
    public static FrameworkElement Fork(Brush brush, double size = 14)
    {
        var path = new Microsoft.UI.Xaml.Shapes.Path
        {
            Stroke = brush,
            StrokeThickness = 1.3,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            StrokeLineJoin = PenLineJoin.Round,
            Data = (Geometry)Microsoft.UI.Xaml.Markup.XamlBindingHelper.ConvertValue(typeof(Geometry), "M 3,2 L 3,5 C 3,8 8,8 8,11 L 8,14 M 13,2 L 13,5 C 13,8 8,8 8,11"),
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            VerticalAlignment = VerticalAlignment.Center,
        };
        return path;
    }

    /// <summary>A glyph or, for <c>"fork"</c>, the drawn fork.</summary>
    public static FrameworkElement ActionIcon(string glyph, Brush brush, double size = 13.5) =>
        glyph == "fork" ? Fork(brush, size) : UI.Icon(glyph, size, brush);
}
