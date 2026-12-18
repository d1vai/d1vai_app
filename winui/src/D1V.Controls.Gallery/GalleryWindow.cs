using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace D1V.Controls.Gallery;

/// <summary>Navigation on the left, the selected page on the right; a theme switch in the footer.</summary>
internal sealed class GalleryWindow : Window
{
    private readonly GalleryOptions _options;
    private readonly Grid _root;
    private readonly NavigationView _nav;
    private readonly Border _host;
    private GalleryPageContext _context = new();
    private GalleryPage? _current;

    public GalleryWindow(GalleryOptions options)
    {
        _options = options;
        Demo.FreezeClock();
        Title = "D1V Controls Gallery";
        SystemBackdrop = new MicaBackdrop();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(2300, 1500));

        _host = new Border { Padding = new Thickness(0) };
        _nav = new NavigationView
        {
            IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
            IsSettingsVisible = false,
            PaneDisplayMode = NavigationViewPaneDisplayMode.Left,
            OpenPaneLength = 240,
            Content = _host,
        };
        foreach (var page in Pages.All)
            _nav.MenuItems.Add(new NavigationViewItem { Content = page.Title, Tag = page.Id, Icon = new FontIcon { Glyph = page.Glyph } });
        var theme = new NavigationViewItem { Content = "Toggle light / dark", Icon = new FontIcon { Glyph = "" }, SelectsOnInvoked = false };
        theme.Tapped += (_, _) => SetTheme(_root!.ActualTheme == ElementTheme.Dark ? ElementTheme.Light : ElementTheme.Dark);
        var language = new NavigationViewItem { Content = "English / 中文 (restart)", Icon = new FontIcon { Glyph = "" }, SelectsOnInvoked = false };
        language.Tapped += (_, _) => { Strings.Language = Strings.Language == "zh-Hans" ? "en-US" : "zh-Hans"; Show(_current!); };
        _nav.FooterMenuItems.Add(language);
        _nav.FooterMenuItems.Add(theme);
        _nav.SelectionChanged += (_, e) =>
        {
            if (e.SelectedItemContainer?.Tag is string id && Pages.All.FirstOrDefault(p => p.Id == id) is { } page && page != _current) Show(page);
        };
        _root = new Grid { RequestedTheme = options.Theme };
        _root.Children.Add(_nav);
        Content = _root;

        var start = Pages.All.FirstOrDefault(p => p.Id == options.Page) ?? Pages.All[0];
        _nav.SelectedItem = _nav.MenuItems.OfType<NavigationViewItem>().First(i => (string)i.Tag == start.Id);
        Show(start);

