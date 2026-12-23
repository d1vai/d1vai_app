using D1V.Core.Protocol;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.Storage.Streams;
using Windows.UI;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace D1V.Workbench.Common;

/// <summary>The mark of a local agent, and its color (AgentIcon in AgentUsage.swift).</summary>
public static class AgentIcon
{
    public static Color Tint(string id, ElementTheme theme) => id switch
    {
        "claude" => Color.FromArgb(255, 217, 115, 77),
        "codex" => Color.FromArgb(255, 26, 168, 135),
        "copilot" => Color.FromArgb(255, 143, 107, 240),
        "opencode" => Color.FromArgb(255, 140, 145, 158),
        "antigravity" => Color.FromArgb(255, 66, 133, 245),
        "dsh" => Color.FromArgb(255, 77, 107, 255),
        "mcode" => Color.FromArgb(255, 232, 69, 97),
        "zcode" => theme == ElementTheme.Dark ? Color.FromArgb(255, 240, 240, 240) : Color.FromArgb(255, 34, 34, 34),
        _ => Color.FromArgb(255, 31, 150, 240),
    };

    private static string? Asset(string id) => id switch
    {
        "codex" => "openai",
        "copilot" => "githubcopilot",
        "claude" or "opencode" or "codebuddy" or "antigravity" or "dsh" or "mcode" or "zcode" => id,
        _ => null,
    };

    /// <summary>The mark, or a terminal glyph for an agent without artwork.</summary>
    public static FrameworkElement Create(string id, double size)
    {
        if (Asset(id) is not { } asset)
            return new FontIcon { Glyph = "\uE756", FontSize = size * 0.85, Width = size, Height = size };
        var image = new Image { Width = size, Height = size };
        image.Loaded += (_, _) => _ = LoadSvgAsync(image, "Provider-" + asset, Color);
        image.ActualThemeChanged += (_, _) => _ = LoadSvgAsync(image, "Provider-" + asset, Color);
        return image;

        string Color(ElementTheme theme) => id is "claude" or "codebuddy" or "antigravity" or "dsh" or "mcode"
            ? Hex(Tint(id == "codebuddy" ? "antigravity" : id, theme))
            : theme == ElementTheme.Dark ? "#F0F0F0" : "#222222";
    }

    private static string Hex(Color c) => $"#{c.R:X2}{c.G:X2}{c.B:X2}";

    /// <summary>Draws an embedded SVG, with the color of a one-color mark following the theme.</summary>
    internal static async Task LoadSvgAsync(Image image, string name, Func<ElementTheme, string> tint)
    {
        try
        {
            var theme = image.ActualTheme;
            using var resource = typeof(AgentIcon).Assembly.GetManifestResourceStream($"D1V.ProviderIcons.{name}.svg");
            if (resource == null) return;
            using var reader = new StreamReader(resource);
            var text = reader.ReadToEnd().Replace("#000000", tint(theme));
            if (!text.Contains("fill=")) text = text.Replace("<svg ", $"<svg fill=\"{tint(theme)}\" ");
            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                writer.WriteString(text);
                await writer.StoreAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            var icon = new SvgImageSource { RasterizePixelWidth = 48, RasterizePixelHeight = 48 };
            if (await icon.SetSourceAsync(stream) == SvgImageSourceLoadStatus.Success && image.ActualTheme == theme)
                image.Source = icon;
        }
        catch (Exception) { /* The name beside it remains usable without artwork. */ }
    }
}

/// <summary>Concentric usage rings, outermost first: an outer one is lighter than the one inside it (UsageRings).</summary>
internal static class UsageRings
{
    public static Grid Create(IReadOnlyList<double?> values, Color tint, Color track, double size, double lineWidth, UIElement? center = null)
    {
        var grid = new Grid { Width = size, Height = size, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        var rings = values.Count == 0 ? [null] : values;
        for (var i = 0; i < rings.Count; i++)
        {
            var diameter = size - i * (lineWidth * 1.5 + 1) * 2;
            grid.Children.Add(new Ellipse { Width = diameter, Height = diameter, StrokeThickness = lineWidth, Stroke = new SolidColorBrush(track), Opacity = 0.35,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
            if (Arc(rings[i], size / 2, (diameter - lineWidth) / 2) is { } data)
                grid.Children.Add(new Path { Data = data, Width = size, Height = size, StrokeThickness = lineWidth, Stroke = new SolidColorBrush(tint),
                    StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, Opacity = i == rings.Count - 1 ? 1 : 0.55 });
        }
        if (center is FrameworkElement element)
        {
            element.HorizontalAlignment = HorizontalAlignment.Center;
            element.VerticalAlignment = VerticalAlignment.Center;
            grid.Children.Add(element);
        }
        AutomationProperties.SetAccessibilityView(grid, AccessibilityView.Raw);
        return grid;
    }

    /// <summary>An agent's mark inside its usage rings; an empty ring when it reports nothing.</summary>
    public static Grid Gauge(LocalAgentUsage.Provider agent, double size, ElementTheme theme, Color track) =>
        Create(agent.Rings, AgentIcon.Tint(agent.Id, theme), track, size, size > 50 ? 5 : 3, AgentIcon.Create(agent.Id, size * 0.34));

    private static Geometry? Arc(double? fraction, double middle, double radius)
    {
        if (fraction is not > 0) return null;
        if (fraction >= 1) return new EllipseGeometry { Center = new Point(middle, middle), RadiusX = radius, RadiusY = radius };
        var angle = fraction.Value * Math.Tau;
        var figure = new PathFigure { StartPoint = new Point(middle, middle - radius) };
        figure.Segments.Add(new ArcSegment
        {
            Point = new Point(middle + radius * Math.Sin(angle), middle - radius * Math.Cos(angle)),
            Size = new Size(radius, radius),
            IsLargeArc = fraction > 0.5,
            SweepDirection = SweepDirection.Clockwise
        });
        var path = new PathGeometry();
        path.Figures.Add(figure);
        return path;
    }
}

/// <summary>Usage is read again when the user comes back to the window, for example from a sign-in in the browser.</summary>
internal static class WindowReturn
{
    public static void Watch(FrameworkElement element, Action returned)
    {
        InputActivationListener? listener = null;
        TypedEventHandler<InputActivationListener, InputActivationListenerActivationChangedEventArgs> changed = (sender, _) =>
        {
            if (sender.State == InputActivationState.Activated) returned();
        };
        element.Loaded += (_, _) =>
        {
            try
            {
                if (element.XamlRoot?.ContentIslandEnvironment is not { } island) return;
                listener = InputActivationListener.GetForWindowId(island.AppWindowId);
                listener.InputActivationChanged += changed;
            }
            catch (Exception) { listener = null; }
        };
        element.Unloaded += (_, _) =>
        {
            if (listener is not null) listener.InputActivationChanged -= changed;
            listener = null;
        };
    }
}
