using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Streams;
using Windows.UI;
using System.Globalization;

namespace D1V.Workbench.Sidebar;

internal sealed partial class ProjectAvatar : Grid
{
    private string? _folder;
    private readonly TextBlock _letter = new()
    {
        FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Bold,
        Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
        VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center
    };

    public ProjectAvatar()
    {
        Height = Width = 18;
        CornerRadius = new CornerRadius(5);
        IsHitTestVisible = false;
        Children.Add(_letter);
    }

    public void Bind(string folder, string title)
    {
        if (_folder == folder) return;
        _folder = folder;
        _letter.Text = StringInfo.GetNextTextElement(title.TrimStart('.', '-', '_')).ToUpperInvariant();
        if (_letter.Text.Length == 0) _letter.Text = "·";
        _letter.Visibility = Visibility.Visible;
        if (Children.Count > 1) Children.RemoveAt(1);
        var hue = ProjectArtwork.Seed(folder) % 360;
        Background = new LinearGradientBrush
        {
            StartPoint = new(0, 0), EndPoint = new(1, 1),
            GradientStops =
            {
                new GradientStop { Color = Tint(hue, 0.54, 0.84), Offset = 0 },
                new GradientStop { Color = Tint(hue + 27, 0.78, 0.53), Offset = 1 }
            }
        };
        _ = LoadAsync(folder);
    }

    private static Color Tint(double hue, double saturation, double value)
    {
        byte Channel(double n)
        {
            double k = (n + hue / 60) % 6;
            return (byte)(255 * value * (1 - saturation * Math.Clamp(Math.Min(k, 4 - k), 0, 1)));
        }
        return Color.FromArgb(255, Channel(5), Channel(3), Channel(1));
    }

    private async Task LoadAsync(string folder)
    {
        string[] paths;
        try { paths = await ProjectArtwork.PathsAsync(folder); }
        catch (Exception) { return; } // Project moved or no longer accessible.
        foreach (var path in paths)
        {
            if (_folder != folder) return;
            try
            {
                bool svg = path.EndsWith(".svg", StringComparison.OrdinalIgnoreCase);
                var bytes = await Task.Run(() =>
                {
                    if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) return null;
                    using var file = File.OpenRead(path);
                    if (file.Length > (svg ? 65536 : 4194304)) return null;
                    var data = new byte[(int)file.Length];
                    file.ReadExactly(data);
                    return data;
                });
                if (_folder != folder) return;
                if (bytes == null) continue;
                using var stream = new InMemoryRandomAccessStream();
                using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
                {
                    writer.WriteBytes(bytes);
                    await writer.StoreAsync();
                    writer.DetachStream();
                }
                stream.Seek(0);
                ImageSource source;
                if (svg)
                {
                    var vector = new SvgImageSource { RasterizePixelWidth = 48 };
                    if (await vector.SetSourceAsync(stream) != SvgImageSourceLoadStatus.Success) continue;
                    source = vector;
                }
                else
                {
                    var bitmap = new BitmapImage { DecodePixelWidth = 48 };
                    await bitmap.SetSourceAsync(stream);
                    source = bitmap;
                }
                if (_folder != folder) return;
                _letter.Visibility = Visibility.Collapsed;
                Background = null;
                if (Children.Count > 1) Children.RemoveAt(1);
                Children.Add(new Image { Source = source, Stretch = Stretch.Uniform });
                return;
            }
            catch (Exception) { /* Invalid or deleted image. Try the next ranked file. */ }
        }
    }
}