        if (options.ScreenshotDirectory is { } dir) _root.Loaded += async (_, _) => await RunScreenshots(dir);
        else if (options.PerfFile is { } perf) _root.Loaded += async (_, _) => await RunPerf(perf);
    }

    private void SetTheme(ElementTheme theme)
    {
        _root.RequestedTheme = theme;
        D1VPalette.Reset();
    }

    private void Show(GalleryPage page)
    {
        _current = page;
        _context = new GalleryPageContext();
        var content = page.Build(_context);
        if (page.Scrolls)
        {
            var padded = new Border { Child = content, Padding = new Thickness(32, 12, 32, 40) };
            _host.Child = new ScrollViewer { Content = padded, HorizontalScrollMode = ScrollMode.Disabled };
        }
        else
        {
            _host.Child = new Border { Child = content, Padding = new Thickness(page.Id == "transcript" ? 0 : 24, 8, 24, 16) };
        }
    }

    #region Screenshots

    private async Task RunScreenshots(string directory)
    {
        GalleryLog.Write($"screenshots to {directory}");
        try
        {
            var pages = _options.Page is null ? Pages.All : Pages.All.Where(p => p.Id == _options.Page).ToList();
            foreach (var theme in new[] { ElementTheme.Light, ElementTheme.Dark })
            {
                SetTheme(theme);
                foreach (var page in pages)
                {
                    _nav.SelectedItem = _nav.MenuItems.OfType<NavigationViewItem>().First(i => (string)i.Tag == page.Id);
                    Show(page);
                    await Settle(500);
                    if (_context.AfterLayout is { } after) await after();
                    await Settle(300);
                    var name = theme == ElementTheme.Dark ? "dark" : "light";
                    var suffix = Strings.Language is { } lang && lang != "en-US" ? "-" + lang : "";
                    var file = System.IO.Path.Combine(directory, $"{page.Id}-{name}{suffix}.png");
                    if (_host.Child is ScrollViewer scroller) await SaveScrolled(scroller, file);
                    else await Save(_host, file, null);
                    foreach (var (extra, element) in _context.Extras)
                    {
                        if (element() is { } popup)
                            await Save(popup, System.IO.Path.Combine(directory, $"{page.Id}-{extra}-{name}{suffix}.png"), null);
                        else
                            GalleryLog.Write($"{page.Id}-{extra}: nothing open");
                    }
                    ActionTooltip.Hide();
                }
            }
            // The window itself, for the frame around the pages.
            SetTheme(ElementTheme.Light);
            Show(Pages.All[0]);
            await Settle(400);
            await Save(_root, System.IO.Path.Combine(directory, "window-light.png"), null);
        }
        catch (Exception error)
        {
            GalleryLog.Write("screenshot failed: " + error);
        }
        GalleryLog.Write("done");
        Close();
        Application.Current.Exit();
    }

    /// <summary>Waits for layout, images and a few rendered frames.</summary>
    internal static async Task Settle(int milliseconds)
    {
        await Task.Delay(milliseconds);
        var frames = 0;
        var done = new TaskCompletionSource();
        void OnRendering(object? sender, object e)
        {
            if (++frames < 3) return;
            CompositionTarget.Rendering -= OnRendering;
            done.TrySetResult();
        }
        CompositionTarget.Rendering += OnRendering;
        await done.Task;
    }

    /// <summary>
    /// Renders a whole scrolling page by scrolling it a viewport at a time and stacking the parts.
    /// Rendering the content in one go would leave virtualized lists below the fold unrealized
    /// (an ItemsRepeater realizes only what its scroll viewer shows).
    /// </summary>
    private async Task SaveScrolled(ScrollViewer scroller, string path)
    {
        var scale = scroller.XamlRoot?.RasterizationScale ?? 1;
        scroller.VerticalScrollBarVisibility = ScrollBarVisibility.Hidden;
        var segments = new List<(int Top, byte[] Pixels, int Width, int Height)>();
        for (var step = 0; step < 60; step++)
        {
            scroller.ChangeView(null, Math.Min(step * scroller.ViewportHeight, scroller.ScrollableHeight), null, true);
            await Settle(250);
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(scroller);
            if (bitmap.PixelWidth == 0) break;
            var pixels = (await bitmap.GetPixelsAsync()).ToArray();
            segments.Add(((int)Math.Round(scroller.VerticalOffset * scale), pixels, bitmap.PixelWidth, bitmap.PixelHeight));
            // Extents of virtualized lists are estimates and settle while scrolling; stop at the real end.
            if (scroller.VerticalOffset >= scroller.ScrollableHeight - 0.5) break;
        }
        scroller.ChangeView(null, 0, null, true);
        if (segments.Count == 0)
        {
            GalleryLog.Write($"{path}: empty render");
            return;
        }
        var width = segments[0].Width;
        var height = segments.Max(x => x.Top + x.Height);
        var result = new byte[width * height * 4];
        foreach (var (top, pixels, segmentWidth, segmentHeight) in segments)
            for (var row = 0; row < segmentHeight; row++)
                System.Buffer.BlockCopy(pixels, row * segmentWidth * 4, result, (top + row) * width * 4, Math.Min(width, segmentWidth) * 4);
        await WritePng(result, width, height, scale, path, scroller.ActualTheme);
    }

    /// <summary>Renders an element to a PNG with the page background underneath.</summary>
    private async Task Save(UIElement element, string path, FrameworkElement? backgroundSource)
    {
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(element);
        var pixels = (await bitmap.GetPixelsAsync()).ToArray();
        if (bitmap.PixelWidth == 0 || bitmap.PixelHeight == 0)
        {
            GalleryLog.Write($"{path}: empty render");
            return;
        }
        await WritePng(pixels, bitmap.PixelWidth, bitmap.PixelHeight, element.XamlRoot?.RasterizationScale ?? 1, path, (element as FrameworkElement)?.ActualTheme ?? _root.ActualTheme);
    }

    private static async Task WritePng(byte[] pixels, int pixelWidth, int pixelHeight, double scale, string path, ElementTheme theme)
    {
        // Transparent areas (the page shows Mica behind them) get the theme's page colour.
        var page = D1VPalette.For(theme).Page.Color;
        for (var i = 0; i < pixels.Length; i += 4)
        {
            var a = pixels[i + 3];
            if (a == 255) continue;
            var inverse = 255 - a;
            pixels[i] = (byte)(pixels[i] + page.B * inverse / 255);
            pixels[i + 1] = (byte)(pixels[i + 1] + page.G * inverse / 255);
            pixels[i + 2] = (byte)(pixels[i + 2] + page.R * inverse / 255);
            pixels[i + 3] = 255;
        }
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)pixelWidth, (uint)pixelHeight, 96 * scale, 96 * scale, pixels);
        await encoder.FlushAsync();
        stream.Seek(0);
        var bytes = new byte[stream.Size];
        await stream.ReadAsync(bytes.AsBuffer(), (uint)stream.Size, InputStreamOptions.None);
        await File.WriteAllBytesAsync(path, bytes);
        GalleryLog.Write($"{path}: {pixelWidth}x{pixelHeight}");
    }

    #endregion

    private async Task RunPerf(string file)
    {
        try
        {
            var report = await PerfRunner.Run(_host);
            await File.WriteAllTextAsync(file, report);
            GalleryLog.Write(report);
        }
        catch (Exception error)
        {
            GalleryLog.Write("perf failed: " + error);
        }
        Close();
        Application.Current.Exit();
    }
}
