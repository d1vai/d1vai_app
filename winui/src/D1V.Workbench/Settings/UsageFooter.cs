using D1V.Controls;
using Path = Microsoft.UI.Xaml.Shapes.Path;

using D1V.Controls.Theme;
using D1V.Core.Protocol;
using D1V.Core.Store;
using D1V.Workbench.Common;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace D1V.Workbench.Settings;

/// <summary>Small sidebar summary of the fixed quota windows returned by the daemon.</summary>
public sealed partial class UsageFooter : UserControl
{
    private readonly LocalAgentStore _store;
    private readonly Path _shortArc = new(), _weekArc = new();
    private readonly ProgressBar _shortBar = new() { Maximum = 100 }, _weekBar = new() { Maximum = 100 };
    private readonly TextBlock _shortText = new(), _weekText = new();
    private readonly Button _button;
    private bool _loading;
    private LocalAgentUsage.Provider[] _providers = [];
    private DateTimeOffset? _lastRefresh;

    public UsageFooter(LocalAgentStore store, Action openSettings, Func<LocalAgentUsage.Provider?> extraUsage)
    {
        _store = store;
        var rings = new Grid { Width = 20, Height = 20 };
        AddRing(rings, 18, _weekArc, 0.55);
        AddRing(rings, 10, _shortArc, 1);
        _button = new Button { Content = rings, Width = 32, Height = 32, Padding = new Thickness(0) };
        AutomationProperties.SetName(_button, ViewStrings.T("Usage_Title"));
        ToolTipService.SetToolTip(_button, ViewStrings.T("Usage_Title"));
        var flyout = new Flyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.TopEdgeAlignedRight };
        var seeAll = new Button { Content = ViewStrings.T("Usage_SeeAll") + " →" };
        seeAll.Click += (_, _) => { flyout.Hide(); openSettings(); };
        flyout.Content = Ui.Column(12,
            Ui.Columns("*,Auto", 10, new TextBlock { Text = ViewStrings.T("Usage_Title"), VerticalAlignment = VerticalAlignment.Center }, seeAll),
            Metric("Usage_FiveHours", _shortText, _shortBar),
            Metric("Usage_Weekly", _weekText, _weekBar));
        ((FrameworkElement)flyout.Content).Width = 270;
        flyout.Opening += (_, _) =>
        {
            RenderCurrent();
            AsyncHandler.Run(() => RefreshAsync(RenderCurrent));
        };
        _button.Flyout = flyout;
        Content = _button;
        RenderCurrent();
        System.ComponentModel.PropertyChangedEventHandler connection = (_, e) =>
        {
            if (e.PropertyName == nameof(LocalAgentStore.Connection)) AsyncHandler.Run(() => RefreshAsync(RenderCurrent));
        };
        Loaded += (_, _) => { _store.PropertyChanged += connection; AsyncHandler.Run(() => RefreshAsync(RenderCurrent)); };
        Unloaded += (_, _) => _store.PropertyChanged -= connection;
        ActualThemeChanged += (_, _) => UpdateBrushes();
        UpdateBrushes();

        void RenderCurrent()
        {
            var rows = extraUsage() is { } provider ? _providers.Append(provider) : _providers;
            var (shortUsage, weeklyUsage) = UsageWindows.Average(rows);
            Render(shortUsage, weeklyUsage);
        }

        FrameworkElement Metric(string key, TextBlock text, ProgressBar bar) => Ui.Column(5,
            Ui.Columns("*,Auto", 10, new TextBlock { Text = ViewStrings.T(key) }, text), bar);
    }

    private static void AddRing(Grid host, double diameter, Path arc, double opacity)
    {
        var track = new Ellipse { Width = diameter, Height = diameter, StrokeThickness = 2,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        host.Children.Add(track);
        arc.Width = arc.Height = 20;
        arc.HorizontalAlignment = HorizontalAlignment.Left;
        arc.VerticalAlignment = VerticalAlignment.Top;
        arc.StrokeThickness = 2;
        arc.StrokeStartLineCap = PenLineCap.Round;
        arc.StrokeEndLineCap = PenLineCap.Round;
        arc.Opacity = opacity;
        host.Children.Add(arc);
    }

    private void UpdateBrushes()
    {
        var palette = Ui.PaletteOf(this);
        _shortArc.Stroke = _weekArc.Stroke = palette.Accent;
        if (_button.Content is Grid rings)
            foreach (var track in rings.Children.OfType<Ellipse>())
                track.Stroke = palette.TertiaryText;
    }

    private async Task RefreshAsync(Action render)
    {
        if (_loading || !_store.Connection.IsConnected ||
            (_lastRefresh is { } time && DateTimeOffset.UtcNow - time < TimeSpan.FromSeconds(45))) return;
        _loading = true;
        try
        {
            var snapshot = await _store.UsageAsync();
            _providers = snapshot.Providers.ToArray();
            render();
            _lastRefresh = DateTimeOffset.UtcNow;
        }
        catch (Exception) { /* Keep a usable last snapshot on transient errors. */ }
        finally { _loading = false; }
    }

    private void Render(double? shortUsage, double? weeklyUsage)
    {
        _shortText.Text = Percent(shortUsage);
        _weekText.Text = Percent(weeklyUsage);
        _shortBar.Value = shortUsage ?? 0;
        _weekBar.Value = weeklyUsage ?? 0;
        _shortArc.Data = Arc(shortUsage, 4);
        _weekArc.Data = Arc(weeklyUsage, 8);
        var fiveHours = ViewStrings.T("Usage_FiveHours");
        var weekly = ViewStrings.T("Usage_Weekly");
        AutomationProperties.SetHelpText(_button, $"{fiveHours} {_shortText.Text}, {weekly} {_weekText.Text}");
    }

    private static string Percent(double? used) => used is { } value ? (value / 100).ToString("P0") : "—";

    private static Geometry? Arc(double? used, double radius)
    {
        if (used is not > 0) return null;
        if (used >= 100) return new EllipseGeometry { Center = new Point(10, 10), RadiusX = radius, RadiusY = radius };
        var angle = used.Value * Math.Tau / 100;
        var figure = new PathFigure { StartPoint = new Point(10, 10 - radius) };
        figure.Segments.Add(new ArcSegment
        {
            Point = new Point(10 + radius * Math.Sin(angle), 10 - radius * Math.Cos(angle)),
            Size = new Size(radius, radius),
            IsLargeArc = used > 50,
            SweepDirection = SweepDirection.Clockwise
        });
        var path = new PathGeometry();
        path.Figures.Add(figure);
        return path;
    }
}
