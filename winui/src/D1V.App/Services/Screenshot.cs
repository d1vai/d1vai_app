using D1V.App.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace D1V.App.Services;

/// <summary>
/// <c>--screenshot &lt;png&gt;</c>: renders the window's content to a PNG once it has settled, then quits
/// (scripts\screenshot.ps1 uses it). RenderTargetBitmap cannot see the Mica backdrop or the system
/// caption buttons, so the backdrop is replaced by the solid base colour for the capture.
/// </summary>
public static class Screenshot
{
    /// <summary>With <c>D1V_SCREENSHOT_TOUR=n</c> in a screenshot run, the release tour opens on page n and is what gets captured.</summary>
    public static int? TourPage { get; } = App.Current?.Options.ScreenshotPath is not null
        && int.TryParse(Environment.GetEnvironmentVariable("D1V_SCREENSHOT_TOUR"), out var page) ? page : null;

    public static Task CaptureWhenReadyAsync(ShellWindow window, string path, bool exitAfter) =>
        CaptureWhenReadyAsync(window.RootElement, path, exitAfter);

    public static async Task CaptureWhenReadyAsync(FrameworkElement root, string path, bool exitAfter)
    {
        if (!root.IsLoaded)
        {
            var loaded = new TaskCompletionSource();
            root.Loaded += (_, _) => loaded.TrySetResult();
            await loaded.Task;
        }
        // Let lists, tabs and the terminal render their first frames.
        await Task.Delay(TimeSpan.FromSeconds(2.5));
        try
        {
            var dialog = TourPage is null ? null
                : VisualTreeHelper.GetOpenPopupsForXamlRoot(root.XamlRoot).Select(p => p.Child).OfType<FrameworkElement>().FirstOrDefault();
            if (TourPage is not null && dialog is null) throw new InvalidOperationException("The release tour is not open");
            await CaptureAsync(dialog ?? root, path);
            Diagnostics.Log($"screenshot written: {path}");
        }
        catch (Exception e)
        {
            Diagnostics.Log($"screenshot failed: {e}");
            await File.WriteAllTextAsync(path + ".error.txt", e.ToString());
        }
        if (exitAfter) App.Current?.Exit();
    }

    public static async Task CaptureAsync(FrameworkElement element, string path)
    {
        var panel = element as Microsoft.UI.Xaml.Controls.Panel;
        var previous = panel?.Background;
        if (panel is not null) panel.Background = (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"];
        await Task.Delay(100);
        try
        {
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(element);
            var pixels = await bitmap.GetPixelsAsync();
            var scale = element.XamlRoot?.RasterizationScale ?? 1.0;
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
            using var stream = new InMemoryRandomAccessStream();
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
            encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight,
                96 * scale, 96 * scale, System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.ToArray(pixels));
            await encoder.FlushAsync();
            stream.Seek(0);
            await using var file = File.Create(path);
            await stream.AsStreamForRead().CopyToAsync(file);
        }
        finally
        {
            if (panel is not null) panel.Background = previous;
        }
    }
}
