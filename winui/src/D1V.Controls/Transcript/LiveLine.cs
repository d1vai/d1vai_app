using D1V.Controls.Text;
using D1V.Controls.Theme;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace D1V.Controls;

/// <summary>
/// What the agent is doing now, on one line: a live mark, "Thinking" or the running step, the
/// time, and the latest finished sentence of the thought. A fast model starts and ends several
/// thoughts and tools a second, so the line is one element of constant height and its texts
/// change at a readable pace instead of with every delta.
/// </summary>
public sealed class LiveLine : UserControl
{
    public const double LineHeight = 24;

    private readonly TextPacer _pacer = new(TimeSpan.FromSeconds(0.6));
    private readonly DispatcherTimer _labelTimer = new();
    private readonly DispatcherTimer _headlineTimer = new() { Interval = TimeSpan.FromMilliseconds(800) };
    private readonly TextBlock _label = Line();
    private readonly TextBlock _note = Line();
    private readonly TextBlock _headline = Line();
    private readonly ElapsedLabel _elapsed = new();
    private readonly FontIcon _chevron = new() { FontFamily = D1VTypography.Icons, FontSize = D1VTypography.Chevron + 1, VerticalAlignment = VerticalAlignment.Center };
    private Func<string?>? _thought;

    public LiveLine()
    {
        IsTabStop = false;
        Height = LineHeight;
        var row = new Grid { ColumnSpacing = 6 };
        foreach (var (child, width) in new (FrameworkElement, GridLength)[]
        {
            (new LiveActivityIndicator(), GridLength.Auto), (_label, GridLength.Auto), (_note, GridLength.Auto), (_elapsed, GridLength.Auto),
            (_chevron, GridLength.Auto), (_headline, new GridLength(1, GridUnitType.Star)),
        })
        {
            Grid.SetColumn(child, row.ColumnDefinitions.Count);
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
            row.Children.Add(child);
        }
        _label.MaxWidth = 460;
        Content = row;
        _labelTimer.Tick += (_, _) =>
        {
            _labelTimer.Stop();
            if (_pacer.Take(DateTimeOffset.Now)) _label.Text = _pacer.Shown;
        };
        _headlineTimer.Tick += (_, _) => ReadHeadline();
        Loaded += (_, _) => { Paint(); if (_thought is not null) _headlineTimer.Start(); };
        Unloaded += (_, _) => { _labelTimer.Stop(); _headlineTimer.Stop(); };
        ActualThemeChanged += (_, _) => Paint();
        Paint();
    }

    private static TextBlock Line() => new()
    {
        FontFamily = D1VTypography.Text,
        FontSize = D1VTypography.Step,
        TextTrimming = TextTrimming.CharacterEllipsis,
        TextWrapping = TextWrapping.NoWrap,
        VerticalAlignment = VerticalAlignment.Center,
        Visibility = Visibility.Visible,
    };

    /// <summary>What the line says now. <paramref name="expanded"/> is null when the line does not open.</summary>
    public void Show(string label, string? note, DateTimeOffset? since, bool? expanded, Func<string?>? thought)
    {
        _labelTimer.Stop();
        if (_pacer.Offer(label, DateTimeOffset.Now) is { } wait)
        {
            _labelTimer.Interval = wait;
            _labelTimer.Start();
        }
        _label.Text = _pacer.Shown ?? label;
        _note.Text = note is { Length: > 0 } ? $"({note})" : "";
        _note.Visibility = note is { Length: > 0 } ? Visibility.Visible : Visibility.Collapsed;
        _elapsed.Since = since;
        _elapsed.Visibility = since is null ? Visibility.Collapsed : Visibility.Visible;
        _chevron.Glyph = expanded == true ? Glyph.ChevronDown : Glyph.ChevronRight;
        _chevron.Visibility = expanded is null ? Visibility.Collapsed : Visibility.Visible;
        _thought = thought;
        if (thought is null)
        {
            _headlineTimer.Stop();
            _headline.Text = "";
        }
        else if (IsLoaded) _headlineTimer.Start();
    }

    /// <summary>The element is used for another row: nothing of the old one stays.</summary>
    public void Reset()
    {
        _labelTimer.Stop();
        _headlineTimer.Stop();
        _headlineTimer.Interval = TimeSpan.FromMilliseconds(800);
        _pacer.Reset();
        _headline.Text = "";
        _thought = null;
    }

    private void ReadHeadline()
    {
        _headlineTimer.Interval = TimeSpan.FromMilliseconds(_headline.Text.Length == 0 ? 800 : 1600);
        if (_thought?.Invoke() is { Length: > 0 } headline) _headline.Text = headline;
    }

    private void Paint()
    {
        var p = D1VPalette.For(ActualTheme);
        _label.Foreground = _note.Foreground = p.SecondaryText;
        _headline.Foreground = _chevron.Foreground = p.TertiaryText;
    }
}

/// <summary>The last lines of a streaming thought in a box that keeps its height.</summary>
public sealed class LiveThoughtBox : UserControl
{
    private const double BoxHeight = 90;

    private readonly TextBlock _text = new()
    {
        FontFamily = D1VTypography.Text, FontSize = D1VTypography.Caption, LineHeight = BoxHeight / 5,
        LineStackingStrategy = LineStackingStrategy.BlockLineHeight, TextWrapping = TextWrapping.Wrap,
    };
    private readonly Canvas _canvas = new();
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(200) };

    public LiveThoughtBox()
    {
        IsTabStop = false;
        Height = BoxHeight;
        Margin = new Thickness(24, 0, 0, 0);
        _canvas.Children.Add(_text);
        Content = _canvas;
        SizeChanged += (_, e) =>
        {
            _text.Width = e.NewSize.Width;
            _canvas.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry { Rect = new Windows.Foundation.Rect(0, 0, e.NewSize.Width, BoxHeight) };
            Place();
        };
        _text.SizeChanged += (_, _) => Place();
        _timer.Tick += (_, _) => Read();
        Loaded += (_, _) => { _text.Foreground = D1VPalette.For(ActualTheme).SecondaryText; Read(); _timer.Start(); };
        Unloaded += (_, _) => _timer.Stop();
    }

    public Func<string?>? Thought { get; set; }

    private void Read()
    {
        if (Thought?.Invoke() is { } text && text != _text.Text) _text.Text = text;
    }

    // From the top while it fits, then its end.
    private void Place() => Canvas.SetTop(_text, Math.Min(0, BoxHeight - _text.ActualHeight));
}
